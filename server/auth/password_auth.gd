class_name PasswordAuth
extends RefCounted
## Signing in with an email address and a password.
##
## What travels and what is kept:
##   - The app never sends the password. It makes a key from it (PasswordKey:
##     slow on purpose) and seals that with this server's public key, together
##     with a one-time number we gave this connection. So whoever can read the
##     traffic, even inside HTTPS (a proxy in front of us), learns nothing they
##     could guess passwords with, and can't send the same message again.
##   - The key pair only lives in memory and changes daily: traffic recorded
##     today can't be opened later, not even with a copy of this server's disk.
##   - The database only has a salted hash of the key.
##
## An account with a password starts, and a forgotten password is replaced, by
## proving the address: a code sent there. Both are the same steps and
## give the same answers, so nobody can find out who has an account.

const CODE_TTL_MS := 10 * 60_000
const CODE_TRIES := 5
const CHALLENGE_TTL_MS := 5 * 60_000
const KEY_LIFE_MS := 24 * 3_600_000
const RSA_BITS := 2048
const NONCE_BYTES := 16
const MAX_CODES := 5000

const WINDOW_MS := 15 * 60_000
const TRIES_PER_ACCOUNT := 10        # wrong passwords per WINDOW_MS, from devices we don't know
const TRIES_PER_ACCOUNT_PER_DAY := 60
const TRIES_PER_PLACE := 40          # wrong passwords per WINDOW_MS from one internet address
const CODES_PER_ADDRESS_PER_DAY := 5
const CODES_PER_PLACE_PER_HOUR := 10

var db: ServerDB
var auth: AuthService
var mailer: Mailer
var host: Node
var emails_per_day := 90
var _salt_secret: PackedByteArray
var _keys: Array = []        # newest first: {"id", "key": CryptoKey, "pem", "made_ms"}
var _making_key := false
var _challenges := {}        # conn id -> {"nonce": PackedByteArray, "made_ms"}
var _codes := {}             # request id -> {"email", "code_hash", "tries", "made_ms"}
var _wrong := {}             # what -> {"n", "reset_ms"}


func _init(p_db: ServerDB, p_auth: AuthService, p_mailer: Mailer, p_host: Node) -> void:
	db = p_db
	auth = p_auth
	mailer = p_mailer
	host = p_host
	var hex := db.get_meta_value("password_salt_secret", "")
	if hex == "":
		hex = Crypto.new().generate_random_bytes(32).hex_encode()
		db.set_meta_value("password_salt_secret", hex)
	_salt_secret = hex.hex_decode()


## Offered when codes can be emailed.
func configured() -> bool:
	return mailer.configured()


# ================================================================ steps

## What the app needs to seal a password for this address. The same for
## addresses with and without an account.
func begin(conn_id: int, raw_email: Variant) -> Dictionary:
	if not configured():
		return {"error": "passwords_off"}
	var email := Mailer.sendable(raw_email)
	if email == "":
		return {"error": "bad_email"}
	var k := await _current_key()
	_forget_old()
	var nonce := Crypto.new().generate_random_bytes(NONCE_BYTES)
	_challenges[conn_id] = {"nonce": nonce, "made_ms": Time.get_ticks_msec()}
	return {
		"salt": Marshalls.raw_to_base64(_salt_for(email)), "iterations": PasswordKey.ITERATIONS,
		"key_id": k.id, "public_key": k.pem, "challenge": Marshalls.raw_to_base64(nonce),
	}


## Returns AuthService's session result or {"ok": false, "code"}. "wrong_login"
## covers everything that isn't right: no such account, no password, wrong one.
## ("about", the account that was tried, is for the security log only.)
func sign_in(conn_id: int, place: String, device_id: String, p: Dictionary) -> Dictionary:
	if not configured():
		return _fail("passwords_off")
	if _count("place:" + place) >= TRIES_PER_PLACE:
		return _fail("too_many_tries")
	var email := Mailer.sendable(p.get("email"))
	var proof := _open(conn_id, p)
	if email == "" or proof.is_empty():
		# (Counted as well: nobody gets to try out thousands of forged messages.)
		_add_wrong("place:" + place, WINDOW_MS)
		return _fail("try_again")
	var row := db.password_for(email)
	var uid := str(row.get("user_id", ""))
	# Somebody guessing must not lock the owner out: a device that is signed in
	# to this account, or was, has tries of its own.
	var known := uid != "" and db.is_known_device(uid, device_id)
	var by_account := "account:" + email + (":" + device_id if known else "")
	var limits := {by_account: [TRIES_PER_ACCOUNT, WINDOW_MS], "day:" + by_account: [TRIES_PER_ACCOUNT_PER_DAY, 86_400_000], "place:" + place: [TRIES_PER_PLACE, WINDOW_MS]}
	for what in limits:
		if _count(what) >= limits[what][0]:
			return _fail("too_many_tries").merged({"about": uid})
	var right := Tokens.constant_time_equal(_hash(str(row.get("salt", "")), proof).to_utf8_buffer(), str(row.get("hash", "-".repeat(64))).to_utf8_buffer())
	if uid == "" or not right:
		for what in limits:
			_add_wrong(what, limits[what][1])
		return _fail("wrong_login").merged({"about": uid})
	_wrong.erase(by_account)
	db.remember_device(uid, device_id)
	return auth.open_session(uid, device_id)


## Emails a code to the address: {"request_id"} or {"error"}.
func send_code(place: String, raw_email: Variant) -> Dictionary:
	if not configured():
		return {"error": "passwords_off"}
	var email := Mailer.sendable(raw_email)
	if email == "":
		return {"error": "bad_email"}
	_forget_old()
	var address := mailer.address_id(email)
	var day := int(Time.get_unix_time_from_system()) - 86400
	if _count("codes:" + place) >= CODES_PER_PLACE_PER_HOUR or db.emails_sent("code", day, "", address) >= CODES_PER_ADDRESS_PER_DAY or _codes.size() >= MAX_CODES:
		return {"error": "too_many_codes"}
	if db.emails_sent("", day) >= emails_per_day:
		return {"error": "invite_limit_all"}
	_add_wrong("codes:" + place, 3_600_000)
	var request_id := Tokens.random_token()
	var code := _random_code()
	_codes[request_id] = {"email": email, "code_hash": Tokens.sha256_hex(request_id + code), "tries": 0, "made_ms": Time.get_ticks_msec()}
	var log_id := db.log_email("code", "", address)
	var problem: String = await mailer.send_code(email, code, "code/" + Tokens.sha256_hex(request_id).left(32))
	if problem != "":
		_codes.erase(request_id)
		db.unlog_email(log_id)
		return {"error": "code_not_sent" if problem == "email_failed" else problem}
	return {"request_id": request_id}


## The code proves the address: gives its account this password (making the
## account when there's none) and signs in. An existing account is signed out
## everywhere else. Returns AuthService's session result plus "existed", or
## {"ok": false, "code"}.
func set_password(conn_id: int, place: String, device_id: String, p: Dictionary) -> Dictionary:
	if not configured():
		return _fail("passwords_off")
	if _count("place:" + place) >= TRIES_PER_PLACE:
		return _fail("too_many_tries")
	_forget_old()
	var proof := _open(conn_id, p)
	var request_id := str(p.get("request_id", ""))
	var c: Dictionary = _codes.get(request_id, {})
	if c.is_empty() or c.email != Mailer.sendable(p.get("email")):
		return _fail("code_expired")
	if proof.is_empty():
		_add_wrong("place:" + place, WINDOW_MS)
		return _fail("try_again")
	c.tries += 1
	if not Tokens.constant_time_equal(Tokens.sha256_hex(request_id + str(p.get("code", "")).left(20)).to_utf8_buffer(), str(c.code_hash).to_utf8_buffer()):
		if c.tries >= CODE_TRIES:
			_codes.erase(request_id)
			return _fail("code_expired")
		return _fail("wrong_code")
	_codes.erase(request_id)
	var salt := Crypto.new().generate_random_bytes(16).hex_encode()
	var r := auth.sign_in_by_email(c.email, device_id, func(uid: String): db.put_password(uid, c.email, salt, _hash(salt, proof)))
	if r.ok:
		_wrong.erase("account:" + c.email)
		_wrong.erase("day:account:" + c.email)
		db.remember_device(r.user.id, device_id)
	return r


func forget_connection(conn_id: int) -> void:
	_challenges.erase(conn_id)


# ================================================================ internals

## The key made from the password, out of a sealed message; empty if it isn't
## one made for this connection just now. Each challenge works once.
func _open(conn_id: int, p: Dictionary) -> PackedByteArray:
	var none := PackedByteArray()
	var ch: Dictionary = _challenges.get(conn_id, {})
	_challenges.erase(conn_id)
	var sealed: Variant = p.get("sealed")
	if ch.is_empty() or Time.get_ticks_msec() - int(ch.made_ms) > CHALLENGE_TTL_MS or not (sealed is String) or sealed.length() != 344 \
			or RegEx.create_from_string("^[A-Za-z0-9+/]{342}==$").search(sealed) == null:
		return none
	for k in _keys:
		if k.id == p.get("key_id"):
			var plain := Crypto.new().decrypt(k.key, Marshalls.base64_to_raw(sealed))
			if plain.size() != PasswordKey.KEY_BYTES + NONCE_BYTES or not Tokens.constant_time_equal(plain.slice(PasswordKey.KEY_BYTES), ch.nonce):
				return none
			return plain.slice(0, PasswordKey.KEY_BYTES)
	return none


## Today's key pair (made in the background; yesterday's still opens messages on their way).
func _current_key() -> Dictionary:
	while _making_key:
		await host.get_tree().process_frame
	if _keys.is_empty() or Time.get_ticks_msec() - int(_keys[0].made_ms) > KEY_LIFE_MS:
		_making_key = true
		var box := [null]
		var task := WorkerThreadPool.add_task(func(): box[0] = Crypto.new().generate_rsa(RSA_BITS))
		while not WorkerThreadPool.is_task_completed(task):
			await host.get_tree().process_frame
		WorkerThreadPool.wait_for_task_completion(task)
		var key: CryptoKey = box[0]
		_keys.push_front({"id": Tokens.random_token(8), "key": key, "pem": key.save_to_string(true), "made_ms": Time.get_ticks_msec()})
		_keys.resize(mini(_keys.size(), 2))
		_making_key = false
	return _keys[0]


## Differs per address and per server, and says nothing about whether there's an account.
func _salt_for(email: String) -> PackedByteArray:
	return Crypto.new().hmac_digest(HashingContext.HASH_SHA256, _salt_secret, email.to_utf8_buffer()).slice(0, PasswordKey.SALT_BYTES)


static func _hash(salt: String, proof: PackedByteArray) -> String:
	return Tokens.sha256(salt.to_utf8_buffer() + proof).hex_encode()


## Every code equally likely.
static func _random_code() -> String:
	var code := ""
	while code.length() < PasswordKey.CODE_DIGITS:
		for b in Crypto.new().generate_random_bytes(16):
			if b < 250 and code.length() < PasswordKey.CODE_DIGITS:
				code += str(b % 10)
	return code


func _count(what: String) -> int:
	var w: Dictionary = _wrong.get(what, {})
	return int(w.n) if not w.is_empty() and Time.get_ticks_msec() < int(w.reset_ms) else 0


func _add_wrong(what: String, window_ms: int) -> void:
	if _count(what) == 0:
		_wrong[what] = {"n": 0, "reset_ms": Time.get_ticks_msec() + window_ms}
	_wrong[what].n += 1


func _forget_old() -> void:
	var now := Time.get_ticks_msec()
	for id in _codes.keys():
		if now - int(_codes[id].made_ms) > CODE_TTL_MS:
			_codes.erase(id)
	if _wrong.size() > 1000:
		for what in _wrong.keys():
			if now >= int(_wrong[what].reset_ms):
				_wrong.erase(what)


static func _fail(code: String) -> Dictionary:
	return {"ok": false, "code": code}

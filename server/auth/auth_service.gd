class_name AuthService
extends RefCounted
## Accounts are Google identities (stable `sub`, verified email, name), or
## addresses proved with an emailed code (PasswordAuth), or both.
## After Google (or the dev login) has proven who someone is, sign_in()
## creates/updates the account, links any group memberships waiting for that
## email, and opens a session: a short-lived signed access token plus a
## rotating refresh token (only its hash is stored).

const ACCESS_TTL_S := 3600
const REFRESH_TTL_S := 90 * 86400

var db: ServerDB
var sync: SyncService
var _secret: PackedByteArray


func _init(p_db: ServerDB, p_sync: SyncService) -> void:
	db = p_db
	sync = p_sync
	var hex := db.get_meta_value("token_secret", "")
	if hex == "":
		hex = Crypto.new().generate_random_bytes(32).hex_encode()
		db.set_meta_value("token_secret", hex)
	_secret = hex.hex_decode()


## identity: {"sub", "email", "name"}. Returns
## {"ok": true, "user", "session_id", "access", "refresh"} or {"ok": false, "code"}.
func sign_in(identity: Dictionary, device_id: Variant) -> Dictionary:
	var sub := str(identity.get("sub", ""))
	var email := Schema.normalize_email(identity.get("email"))
	if sub == "" or email == "":
		return _fail("bad_identity")
	if not (device_id is String) or device_id.is_empty() or device_id.length() > 64:
		return _fail("bad_device_id")
	var name := str(identity.get("name", "")).strip_edges().left(60)
	if name == "":
		name = email.get_slice("@", 0).left(60)
	db.begin()
	var user := db.user_by_sub(sub)
	if user.is_empty():
		# An account made with a password at this address: the same person, if
		# Google vouches for the address today. (For addresses that aren't
		# Google's own it only checked once, maybe years ago.)
		var by_password := db.user_by_email(email)
		if str(by_password.get("google_sub", "")).begins_with(PASSWORD_SUB):
			if not identity.get("sure", false):
				db.rollback()
				return _fail("use_password")
			db.set_google_sub(str(by_password["id"]), sub)
			user = by_password
	var uid: String
	if user.is_empty():
		uid = Uuid7.generate()
		if not _create(uid, sub, email, name):
			db.rollback()
			return _fail("server_error")
	else:
		uid = str(user["id"])
		if str(user["email"]) != email or str(user["display_name"]) != name:
			db.update_user(uid, email, name)
	sync.link_members(uid, email, name)
	var session := _new_session(uid, device_id)
	if not db.commit():
		db.rollback()
		return _fail("server_error")
	return session


const PASSWORD_SUB := "password:"  # google_sub of an account without Google


## For PasswordAuth: someone proved they read `email`. Signs in to its account,
## or a new one, after `save.call(user id)` stored the password in the same
## transaction. An account that was there already is signed out everywhere else.
## Returns what sign_in() does, plus "existed".
func sign_in_by_email(email: String, device_id: String, save: Callable) -> Dictionary:
	if device_id.is_empty() or device_id.length() > 64:
		return _fail("bad_device_id")
	db.begin()
	var user := db.user_by_id(str(db.password_for(email).get("user_id", "")))
	if user.is_empty():
		user = db.user_by_email(email)
	var uid := str(user.get("id", ""))
	var name := email.get_slice("@", 0).left(60)
	if user.is_empty():
		uid = Uuid7.generate()
		if not _create(uid, PASSWORD_SUB + uid, email, name):
			db.rollback()
			return _fail("server_error")
	else:
		db.delete_sessions_of(uid)
	sync.link_members(uid, email, name)
	save.call(uid)
	var session := _new_session(uid, device_id)
	if not db.commit():
		db.rollback()
		return _fail("server_error")
	session["existed"] = not user.is_empty()
	return session


func _create(uid: String, sub: String, email: String, name: String) -> bool:
	if not db.create_user(uid, sub, email, name):
		return false
	sync.server_write(Schema.user_scope(uid), "profile", uid, {"display_name": name, "default_currency": "USD"}, uid)
	return true


## Another session for an account that has just proved who it is (a second
## copy of the app finishing the same Google sign-in).
func open_session(uid: String, device_id: Variant) -> Dictionary:
	if db.user_by_id(uid).is_empty():
		return _fail("bad_identity")
	if not (device_id is String) or device_id.is_empty() or device_id.length() > 64:
		return _fail("bad_device_id")
	db.begin()
	var session := _new_session(uid, device_id)
	if not db.commit():
		db.rollback()
		return _fail("server_error")
	return session


## Exchanges a refresh token for a new access + refresh token (rotation).
func refresh(token: Variant) -> Dictionary:
	if not (token is String) or token.is_empty():
		return _fail("bad_refresh")
	var h := Tokens.sha256_hex(token)
	var s := db.session_by_refresh(h)
	if s.is_empty() or int(s["expires_at"]) < _now():
		return _fail("bad_refresh")
	var user := db.user_by_id(str(s["user_id"]))
	if user.is_empty():
		return _fail("bad_refresh")
	var new_refresh := Tokens.random_token()
	# Keep the hash the client just used as prev_hash, so a lost response
	# can be retried once with the same token.
	db.rotate_session(str(s["id"]), Tokens.sha256_hex(new_refresh), h, _now() + REFRESH_TTL_S)
	return {
		"ok": true, "user": public_user(user), "session_id": str(s["id"]),
		"access": _access_token(str(user["id"]), str(s["id"])), "refresh": new_refresh,
	}


## Returns {"uid", "sid"} for a valid, unexpired access token whose session
## still exists; {} otherwise.
func verify_access(token: Variant) -> Dictionary:
	var p := Tokens.verify(_secret, token)
	if p.is_empty() or not (p.get("uid") is String) or not (p.get("sid") is String):
		return {}
	if not db.session_exists(p.sid):
		return {}
	return {"uid": p.uid, "sid": p.sid}


## Whether this server signed the token (also one that ran out since).
func made_here(token: Variant) -> bool:
	return Tokens.is_signed(_secret, token)


func logout(session_id: String) -> void:
	db.delete_session(session_id)


## Picks or changes the account's username (unique ignoring case) and renames
## the person in every group they're in.
## Returns {"ok": true, "user"} or {"ok": false, "code": "bad_username"|"username_taken"|...}.
func set_username(uid: String, raw: Variant) -> Dictionary:
	var username := Schema.normalize_username(raw)
	if username == "":
		return _fail("bad_username")
	db.begin()
	var holder := db.user_by_username(username)
	if not holder.is_empty() and str(holder["id"]) != uid:
		db.rollback()
		return _fail("username_taken")
	if db.user_by_id(uid).is_empty() or not db.set_username(uid, username):
		db.rollback()
		return _fail("server_error")
	sync.rename_user(uid, username)
	if not db.commit():
		db.rollback()
		return _fail("server_error")
	return {"ok": true, "user": public_user(db.user_by_id(uid))}


## Deletes the account: email, Google id, name, username, sessions and
## private profile are removed; in groups it shows as "Deleted user" (the
## expenses stay, so the others' balances still add up).
func delete_account(uid: String) -> Dictionary:
	if db.user_by_id(uid).is_empty():
		return _fail("bad_identity")
	db.begin()
	db.delete_user(uid)
	sync.forget_user(uid)
	if not db.commit():
		db.rollback()
		return _fail("server_error")
	return {"ok": true}


## What the account's own devices know about it. `username` is "" until chosen.
func public_user(user: Dictionary) -> Dictionary:
	var username: Variant = user.get("username")
	return {
		"id": str(user["id"]), "email": str(user["email"]), "display_name": str(user["display_name"]),
		"username": username if username is String else "",
		"google": not str(user["google_sub"]).begins_with(PASSWORD_SUB), "password": db.has_password(str(user["id"])),
	}


func _new_session(uid: String, device_id: String) -> Dictionary:
	var sid := Uuid7.generate()
	var refresh_token := Tokens.random_token()
	db.create_session(sid, uid, Tokens.sha256_hex(refresh_token), device_id, _now() + REFRESH_TTL_S)
	return {
		"ok": true, "user": public_user(db.user_by_id(uid)), "session_id": sid,
		"access": _access_token(uid, sid), "refresh": refresh_token,
	}


func _access_token(uid: String, sid: String) -> String:
	return Tokens.sign(_secret, {"uid": uid, "sid": sid, "exp": _now() + ACCESS_TTL_S})


static func _fail(code: String) -> Dictionary:
	return {"ok": false, "code": code}


static func _now() -> int:
	return int(Time.get_unix_time_from_system())

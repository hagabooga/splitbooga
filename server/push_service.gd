class_name PushService
extends RefCounted
## Web push notifications ("bob added Dinner · €45.00").
##
## Pushes are sent EMPTY (no payload, so no payload encryption is needed): a
## push just wakes the device's service worker, which then fetches the waiting
## messages from GET /auth/push/pending (proving itself with its subscription's
## secret `auth` key) and shows them. Each push is authorised with VAPID: a
## JWT signed ES256 with this server's P-256 key (settings.env PUSH_KEY).
##
## Messages for the same person within DEBOUNCE_MS go out as one push.

const DEBOUNCE_MS := 2000
const TTL_S := 86400
const MAX_FAILS := 5

var db: ServerDB
var host: Node
var subject := ""     # contact for the push services: the site's https URL
var _key: CryptoKey
var _public_b64 := ""
var _jwt_cache := {}  # audience -> {"jwt", "exp"}
var _due := {}        # user id -> ticks_msec when to push
## func(endpoint: String, headers: PackedStringArray) -> int (HTTP status). Tests substitute a fake.
var sender: Callable
var logger: Callable = func(_line: String): pass


func _init(p_db: ServerDB, p_host: Node, key_pem_b64: String, p_subject: String) -> void:
	db = p_db
	host = p_host
	subject = p_subject
	sender = _send_http
	if key_pem_b64 == "":
		return
	var key := CryptoKey.new()
	if key.load_from_string(Marshalls.base64_to_utf8(key_pem_b64)) != OK:
		return
	_key = key
	_public_b64 = _b64url(raw_public_key(key))


## The push services browsers use. The server calls the address a device gives
## it, so only these are accepted: any other could point it at machines on its
## own network. ("*." = any name below it.)
const HOSTS := ["fcm.googleapis.com", "updates.push.services.mozilla.com", "*.push.services.mozilla.com", "*.push.apple.com", "*.notify.windows.com"]
var extra_hosts: Array = []  # tests


## Whether `endpoint` is an address of a known push service.
func is_push_endpoint(endpoint: Variant) -> bool:
	if not (endpoint is String) or endpoint.length() > 1000:
		return false
	var re := RegEx.create_from_string("^https://([a-z0-9.-]+)/[A-Za-z0-9._~:/?&=%+,;@!$*-]*$")
	var m := re.search(endpoint)
	if m == null or m.get_end() != endpoint.length():
		return false
	var name := m.get_string(1)
	for h: String in HOSTS + extra_hosts:
		if name == h or (h.begins_with("*.") and name.ends_with(h.substr(1))):
			return true
	return false


func configured() -> bool:
	return _key != null and _public_b64 != ""


## The key apps subscribe with (applicationServerKey), base64url.
func public_key() -> String:
	return _public_b64


## Queues a message for each of `user_ids` and schedules their push.
func notify(user_ids: Array, title: String, body: String, tag: String) -> void:
	if not configured():
		return
	for uid in user_ids:
		db.queue_push(uid, title.left(120), body.left(300), tag.left(64))
		if not _due.has(uid):
			_due[uid] = Time.get_ticks_msec() + DEBOUNCE_MS


## Sends the pushes that are due (call every frame).
func poll() -> void:
	if _due.is_empty():
		return
	var now := Time.get_ticks_msec()
	for uid in _due.keys():
		if now >= _due[uid]:
			_due.erase(uid)
			for sub in db.push_subs_for(uid):
				_push(str(sub["endpoint"]))


func _push(endpoint: String) -> void:
	var headers := PackedStringArray([
		"TTL: %d" % TTL_S, "Urgency: normal",
		"Authorization: vapid t=%s, k=%s" % [_jwt_for(endpoint), _public_b64],
	])
	var status: int = await sender.call(endpoint, headers)
	if status >= 200 and status < 300:
		db.push_sub_ok(endpoint)
	elif status == 404 or status == 410:
		db.delete_push_sub(endpoint)  # the browser dropped this subscription
		logger.call("push: subscription gone (%d), removed" % status)
	else:
		var fails := db.push_sub_failed(endpoint)
		logger.call("push: %s answered %d (%d failures)" % [endpoint.get_slice("/", 2), status, fails])
		if fails >= MAX_FAILS:
			db.delete_push_sub(endpoint)


## VAPID JWT for the push service's origin (cached for an hour).
func _jwt_for(endpoint: String) -> String:
	var aud := "https://" + endpoint.get_slice("/", 2)
	var now := int(Time.get_unix_time_from_system())
	var c: Dictionary = _jwt_cache.get(aud, {})
	if not c.is_empty() and int(c.exp) - now > 3600:
		return c.jwt
	var exp := now + 12 * 3600
	var jwt := sign_jwt({"aud": aud, "exp": exp, "sub": subject}, _key)
	_jwt_cache[aud] = {"jwt": jwt, "exp": exp}
	return jwt


func _send_http(endpoint: String, headers: PackedStringArray) -> int:
	var req := HTTPRequest.new()
	req.timeout = 20.0
	req.max_redirects = 0  # never on to an address we didn't check
	host.add_child(req)
	if req.request(endpoint, headers, HTTPClient.METHOD_POST, "") != OK:
		req.queue_free()
		return 0
	var res: Array = await req.request_completed
	req.queue_free()
	return int(res[1]) if res[0] == HTTPRequest.RESULT_SUCCESS else 0


# ---------------------------------------------------------------- ES256

## A JWT signed with ECDSA P-256 / SHA-256 (JWS "ES256").
static func sign_jwt(claims: Dictionary, key: CryptoKey) -> String:
	var input := _b64url('{"typ":"JWT","alg":"ES256"}'.to_utf8_buffer()) + "." + _b64url(JSON.stringify(claims).to_utf8_buffer())
	var sig := Crypto.new().sign(HashingContext.HASH_SHA256, Tokens.sha256(input.to_utf8_buffer()), key)
	return input + "." + _b64url(der_to_raw(sig))


## mbedTLS gives an ASN.1 DER signature: SEQUENCE { INTEGER r, INTEGER s };
## JWS wants r and s as two 32-byte big-endian numbers.
static func der_to_raw(der: PackedByteArray) -> PackedByteArray:
	var i := 2 if der[1] < 0x80 else 2 + (der[1] & 0x7f)
	var out := PackedByteArray()
	for n in 2:
		var length := der[i + 1]
		var v := der.slice(i + 2, i + 2 + length)
		while v.size() > 32 and v[0] == 0:
			v = v.slice(1)
		var pad := PackedByteArray()
		pad.resize(32 - v.size())
		pad.fill(0)
		out.append_array(pad + v)
		i += 2 + length
	return out


## The uncompressed public point (65 bytes, 0x04 || X || Y): the last 65
## bytes of the key's SubjectPublicKeyInfo.
static func raw_public_key(key: CryptoKey) -> PackedByteArray:
	var lines := Array(key.save_to_string(true).split("\n")).filter(func(l: String): return l != "" and not l.begins_with("-----"))
	var der := Marshalls.base64_to_raw("".join(lines))
	return der.slice(der.size() - 65)


static func _b64url(bytes: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(bytes).replace("+", "-").replace("/", "_").replace("=", "")

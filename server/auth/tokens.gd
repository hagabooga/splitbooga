class_name Tokens
extends RefCounted
## Signed access tokens: base64url(json payload) + "." + base64url(HMAC-SHA256).
## Refresh tokens are opaque random strings; only their SHA-256 is stored.


static func sign(secret: PackedByteArray, payload: Dictionary) -> String:
	var body := b64url(JSON.stringify(payload).to_utf8_buffer())
	var mac := Crypto.new().hmac_digest(HashingContext.HASH_SHA256, secret, body.to_utf8_buffer())
	return body + "." + b64url(mac)


## Returns the payload if the signature is valid and not expired, else {}.
static func verify(secret: PackedByteArray, token: Variant) -> Dictionary:
	if not is_signed(secret, token):
		return {}
	var payload: Variant = Protocol.decode(b64url_decode(token.get_slice(".", 0)).get_string_from_utf8())
	if not (payload is Dictionary) or not (payload.get("exp") is int):
		return {}
	if payload.exp < int(Time.get_unix_time_from_system()):
		return {}
	return payload


static func is_signed(secret: PackedByteArray, token: Variant) -> bool:
	if not (token is String):
		return false
	var parts: PackedStringArray = token.split(".")
	if parts.size() != 2 or parts[0].is_empty() or parts[1].is_empty():
		return false
	var mac := Crypto.new().hmac_digest(HashingContext.HASH_SHA256, secret, parts[0].to_utf8_buffer())
	return constant_time_equal(mac, b64url_decode(parts[1]))


static func random_token(n_bytes: int = 32) -> String:
	return b64url(Crypto.new().generate_random_bytes(n_bytes))


static func sha256_hex(text: String) -> String:
	return sha256(text.to_utf8_buffer()).hex_encode()


static func sha256(bytes: PackedByteArray) -> PackedByteArray:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	if not bytes.is_empty():  # (updating with nothing is an engine error)
		ctx.update(bytes)
	return ctx.finish()


static func constant_time_equal(a: PackedByteArray, b: PackedByteArray) -> bool:
	if a.size() != b.size():
		return false
	var diff := 0
	for i in a.size():
		diff |= a[i] ^ b[i]
	return diff == 0


static func b64url(bytes: PackedByteArray) -> String:
	return Marshalls.raw_to_base64(bytes).replace("+", "-").replace("/", "_").replace("=", "")


static func b64url_decode(s: String) -> PackedByteArray:
	var t := s.replace("-", "+").replace("_", "/")
	while t.length() % 4 != 0:
		t += "="
	return Marshalls.base64_to_raw(t)

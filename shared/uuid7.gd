class_name Uuid7
extends RefCounted
## UUIDv7: 48-bit unix-ms timestamp + random bits. Time-sortable, safe to
## generate offline on any device without coordination.

static var _crypto: Crypto


static func generate(unix_ms: int = -1) -> String:
	if unix_ms < 0:
		unix_ms = int(Time.get_unix_time_from_system() * 1000.0)
	if _crypto == null:
		_crypto = Crypto.new()
	var rnd := _crypto.generate_random_bytes(10)
	var b := PackedByteArray()
	b.resize(16)
	for i in 6:
		b[i] = (unix_ms >> (8 * (5 - i))) & 0xFF
	b[6] = 0x70 | (rnd[0] & 0x0F)
	b[7] = rnd[1]
	b[8] = 0x80 | (rnd[2] & 0x3F)
	for i in 7:
		b[9 + i] = rnd[3 + i]
	return _format(b)


## Deterministic UUID (version 8, SHA-256 based) for ids that two devices must
## derive independently, e.g. the direct "friend" group between two users.
static func from_name(name: String) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(name.to_utf8_buffer())
	var h := ctx.finish()
	var b := h.slice(0, 16)
	b[6] = 0x80 | (b[6] & 0x0F)
	b[8] = 0x80 | (b[8] & 0x3F)
	return _format(b)


static func is_valid(s: Variant) -> bool:
	if not (s is String) or s.length() != 36:
		return false
	for i in 36:
		var c: String = s[i]
		if i == 8 or i == 13 or i == 18 or i == 23:
			if c != "-":
				return false
		elif not "0123456789abcdef".contains(c):
			return false
	return true


static func _format(b: PackedByteArray) -> String:
	var h := b.hex_encode()
	return "%s-%s-%s-%s-%s" % [h.substr(0, 8), h.substr(8, 4), h.substr(12, 4), h.substr(16, 4), h.substr(20, 12)]

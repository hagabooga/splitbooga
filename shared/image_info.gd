class_name ImageInfo
extends RefCounted
## What a photo file really is, read from its first bytes without decoding it:
## the server checks uploads with it, so nobody can pass off another kind of
## file as a photo, or a tiny file that unpacks to a picture so large that it
## crashes the apps of everyone in the group.

const MAX_SIDE := 10_000
const MAX_PIXELS := 40_000_000


## {"mime", "w", "h"}, or {} when it isn't a JPEG, PNG or WebP we can read.
static func read(b: PackedByteArray) -> Dictionary:
	if b.size() >= 24 and b.slice(0, 8) == PackedByteArray([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]):
		return _found("image/png", _be(b, 16, 4), _be(b, 20, 4))
	if b.size() >= 4 and b[0] == 0xFF and b[1] == 0xD8:
		return _jpeg(b)
	if b.size() >= 30 and b.slice(0, 4).get_string_from_ascii() == "RIFF" and b.slice(8, 12).get_string_from_ascii() == "WEBP":
		return _webp(b)
	return {}


## Whether `b` is a photo of the kind it's said to be and of a sane size.
static func is_acceptable(b: PackedByteArray, mime: String) -> bool:
	var i := read(b)
	return not i.is_empty() and i.mime == mime and i.w > 0 and i.h > 0 \
		and i.w <= MAX_SIDE and i.h <= MAX_SIDE and i.w * i.h <= MAX_PIXELS


static func _jpeg(b: PackedByteArray) -> Dictionary:
	var at := 2
	while at + 9 < b.size():
		if b[at] != 0xFF:
			return {}
		var marker := b[at + 1]
		if marker == 0xFF:  # padding
			at += 1
			continue
		if marker == 0x01 or (marker >= 0xD0 and marker <= 0xD8):  # no contents
			at += 2
			continue
		if marker >= 0xC0 and marker <= 0xCF and not marker in [0xC4, 0xC8, 0xCC]:
			return _found("image/jpeg", _be(b, at + 7, 2), _be(b, at + 5, 2))
		if marker == 0xDA or marker == 0xD9:  # the picture data, and no size before it
			return {}
		var length := _be(b, at + 2, 2)
		if length < 2:
			return {}
		at += 2 + length
	return {}


static func _webp(b: PackedByteArray) -> Dictionary:
	match b.slice(12, 16).get_string_from_ascii():
		"VP8 ":
			return _found("image/webp", _le(b, 26, 2) & 0x3FFF, _le(b, 28, 2) & 0x3FFF)
		"VP8L":
			var bits := _le(b, 21, 4)
			return _found("image/webp", (bits & 0x3FFF) + 1, ((bits >> 14) & 0x3FFF) + 1)
		"VP8X":
			return _found("image/webp", _le(b, 24, 3) + 1, _le(b, 27, 3) + 1)
	return {}


static func _found(mime: String, w: int, h: int) -> Dictionary:
	return {"mime": mime, "w": w, "h": h}


static func _be(b: PackedByteArray, at: int, n: int) -> int:
	var v := 0
	for i in n:
		v = (v << 8) | b[at + i]
	return v


static func _le(b: PackedByteArray, at: int, n: int) -> int:
	var v := 0
	for i in n:
		v |= b[at + i] << (8 * i)
	return v

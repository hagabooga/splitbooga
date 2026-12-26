class_name Receipts
extends RefCounted
## Receipt photos: shrink + re-encode before upload (longest side 1600 px,
## JPEG), content-addressed by SHA-256 so identical photos upload once.
##
## Which way up: phone cameras often store a photo sideways plus a note saying
## how to turn it (the EXIF orientation). Godot ignores that note and the
## re-encode drops it, so prepare() turns the pixels upright itself. People can
## turn a photo further: the receipt's `turns` (quarter turns clockwise, 1..3;
## left out when 0) says how to show it, without changing the stored photo.

const MAX_SIDE := 1600
const QUALITY := 0.8


## Returns {"ok": true, "bytes", "sha256", "mime", "size", "w", "h"} or
## {"ok": false, "error"}.
static func prepare(raw: PackedByteArray) -> Dictionary:
	var img := decode(raw)
	if img == null:
		return {"ok": false, "error": "unsupported_image"}
	var w := img.get_width()
	var h := img.get_height()
	var longest := maxi(w, h)
	if longest > MAX_SIDE:
		var k := float(MAX_SIDE) / float(longest)
		img.resize(maxi(1, roundi(w * k)), maxi(1, roundi(h * k)), Image.INTERPOLATE_BILINEAR)
	if img.get_format() != Image.FORMAT_RGB8:
		img.convert(Image.FORMAT_RGB8)
	orient(img, jpeg_orientation(raw))
	var quality := QUALITY
	var out := img.save_jpg_to_buffer(quality)
	while out.size() > Schema.MAX_RECEIPT_BYTES and quality > 0.3:
		quality -= 0.15
		out = img.save_jpg_to_buffer(quality)
	if out.is_empty() or out.size() > Schema.MAX_RECEIPT_BYTES:
		return {"ok": false, "error": "image_too_large"}
	return {
		"ok": true, "bytes": out, "sha256": sha256_hex(out), "mime": "image/jpeg",
		"size": out.size(), "w": img.get_width(), "h": img.get_height(),
	}


## The `receipt` field value for an expense.
static func meta(prepared: Dictionary) -> Dictionary:
	return {"sha256": prepared.sha256, "mime": prepared.mime, "size": prepared.size, "w": prepared.w, "h": prepared.h}


## How many quarter turns clockwise a receipt is shown with (0..3).
static func turns_of(receipt: Variant) -> int:
	return posmod(int(receipt.get("turns", 0)), 4) if receipt is Dictionary else 0


## The receipt value shown with `turns` quarter turns (none: the key is left
## out, so a photo turned back round is exactly what it was).
static func with_turns(receipt: Dictionary, turns: int) -> Dictionary:
	var r := receipt.duplicate()
	turns = posmod(turns, 4)
	if turns == 0:
		r.erase("turns")
	else:
		r["turns"] = turns
	return r


## Turns `img` (in place) by `turns` quarter turns clockwise; returns it.
static func turned(img: Image, turns: int) -> Image:
	if img.get_width() < 2 or img.get_height() < 2:
		return img  # (Image can't turn a single row or column)
	match posmod(turns, 4):
		1:
			img.rotate_90(CLOCKWISE)
		2:
			img.rotate_180()
		3:
			img.rotate_90(COUNTERCLOCKWISE)
	return img


## Puts `img` the right way up for EXIF orientation `o` (1 = already is;
## 2..8 = mirrored and/or turned, as cameras write it).
static func orient(img: Image, o: int) -> void:
	if o < 2 or o > 8 or img.get_width() < 2 or img.get_height() < 2:
		return
	match o:
		2:
			img.flip_x()
		3:
			img.rotate_180()
		4:
			img.flip_y()
		5:
			img.rotate_90(CLOCKWISE)
			img.flip_x()
		6:
			img.rotate_90(CLOCKWISE)
		7:
			img.rotate_90(CLOCKWISE)
			img.flip_y()
		8:
			img.rotate_90(COUNTERCLOCKWISE)


## A JPEG's EXIF orientation (1..8), or 1 when it has none (or isn't a JPEG).
## Reads the headers before the picture data: the APP1 "Exif" segment's
## first directory, tag 0x0112.
static func jpeg_orientation(raw: PackedByteArray) -> int:
	if raw.size() < 4 or raw[0] != 0xFF or raw[1] != 0xD8:
		return 1
	var i := 2
	while i + 4 <= raw.size():
		if raw[i] != 0xFF:
			return 1
		var marker := raw[i + 1]
		if marker == 0xFF:
			i += 1  # padding
			continue
		if marker == 0x01 or (marker >= 0xD0 and marker <= 0xD8):
			i += 2  # markers without a length
			continue
		if marker == 0xDA or marker == 0xD9:
			return 1  # the picture data starts: no orientation before it
		var length := (raw[i + 2] << 8) | raw[i + 3]
		if length < 2:
			return 1
		var start := i + 4
		var end := mini(i + 2 + length, raw.size())
		if marker == 0xE1 and end - start >= 14 and raw.slice(start, start + 6) == PackedByteArray([0x45, 0x78, 0x69, 0x66, 0, 0]):
			return _tiff_orientation(raw, start + 6, end)
		i += 2 + length
	return 1


## The orientation tag in a TIFF block (EXIF's layout) at raw[t..end).
static func _tiff_orientation(raw: PackedByteArray, t: int, end: int) -> int:
	var little: bool
	if raw[t] == 0x49 and raw[t + 1] == 0x49:  # "II"
		little = true
	elif raw[t] == 0x4D and raw[t + 1] == 0x4D:  # "MM"
		little = false
	else:
		return 1
	var dir := t + _u32(raw, t + 4, little)
	if dir < t + 8 or dir + 2 > end:
		return 1
	for k in _u16(raw, dir, little):
		var e := dir + 2 + k * 12
		if e + 12 > end:
			return 1
		if _u16(raw, e, little) == 0x0112:
			var o := _u16(raw, e + 8, little)  # a SHORT: the first two bytes of the value
			return o if o >= 1 and o <= 8 else 1
	return 1


static func _u16(b: PackedByteArray, at: int, little: bool) -> int:
	return (b[at] | (b[at + 1] << 8)) if little else ((b[at] << 8) | b[at + 1])


static func _u32(b: PackedByteArray, at: int, little: bool) -> int:
	if little:
		return b[at] | (b[at + 1] << 8) | (b[at + 2] << 16) | (b[at + 3] << 24)
	return (b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]


static func decode(raw: PackedByteArray) -> Image:
	if raw.size() < 12:
		return null
	var img := Image.new()
	var err := ERR_FILE_UNRECOGNIZED
	if raw[0] == 0xFF and raw[1] == 0xD8:
		err = img.load_jpg_from_buffer(raw)
	elif raw[0] == 0x89 and raw[1] == 0x50 and raw[2] == 0x4E and raw[3] == 0x47:
		err = img.load_png_from_buffer(raw)
	elif raw.slice(0, 4).get_string_from_ascii() == "RIFF" and raw.slice(8, 12).get_string_from_ascii() == "WEBP":
		err = img.load_webp_from_buffer(raw)
	return img if err == OK and not img.is_empty() else null


## The photo as a texture, shown `turns` quarter turns clockwise.
static func texture(raw: PackedByteArray, turns: int = 0) -> ImageTexture:
	var img := decode(raw)
	return ImageTexture.create_from_image(turned(img, turns)) if img else null


static func sha256_hex(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()

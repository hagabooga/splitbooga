class_name Receipts
extends RefCounted
## Receipt photos: shrink + re-encode before upload (longest side 1600 px,
## JPEG), content-addressed by SHA-256 so identical photos upload once.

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


static func texture(raw: PackedByteArray) -> ImageTexture:
	var img := decode(raw)
	return ImageTexture.create_from_image(img) if img else null


static func sha256_hex(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()

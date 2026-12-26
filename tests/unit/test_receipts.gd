extends TestCase
## Receipt photos come out upright whatever way the camera stored them (its
## EXIF orientation note), and can be turned further without changing them.


## 64x32, its top-left quarter red: where the red ends up shows which way the
## photo was turned.
func _marked() -> Image:
	var img := Image.create_empty(64, 32, false, Image.FORMAT_RGB8)
	img.fill(Color.WHITE)
	img.fill_rect(Rect2i(0, 0, 32, 16), Color.RED)
	return img


## `img` as a JPEG whose EXIF says orientation `o`, in either byte order (the
## little-endian one has another tag first, like real cameras).
func _jpeg(img: Image, o: int, little: bool = false) -> PackedByteArray:
	var tiff := PackedByteArray()
	if little:
		tiff.append_array(PackedByteArray([0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 2, 0]))
		tiff.append_array(PackedByteArray([0x0F, 0x01, 2, 0, 4, 0, 0, 0, 0x41, 0x42, 0x43, 0]))  # Make "ABC"
		tiff.append_array(PackedByteArray([0x12, 0x01, 3, 0, 1, 0, 0, 0, o, 0, 0, 0]))
	else:
		tiff.append_array(PackedByteArray([0x4D, 0x4D, 0, 0x2A, 0, 0, 0, 8, 0, 1]))
		tiff.append_array(PackedByteArray([0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, o, 0, 0]))
	tiff.append_array(PackedByteArray([0, 0, 0, 0]))
	var app1 := PackedByteArray([0x45, 0x78, 0x69, 0x66, 0, 0])  # "Exif\0\0"
	app1.append_array(tiff)
	var n := app1.size() + 2
	var jpg := img.save_jpg_to_buffer(0.95)
	var out := jpg.slice(0, 2)
	out.append_array(PackedByteArray([0xFF, 0xE1, n >> 8, n & 0xFF]))
	out.append_array(app1)
	out.append_array(jpg.slice(2))
	return out


func _red(img: Image, x: int, y: int) -> bool:
	var c := img.get_pixel(x, y)
	return c.r > 0.7 and c.g < 0.35


## Prepares `raw` like an attached photo and decodes what would be uploaded.
func _upright(raw: PackedByteArray) -> Image:
	var p := Receipts.prepare(raw)
	check(p.ok, "prepared: %s" % str(p.get("error", "")))
	return Receipts.decode(p.bytes) if p.ok else Image.create_empty(1, 1, false, Image.FORMAT_RGB8)


func test_camera_orientation_is_applied() -> void:
	eq(Receipts.jpeg_orientation(_jpeg(_marked(), 6)), 6, "read (big-endian)")
	eq(Receipts.jpeg_orientation(_jpeg(_marked(), 8, true)), 8, "read (little-endian, after another tag)")
	eq(Receipts.jpeg_orientation(_marked().save_jpg_to_buffer()), 1, "no note: as stored")
	eq(Receipts.jpeg_orientation(_marked().save_png_to_buffer()), 1, "not a JPEG")
	eq(Receipts.jpeg_orientation(PackedByteArray([0xFF, 0xD8, 0xFF, 0xE1, 0, 40, 0x45])), 1, "cut short: as stored")
	# Each orientation: [size after, a spot that must be red, a spot that mustn't].
	var want := {
		1: [Vector2i(64, 32), Vector2i(8, 8), Vector2i(56, 8)],
		2: [Vector2i(64, 32), Vector2i(56, 8), Vector2i(8, 8)],     # mirrored
		3: [Vector2i(64, 32), Vector2i(56, 24), Vector2i(8, 8)],    # upside down
		4: [Vector2i(64, 32), Vector2i(8, 24), Vector2i(8, 8)],     # mirrored top to bottom
		5: [Vector2i(32, 64), Vector2i(8, 24), Vector2i(24, 8)],    # mirrored and turned
		6: [Vector2i(32, 64), Vector2i(24, 8), Vector2i(8, 8)],     # a phone held upright
		7: [Vector2i(32, 64), Vector2i(24, 48), Vector2i(8, 8)],
		8: [Vector2i(32, 64), Vector2i(8, 56), Vector2i(8, 8)],     # held the other way
	}
	for o in want:
		var img := _upright(_jpeg(_marked(), o, o % 2 == 0))
		eq(img.get_size(), want[o][0], "orientation %d: size" % o)
		check(_red(img, want[o][1].x, want[o][1].y), "orientation %d: red at %s" % [o, want[o][1]])
		check(not _red(img, want[o][2].x, want[o][2].y), "orientation %d: not red at %s" % [o, want[o][2]])
	# PNGs (no such note) and big photos still work: shrunk, then turned.
	var big := Image.create_empty(3200, 1000, false, Image.FORMAT_RGB8)
	big.fill(Color.WHITE)
	eq(_upright(_jpeg(big, 6)).get_size(), Vector2i(500, 1600), "shrunk to 1600 and stood up")
	eq(_upright(_marked().save_png_to_buffer()).get_size(), Vector2i(64, 32))


func test_turns() -> void:
	var r := {"sha256": "a".repeat(64), "mime": "image/jpeg", "size": 1000, "w": 64, "h": 32}
	eq(Receipts.turns_of(r), 0, "none")
	eq(Receipts.turns_of(null), 0)
	var turned := Receipts.with_turns(r, 1)
	eq(turned.turns, 1)
	check(not r.has("turns"), "the original is left alone")
	eq(Receipts.turns_of(Receipts.with_turns(r, 7)), 3, "seven quarter turns: three")
	eq(Receipts.with_turns(turned, 4), r, "round to the start: exactly as it was")
	eq(Receipts.with_turns(turned, -1).turns, 3, "the other way")
	# Shown turned: a quarter turn stands it up.
	var bytes := _marked().save_png_to_buffer()
	eq(Receipts.texture(bytes, 1).get_size(), Vector2(32, 64))
	eq(Receipts.texture(bytes, 2).get_size(), Vector2(64, 32))
	var shown := Receipts.turned(_marked(), 1)
	check(_red(shown, 24, 8) and not _red(shown, 8, 8), "clockwise: the top-left corner goes top-right")
	shown = Receipts.turned(_marked(), 3)
	check(_red(shown, 8, 56) and not _red(shown, 8, 8), "anticlockwise: top-left goes bottom-left")
	# What the server accepts.
	for t in [1, 2, 3]:
		eq(Schema.validate_receipt(Receipts.with_turns(r, t)), "", "%d turns" % t)
	for bad in [0, 4, -1, "1", 1.5]:
		var v := r.duplicate()
		v["turns"] = bad
		eq(Schema.validate_receipt(v), "bad_turns", "turns %s" % str(bad))
	var extra := r.duplicate()
	extra["flip"] = true
	eq(Schema.validate_receipt(extra), "bad_receipt", "nothing else")

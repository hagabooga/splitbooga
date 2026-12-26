extends TestCase
## The app's font. In browsers it's all there is: a symbol it lacks shows as a box.


## Every symbol the app itself writes (currency signs, dashes, arrows...).
func test_font_has_every_symbol() -> void:
	var font := UiKit.font()
	check(font is FontVariation, "our own font loads")
	eq(UiKit.make_theme().default_font, font, "and the app uses it")
	var inter: Font = (font as FontVariation).base_font
	eq(inter.get_font_name(), "Inter")
	for ch in "₹₩₦₱฿₺₴₽€£¥₪₫":
		check(inter.has_char(ch.unicode_at(0)), "currency sign " + ch)
	var dirs := ["res://client", "res://shared"]
	while not dirs.is_empty():
		var dir: String = dirs.pop_back()
		for d in DirAccess.get_directories_at(dir):
			dirs.append(dir + "/" + d)
		for f in DirAccess.get_files_at(dir):
			if not f.ends_with(".gd"):
				continue
			for line in FileAccess.get_file_as_string(dir + "/" + f).split("\n"):
				if line.strip_edges().begins_with("#"):
					continue
				for ch in line.get_slice("  #", 0):
					if ch.unicode_at(0) > 126 and not _drawable(font, ch):
						check(false, "%s has %s (U+%04X), which the font lacks" % [f, ch, ch.unicode_at(0)])
	check(_drawable(font, "א"), "Hebrew, from the font behind it")


func _drawable(font: Font, ch: String) -> bool:
	return font.has_char(ch.unicode_at(0)) or font.fallbacks.any(func(b: Font): return b.has_char(ch.unicode_at(0)))


## The settings of the font really work (wrong names are ignored silently).
func test_font_settings() -> void:
	var font: FontVariation = UiKit.font()
	var width := func(f: Font, s: String) -> float: return f.get_string_size(s, HORIZONTAL_ALIGNMENT_LEFT, -1, 40).x
	eq(width.call(font, "1111"), width.call(font, "8888"), "digits are equally wide")
	check(width.call(font.base_font, "1111") < width.call(font.base_font, "8888"), "(they aren't by themselves)")
	check(width.call(font, "Dinner at the harbour") > width.call(font.base_font, "Dinner at the harbour"), "a little bolder than regular")

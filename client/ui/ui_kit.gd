class_name UiKit
extends RefCounted
## Shared look & widget factories for all screens (mobile-first). Colors are
## a palette (dark, light, or a theme people made: set_palette()); widgets
## read it when they're built, so the shell rebuilds the screens after
## switching (AppUi.apply_theme).

static var dark := false
# Colours from the mascot: her pastel pink hoodie (#ffc6c4; the accent is
# deepened so white text on it stays readable), her teal skirt and hair tips
# (#89d8df) and her dark hair (text).
static var BG := Color("#fff8f8")
static var CARD := Color("#ffffff")
static var TEXT := Color("#2a2433")
static var MUTED := Color("#76687a")
static var ACCENT := Color("#c4456a")
static var ACCENT_DARK := Color("#a33656")
static var ACCENT_SOFT := Color("#ffe8ea")
static var ACCENT_2 := Color("#89d8df")   # teal, for small touches
static var OWED := Color("#127a85")    # money coming to you
static var OWE := Color("#b45309")     # money you owe
static var DANGER := Color("#b83a2e")
static var LINE := Color("#f0dfe1")
static var HOVER := Color("#fff0f1")
static var READ_ONLY := Color("#faf1f2")
static var PRIMARY_DISABLED := Color("#eeb4c3")
static var DANGER_HOVER := Color("#fbeceb")
static var DANGER_PRESSED := Color("#f6d9d6")
static var TOAST := Color("#2f2838")
static var TOAST_TEXT := Color("#ffffff")
static var LINK := Color("#a33656")    # link-style buttons
static var ON_ACCENT := Color("#ffffff")  # writing on the accent: top bar, main buttons

const LIGHT := {
	"BG": "#fff8f8", "CARD": "#ffffff", "TEXT": "#2a2433", "MUTED": "#76687a", "ACCENT": "#c4456a",
	"ACCENT_DARK": "#a33656", "ACCENT_SOFT": "#ffe8ea", "ACCENT_2": "#89d8df", "OWED": "#127a85", "OWE": "#b45309",
	"DANGER": "#b83a2e", "LINE": "#f0dfe1", "HOVER": "#fff0f1", "READ_ONLY": "#faf1f2", "PRIMARY_DISABLED": "#eeb4c3",
	"DANGER_HOVER": "#fbeceb", "DANGER_PRESSED": "#f6d9d6", "TOAST": "#2f2838", "TOAST_TEXT": "#ffffff", "LINK": "#a33656",
	"ON_ACCENT": "#ffffff",
}
const DARK := {
	"BG": "#15121a", "CARD": "#211b25", "TEXT": "#f3e9ee", "MUTED": "#ad9ead", "ACCENT": "#c4456a",
	"ACCENT_DARK": "#a33656", "ACCENT_SOFT": "#3d1f2a", "ACCENT_2": "#6cc7cf", "OWED": "#6fd3dc", "OWE": "#f0a052",
	"DANGER": "#f0705f", "LINE": "#382d3a", "HOVER": "#2c232f", "READ_ONLY": "#1b161e", "PRIMARY_DISABLED": "#5e3546",
	"DANGER_HOVER": "#3a2321", "DANGER_PRESSED": "#4a2a27", "TOAST": "#40353f", "TOAST_TEXT": "#ffffff", "LINK": "#ff9bb8",
	"ON_ACCENT": "#ffffff",
}

## Every palette colour, the way the theme maker lists them:
## [key, name, what it colours].
const COLOR_INFO := [
	["BG", "Background", "Behind everything"],
	["CARD", "Cards and fields", "Lists, boxes and text fields"],
	["TEXT", "Text", "Most of the writing"],
	["MUTED", "Quiet text", "Hints, dates and captions"],
	["LINE", "Lines", "Edges of cards, fields and buttons"],
	["ACCENT", "Accent", "The top bar and main buttons"],
	["ON_ACCENT", "Writing on the accent", "Text on the top bar and main buttons"],
	["ACCENT_DARK", "Accent, pressed", "Main buttons while pressed"],
	["ACCENT_SOFT", "Accent, soft", "Pressed buttons and picked items"],
	["PRIMARY_DISABLED", "Main button, not ready", "Main buttons that can't be pressed yet"],
	["ACCENT_2", "Loading bar", "The bar under the top bar while syncing"],
	["LINK", "Links", "Buttons that look like links"],
	["OWED", "You're owed", "Money coming to you"],
	["OWE", "You owe", "Money you owe, and \"not synced yet\""],
	["DANGER", "Danger", "Delete buttons and errors"],
	["DANGER_HOVER", "Danger, under the pointer", "Delete buttons with the mouse over them"],
	["DANGER_PRESSED", "Danger, pressed", "Delete buttons while pressed"],
	["HOVER", "Under the pointer", "Buttons and cards with the mouse over them"],
	["READ_ONLY", "Can't change", "Fields and buttons that are switched off"],
	["TOAST", "Messages", "The short messages at the bottom"],
	["TOAST_TEXT", "Writing on messages", "Text of those messages"],
]


## Switches to the built-in dark or light palette.
static func set_dark(on: bool) -> void:
	set_palette(DARK if on else LIGHT)


## Switches the palette: {KEY: Color or "#rrggbb"} (keys not given keep their
## colour). Then rebuild the theme and the screens (AppUi.apply_theme).
static func set_palette(p: Dictionary) -> void:
	BG = _pick(p, "BG", BG)
	CARD = _pick(p, "CARD", CARD)
	TEXT = _pick(p, "TEXT", TEXT)
	MUTED = _pick(p, "MUTED", MUTED)
	ACCENT = _pick(p, "ACCENT", ACCENT)
	ACCENT_DARK = _pick(p, "ACCENT_DARK", ACCENT_DARK)
	ACCENT_SOFT = _pick(p, "ACCENT_SOFT", ACCENT_SOFT)
	ACCENT_2 = _pick(p, "ACCENT_2", ACCENT_2)
	OWED = _pick(p, "OWED", OWED)
	OWE = _pick(p, "OWE", OWE)
	DANGER = _pick(p, "DANGER", DANGER)
	LINE = _pick(p, "LINE", LINE)
	HOVER = _pick(p, "HOVER", HOVER)
	READ_ONLY = _pick(p, "READ_ONLY", READ_ONLY)
	PRIMARY_DISABLED = _pick(p, "PRIMARY_DISABLED", PRIMARY_DISABLED)
	DANGER_HOVER = _pick(p, "DANGER_HOVER", DANGER_HOVER)
	DANGER_PRESSED = _pick(p, "DANGER_PRESSED", DANGER_PRESSED)
	TOAST = _pick(p, "TOAST", TOAST)
	TOAST_TEXT = _pick(p, "TOAST_TEXT", TOAST_TEXT)
	LINK = _pick(p, "LINK", LINK)
	ON_ACCENT = _pick(p, "ON_ACCENT", ON_ACCENT)
	dark = BG.get_luminance() < 0.5


## The palette in use: {KEY: Color}.
static func palette() -> Dictionary:
	return {
		"BG": BG, "CARD": CARD, "TEXT": TEXT, "MUTED": MUTED, "ACCENT": ACCENT, "ACCENT_DARK": ACCENT_DARK,
		"ACCENT_SOFT": ACCENT_SOFT, "ACCENT_2": ACCENT_2, "OWED": OWED, "OWE": OWE, "DANGER": DANGER, "LINE": LINE,
		"HOVER": HOVER, "READ_ONLY": READ_ONLY, "PRIMARY_DISABLED": PRIMARY_DISABLED, "DANGER_HOVER": DANGER_HOVER,
		"DANGER_PRESSED": DANGER_PRESSED, "TOAST": TOAST, "TOAST_TEXT": TOAST_TEXT, "LINK": LINK, "ON_ACCENT": ON_ACCENT,
	}


static func _pick(p: Dictionary, key: String, now: Color) -> Color:
	if not p.has(key):
		return now
	var v: Variant = p[key]
	if v is Color:
		return v
	return Color(str(v)) if Color.html_is_valid(str(v)) else now

const CATEGORIES := ["General", "Food & drink", "Groceries", "Transport", "Housing", "Utilities", "Entertainment", "Shopping", "Travel", "Other"]


static func label(text: String, size: int = 17, color: Color = TEXT, wrap: bool = true) -> Label:
	var l := Label.new()
	l.text = text
	if wrap:
		l.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	else:
		l.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


## Single line, ellipsis when too long.
static func line(text: String, size: int = 15, color: Color = MUTED) -> Label:
	return label(text, size, color, false)


## Single line that always shows in full (for amounts and units next to an
## expanding label; ellipsis labels would shrink to nothing there).
static func tag(text: String, size: int = 17, color: Color = TEXT) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_font_size_override("font_size", size)
	l.add_theme_color_override("font_color", color)
	return l


static func section(text: String) -> Label:
	var l := line(text.to_upper(), 13, MUTED)
	l.custom_minimum_size.y = 26
	l.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	return l


static func spacer(h: int) -> Control:
	var c := Control.new()
	c.custom_minimum_size.y = h
	return c


## Switches a button between the green primary look and the plain one
## (tabs: the selected one is primary).
static func set_primary(b: Button, on: bool) -> void:
	if on:
		b.add_theme_stylebox_override("normal", box(ACCENT, 12, 12))
		b.add_theme_stylebox_override("hover", box(ACCENT_DARK, 12, 12))
		b.add_theme_stylebox_override("pressed", box(ACCENT_DARK, 12, 12))
		for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			b.add_theme_color_override(state, ON_ACCENT)
	else:
		for st in ["normal", "hover", "pressed"]:
			b.remove_theme_stylebox_override(st)
		for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
			b.remove_theme_color_override(state)


static func button(text: String, primary: bool = false) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 52
	if primary:
		b.add_theme_stylebox_override("normal", box(ACCENT, 12, 12))
		b.add_theme_stylebox_override("hover", box(ACCENT_DARK, 12, 12))
		b.add_theme_stylebox_override("pressed", box(ACCENT_DARK, 12, 12))
		b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), 12, 12, ACCENT_DARK))
		b.add_theme_stylebox_override("disabled", box(PRIMARY_DISABLED, 12, 12))
		for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_disabled_color"]:
			b.add_theme_color_override(state, ON_ACCENT)
	return b


# Drawn from text, so they stay sharp on every screen. Google's logo as Google
# publishes it; the others are white, to take the colour of the button's text.
const ICON_GOOGLE := """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 48 48" width="24" height="24">
<path fill="#EA4335" d="M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z"/>
<path fill="#4285F4" d="M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z"/>
<path fill="#FBBC05" d="M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z"/>
<path fill="#34A853" d="M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z"/></svg>"""
const ICON_EMAIL := """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="#fff" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">
<rect x="2.5" y="4.5" width="19" height="15" rx="2.5"/><path d="M3.5 6.5 L12 13 L20.5 6.5"/></svg>"""
const ICON_SIZE := 22
static var _icons := {}


static func icon(svg: String) -> Texture2D:
	if not _icons.has(svg):
		var img := Image.new()
		if img.load_svg_from_string(svg, 4.0) != OK:
			return null
		img.generate_mipmaps()
		_icons[svg] = ImageTexture.create_from_image(img)
	return _icons[svg]


## An icon at the left edge of a button, in `color` (white = as drawn).
static func set_icon(b: Button, svg: String, color: Color) -> void:
	b.icon = icon(svg)
	b.icon_alignment = HORIZONTAL_ALIGNMENT_LEFT
	b.texture_filter = CanvasItem.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	b.add_theme_constant_override("icon_max_width", ICON_SIZE)
	for state in ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_focus_color", "icon_hover_pressed_color"]:
		b.add_theme_color_override(state, color)
	b.add_theme_color_override("icon_disabled_color", Color(color, 0.45))


## Google's sign-in button. Its colours are Google's (their rules: the logo in
## its own colours, on white, never on ours), so it's the same in every theme.
static func google_button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 52
	var line := Color("#747775")
	b.add_theme_stylebox_override("normal", box(Color.WHITE, 12, 12, line))
	b.add_theme_stylebox_override("hover", box(Color("#f1f3f4"), 12, 12, line))
	b.add_theme_stylebox_override("pressed", box(Color("#e3e5e8"), 12, 12, line))
	b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), 12, 12, ACCENT))
	b.add_theme_stylebox_override("disabled", box(Color("#e6e3e6"), 12, 12, line))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "font_hover_pressed_color"]:
		b.add_theme_color_override(state, Color("#1f1f1f"))
	b.add_theme_color_override("font_disabled_color", Color("#6f6c70"))
	set_icon(b, ICON_GOOGLE, Color.WHITE)
	return b


## For destructive actions: red outline, red text.
static func danger_button(text: String) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 52
	style_danger(b)
	return b


static func style_danger(b: Button) -> void:
	b.add_theme_stylebox_override("normal", box(CARD, 12, 12, DANGER))
	b.add_theme_stylebox_override("hover", box(DANGER_HOVER, 12, 12, DANGER))
	b.add_theme_stylebox_override("pressed", box(DANGER_PRESSED, 12, 12, DANGER))
	b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), 12, 12, DANGER))
	b.add_theme_stylebox_override("disabled", box(BG, 12, 12, LINE))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(state, DANGER)
	b.add_theme_color_override("font_disabled_color", MUTED)


static func link_button(text: String, color: Color = LINK) -> Button:
	var b := Button.new()
	b.text = text
	b.flat = true
	b.custom_minimum_size.y = 44
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(state, color)
	return b


## A tappable card. Put content in card.get_meta("body") (a VBoxContainer).
static func card_button(min_h: int = 72) -> Button:
	var b := Button.new()
	b.custom_minimum_size.y = min_h
	b.add_theme_stylebox_override("normal", box(CARD, 12, 14, LINE))
	b.add_theme_stylebox_override("hover", box(HOVER, 12, 14, LINE))
	b.add_theme_stylebox_override("pressed", box(ACCENT_SOFT, 12, 14, LINE))
	b.add_theme_stylebox_override("focus", box(Color(0, 0, 0, 0), 12, 14, ACCENT))
	var body := VBoxContainer.new()
	body.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	body.offset_left = 16
	body.offset_right = -16
	body.alignment = BoxContainer.ALIGNMENT_CENTER
	body.add_theme_constant_override("separation", 2)
	body.mouse_filter = Control.MOUSE_FILTER_IGNORE
	b.add_child(body)
	b.set_meta("body", body)
	return b


## A two-column row inside a card button: left (title + subtitle), right value.
static func card_row(card: Button, title: String, subtitle: String, value: String = "", value_color: Color = TEXT) -> void:
	var body: VBoxContainer = card.get_meta("body")
	var top := HBoxContainer.new()
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var t := line(title, 18, TEXT)
	t.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top.add_child(t)
	if value != "":
		var v := tag(value, 17, value_color)
		v.mouse_filter = Control.MOUSE_FILTER_IGNORE
		top.add_child(v)
	body.add_child(top)
	if subtitle != "":
		var s := line(subtitle, 14, MUTED)
		s.mouse_filter = Control.MOUSE_FILTER_IGNORE
		body.add_child(s)


static func panel(pad: int = 14) -> PanelContainer:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", box(CARD, 12, pad, LINE))
	return p


static func line_edit(placeholder: String, text: String = "") -> LineEdit:
	var e := LineEdit.new()
	e.placeholder_text = placeholder
	e.text = text
	e.custom_minimum_size.y = 48
	return e


static func amount_edit(placeholder: String = "0.00", text: String = "") -> LineEdit:
	var e := line_edit(placeholder, text)
	e.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER_DECIMAL
	e.alignment = HORIZONTAL_ALIGNMENT_RIGHT
	return e


static func email_edit(placeholder: String) -> LineEdit:
	var e := line_edit(placeholder)
	e.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_EMAIL_ADDRESS
	return e


## Calls fn(text) whenever the field's text changes, however it changed. In a
## phone's browser Godot puts typed text in with set_text(), which doesn't
## emit text_changed, so this watches the text itself (cheap: one compare per frame).
static func on_text_change(edit: LineEdit, fn: Callable) -> void:
	var w := TextWatcher.new()
	w.edit = edit
	w.fn = fn
	w.last = edit.text
	edit.add_child(w)


class TextWatcher extends Node:
	var edit: LineEdit
	var fn: Callable
	var last := ""

	func _process(_delta: float) -> void:
		if edit.text != last:
			last = edit.text
			fn.call(last)


## Puts the cursor in `c` when the screen opens, except on phones (Android,
## iOS, or a phone's browser), where that would pop up the keyboard unasked.
static func autofocus(c: Control) -> void:
	if OS.has_feature("mobile") or OS.has_feature("web_android") or OS.has_feature("web_ios"):
		return
	c.grab_focus.call_deferred()


## For usernames: the email keyboard skips auto-capitals and autocorrect.
static func username_edit(placeholder: String, text: String = "") -> LineEdit:
	var e := line_edit(placeholder, text)
	e.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_EMAIL_ADDRESS
	e.max_length = Schema.USERNAME_MAX + 1  # room for a typed "@"
	return e


static func option(items: Array, selected: int = 0) -> OptionButton:
	var o := OptionButton.new()
	o.custom_minimum_size.y = 48
	for i in items.size():
		o.add_item(str(items[i]), i)
	if selected >= 0 and selected < items.size():
		o.select(selected)
	return o


static func currency_option(selected_code: String) -> OptionButton:
	var codes := Currencies.codes()
	var o := OptionButton.new()
	o.custom_minimum_size.y = 48
	for i in codes.size():
		o.add_item("%s  %s" % [codes[i], Currencies.symbol(codes[i]).strip_edges()], i)
		o.set_item_metadata(i, codes[i])
		if codes[i] == selected_code:
			o.select(i)
	return o


static func selected_meta(o: OptionButton) -> Variant:
	return o.get_item_metadata(o.selected) if o.selected >= 0 else null


static func field(caption: String, control: Control) -> VBoxContainer:
	var v := VBoxContainer.new()
	v.add_theme_constant_override("separation", 4)
	v.add_child(line(caption, 14, MUTED))
	v.add_child(control)
	return v


static func hrow(children: Array, separation: int = 8) -> HBoxContainer:
	var h := HBoxContainer.new()
	h.add_theme_constant_override("separation", separation)
	for c in children:
		h.add_child(c)
	return h


static func expand(c: Control) -> Control:
	c.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return c


static func box(color: Color, radius: int, pad: int, border: Color = Color(0, 0, 0, 0)) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = color
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad
	s.content_margin_right = pad
	s.content_margin_top = pad * 0.6
	s.content_margin_bottom = pad * 0.6
	if border.a > 0.0:
		s.set_border_width_all(1)
		s.border_color = border
	return s


const MONTHS := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const MONTH_NAMES := ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]


## "2026-11" -> "November 2026".
static func month_name(year_month: String) -> String:
	var m := year_month.substr(5, 2).to_int()
	if m < 1 or m > 12:
		return year_month
	return "%s %s" % [MONTH_NAMES[m - 1], year_month.left(4)]


## "2026-11-28" -> "Nov 28" (adds the year when it isn't this year).
static func short_date(iso: String) -> String:
	if not Schema.is_valid_date(iso):
		return iso
	var y := iso.substr(0, 4)
	var s := "%s %d" % [MONTHS[iso.substr(5, 2).to_int() - 1], iso.substr(8, 2).to_int()]
	if y != Schema.today().substr(0, 4):
		s += ", " + y
	return s


## Unix seconds -> local "Nov 28, 14:05".
static func format_time(unix_s: int) -> String:
	var bias: int = Time.get_time_zone_from_system().get("bias", 0)
	var d := Time.get_datetime_dict_from_unix_time(unix_s + bias * 60)
	return "%s %d, %02d:%02d" % [MONTHS[d.month - 1], d.day, d.hour, d.minute]


## Creation time encoded in a UUIDv7 (unix seconds).
static func uuid7_time(id: String) -> int:
	return id.replace("-", "").substr(0, 12).hex_to_int() / 1000


## "You" -> "you" when used as an object ("Bob paid you").
static func obj(name: String) -> String:
	return "you" if name == "You" else name


## Signed money for "your position" displays.
static func position_text(net: Dictionary) -> String:
	if net.is_empty():
		return "settled up"
	var parts := []
	var curs := net.keys()
	curs.sort()
	for cur in curs:
		var v: int = net[cur]
		parts.append(("you're owed " if v > 0 else "you owe ") + Money.format(absi(v), cur))
	return ", ".join(parts)


## Ledger.approx_total() as two short lines, or "" when there's nothing to add:
## "In total: about €34.10 owed to you" + "In EUR at rates of 27 Nov (not counted: KWD)".
## `who` names the other side ("" = your overall position).
static func approx_text(t: Dictionary, who: String = "") -> String:
	if t.is_empty():
		return ""
	var amount := Money.format(absi(int(t.value)), str(t.currency))
	var line1 := ""
	if int(t.value) == 0:
		line1 = "In total: about even"
	elif who == "":
		line1 = ("In total: about %s owed to you" if int(t.value) > 0 else "In total: you owe about %s") % amount
	else:
		line1 = ("In total: %s owes you about %s" % [who, amount]) if int(t.value) > 0 else ("In total: you owe %s about %s" % [who, amount])
	var line2 := "Converted to %s at rates of %s" % [t.currency, short_date(str(t.date))]
	if not t.missing.is_empty():
		line2 += " (no rate for %s)" % ", ".join(t.missing)
	return line1 + "\n" + line2


static func position_color(net: Dictionary) -> Color:
	if net.is_empty():
		return MUTED
	var pos := 0
	var neg := 0
	for cur in net:
		if net[cur] > 0:
			pos += 1
		else:
			neg += 1
	return OWED if pos >= neg else OWE


## Inter (client/fonts, SIL Open Font License): unlike Godot's own font it has
## every currency sign, and browsers have no other font to fall back on. The
## built-in one still fills in what Inter lacks (Hebrew). Read as it is (its
## .import says "keep"), like the mascot.
const FONT_FILE := "res://client/fonts/Inter.ttf"
const FONT_WEIGHT := 500
static var _font: Font


static func font() -> Font:
	if _font != null:
		return _font
	var bytes := FileAccess.get_file_as_bytes(FONT_FILE)
	if bytes.is_empty():
		return ThemeDB.fallback_font
	var inter := FontFile.new()
	inter.data = bytes
	var v := FontVariation.new()
	v.base_font = inter
	# (By tag: names like "wght" are ignored without a word.) tnum: digits all
	# equally wide, so amounts line up.
	var ts := TextServerManager.get_primary_interface()
	v.variation_opentype = {ts.name_to_tag("wght"): FONT_WEIGHT}
	v.opentype_features = {ts.name_to_tag("tnum"): 1}
	v.fallbacks = [ThemeDB.fallback_font]
	_font = v
	return _font


static func make_theme() -> Theme:
	var t := Theme.new()
	t.default_font = font()
	t.default_font_size = 18
	for type in ["Label", "Button", "LineEdit", "TextEdit", "OptionButton", "CheckBox", "CheckButton"]:
		t.set_color("font_color", type, TEXT)
	t.set_color("font_hover_color", "Button", TEXT)
	t.set_color("font_pressed_color", "Button", TEXT)
	t.set_color("font_focus_color", "Button", TEXT)
	t.set_color("font_hover_color", "OptionButton", TEXT)
	t.set_color("font_hover_color", "CheckBox", TEXT)
	t.set_color("font_pressed_color", "CheckBox", TEXT)
	t.set_color("font_hover_color", "CheckButton", TEXT)
	t.set_color("font_pressed_color", "CheckButton", TEXT)
	t.set_color("font_placeholder_color", "LineEdit", MUTED)
	t.set_color("font_placeholder_color", "TextEdit", MUTED)
	t.set_color("caret_color", "LineEdit", TEXT)
	t.set_color("caret_color", "TextEdit", TEXT)
	var field_box := box(CARD, 10, 12, LINE)
	var field_focus := box(CARD, 10, 12, ACCENT)
	for type in ["LineEdit", "TextEdit"]:
		t.set_stylebox("normal", type, field_box)
		t.set_stylebox("focus", type, field_focus)
		t.set_stylebox("read_only", type, box(READ_ONLY, 10, 12, LINE))
	t.set_stylebox("normal", "Button", box(CARD, 12, 12, LINE))
	t.set_stylebox("hover", "Button", box(HOVER, 12, 12, LINE))
	t.set_stylebox("pressed", "Button", box(ACCENT_SOFT, 12, 12, LINE))
	t.set_stylebox("disabled", "Button", box(READ_ONLY, 12, 12, LINE))
	t.set_stylebox("focus", "Button", box(Color(0, 0, 0, 0), 12, 12, ACCENT))
	for type in ["OptionButton"]:
		t.set_stylebox("normal", type, box(CARD, 10, 12, LINE))
		t.set_stylebox("hover", type, box(HOVER, 10, 12, LINE))
		t.set_stylebox("pressed", type, box(ACCENT_SOFT, 10, 12, LINE))
		t.set_stylebox("focus", type, box(Color(0, 0, 0, 0), 10, 12, ACCENT))
	for type in ["CheckBox", "CheckButton"]:
		var empty := StyleBoxEmpty.new()
		for st in ["normal", "hover", "pressed", "focus", "hover_pressed"]:
			t.set_stylebox(st, type, empty)
	t.set_stylebox("panel", "PopupMenu", box(CARD, 8, 8, LINE))
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_hover_color", "PopupMenu", TEXT)
	t.set_stylebox("hover", "PopupMenu", box(ACCENT_SOFT, 6, 6))
	t.set_font_size("font_size", "PopupMenu", 18)
	t.set_constant("v_separation", "PopupMenu", 12)
	t.set_stylebox("panel", "AcceptDialog", box(CARD, 0, 16))  # the frame below draws the rounded corners
	# Dialog frame: reaches up over the title bar (otherwise the title floats
	# over the screen behind it), with a soft shadow.
	var frame := box(CARD, 14, 0, LINE)
	frame.expand_margin_top = 44
	frame.expand_margin_left = 4
	frame.expand_margin_right = 4
	frame.expand_margin_bottom = 4
	frame.shadow_color = Color(0, 0, 0, 0.2)
	frame.shadow_size = 16
	t.set_stylebox("embedded_border", "Window", frame)
	t.set_stylebox("embedded_unfocused_border", "Window", frame)
	t.set_constant("title_height", "Window", 44)
	t.set_font_size("title_font_size", "Window", 18)
	t.set_color("title_color", "Window", TEXT)
	return t

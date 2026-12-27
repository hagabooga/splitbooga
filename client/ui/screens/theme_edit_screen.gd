class_name ThemeEditScreen
extends Screen
## Make or change a theme of your own: a name and a colour for everything the
## app colours (UiKit.COLOR_INFO), each picked with a colour picker, and a
## preview that follows along. "Save and use" keeps it and puts it on.

const STARTS := ["The colours in use now", "Dark", "Light"]

var theme_id := ""          # "" = a new theme
var _name_text := ""
var _colors := {}           # KEY -> Color, as picked so far
var _start := 0             # new themes: which STARTS it began from
var _ready_once := false
var _swatch := {}           # KEY -> Panel showing the colour
var _hex := {}              # KEY -> Label with its #code
var _preview: VBoxContainer
var _preview_queued := false
var _picker_popup: PopupPanel


static func make(p_id: String = "") -> ThemeEditScreen:
	var s := ThemeEditScreen.new()
	s.theme_id = p_id
	return s


func is_form() -> bool:
	return true


func build() -> void:
	if not _ready_once:  # (build() runs again on a theme change: keep what's picked)
		_ready_once = true
		var t := Themes.find(theme_id) if theme_id != "" else {}
		if t.is_empty():
			theme_id = ""
			_colors = UiKit.palette()
			_name_text = "Theme %d" % (Themes.custom().size() + 1)
		else:
			_colors = Themes.palette("custom:" + theme_id, false)
			_name_text = str(t.name)
	title = "Edit theme" if theme_id != "" else "New theme"

	var name_edit := UiKit.line_edit("e.g. Mint, Night, Pink", _name_text)
	name_edit.max_length = Themes.NAME_MAX
	UiKit.on_text_change(name_edit, func(t: String): _name_text = t)
	body.add_child(UiKit.field("Name", name_edit))
	if theme_id == "":
		var start := UiKit.option(STARTS, _start)
		start.item_selected.connect(func(i: int): _start_from.call_deferred(i))
		body.add_child(UiKit.field("Start from", start))

	body.add_child(UiKit.section("Preview"))
	_preview = VBoxContainer.new()
	body.add_child(_preview)
	_fill_preview()

	body.add_child(UiKit.section("Colours"))
	body.add_child(UiKit.label("Tap a colour to change it.", 14, UiKit.MUTED))
	_swatch.clear()
	_hex.clear()
	for info in UiKit.COLOR_INFO:
		body.add_child(_color_row(info))

	body.add_child(error_slot())
	var save := UiKit.button("Save and use", true)
	save.pressed.connect(_save)
	body.add_child(save)
	if theme_id != "":
		var del := UiKit.danger_button("Delete theme")
		del.pressed.connect(func():
			confirm("Delete theme", "Delete \"%s\"? This can't be undone." % _name_text.strip_edges(), "Delete", func():
				Themes.delete(theme_id)
				nav.pop()
				nav.apply_theme.call_deferred()))
		body.add_child(del)


func _color_row(info: Array) -> Button:
	var key: String = info[0]
	var card := UiKit.card_button(68)
	var row := HBoxContainer.new()
	row.mouse_filter = MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 12)
	var dot := Panel.new()
	dot.custom_minimum_size = Vector2(40, 40)
	dot.size_flags_vertical = SIZE_SHRINK_CENTER
	dot.mouse_filter = MOUSE_FILTER_IGNORE
	row.add_child(dot)
	var words := VBoxContainer.new()
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.add_theme_constant_override("separation", 0)
	for l in [UiKit.line(str(info[1]), 17, UiKit.TEXT), UiKit.line(str(info[2]), 13, UiKit.MUTED)]:
		l.mouse_filter = MOUSE_FILTER_IGNORE
		words.add_child(l)
	row.add_child(words)
	var hex := UiKit.tag("", 14, UiKit.MUTED)
	hex.mouse_filter = MOUSE_FILTER_IGNORE
	hex.size_flags_vertical = SIZE_SHRINK_CENTER
	row.add_child(hex)
	(card.get_meta("body") as VBoxContainer).add_child(row)
	card.name = "Colour_" + key
	_swatch[key] = dot
	_hex[key] = hex
	_show_colour(key)
	card.pressed.connect(func(): _pick(key, str(info[1])))
	return card


func _show_colour(key: String) -> void:
	var c: Color = _colors[key]
	(_swatch[key] as Panel).add_theme_stylebox_override("panel", UiKit.box(c, 10, 0, Color(0.5, 0.5, 0.5, 0.6)))
	(_hex[key] as Label).text = "#" + c.to_html(false)


## A colour picker for one colour, in the middle of the screen.
func _pick(key: String, label: String) -> void:
	if _picker_popup and is_instance_valid(_picker_popup):
		_picker_popup.queue_free()
	var pop := PopupPanel.new()
	pop.add_theme_stylebox_override("panel", UiKit.box(UiKit.CARD, 14, 14, UiKit.LINE))
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	pop.add_child(col)
	col.add_child(UiKit.line(label, 17, UiKit.TEXT))
	var picker := ColorPicker.new()
	picker.edit_alpha = false
	if "edit_intensity" in picker:
		picker.set("edit_intensity", false)  # (HDR brightness: not for an app's colours)
	picker.color_modes_visible = false
	picker.presets_visible = false
	picker.can_add_swatches = false
	picker.color = _colors[key]
	picker.color_changed.connect(func(c: Color): set_colour(key, c))
	col.add_child(picker)
	var done := UiKit.button("Done", true)
	done.pressed.connect(pop.hide)
	col.add_child(done)
	pop.popup_hide.connect(pop.queue_free)
	add_child(pop)
	_picker_popup = pop
	pop.popup_centered()


## Picks `c` for `key` (the picker calls this as it moves).
func set_colour(key: String, c: Color) -> void:
	c.a = 1.0
	_colors[key] = c
	if _swatch.has(key) and is_instance_valid(_swatch[key]):
		_show_colour(key)
	if not _preview_queued:  # once per frame, however fast the picker moves
		_preview_queued = true
		_fill_preview.call_deferred()


func _start_from(i: int) -> void:
	_start = i
	match i:
		1:
			_colors = Themes.palette("dark", true)
		2:
			_colors = Themes.palette("light", false)
		_:
			_colors = UiKit.palette()
	restyle()


func _save() -> void:
	var colors := {}
	for k in _colors:
		colors[k] = "#" + (_colors[k] as Color).to_html(false)
	var r := Themes.save({"id": theme_id, "name": _name_text, "colors": colors})
	if not r.ok:
		show_error("Give it a name." if r.error == "no_name" else "You already have %d themes, the most you can keep." % Themes.MAX_CUSTOM)
		return
	theme_id = r.id
	react("cheer")
	nav.pop()
	nav.set_theme_choice.call_deferred("custom:" + theme_id)


## A small copy of the app in these colours: the top bar, two expenses, the
## buttons, a link, a delete and a message.
func _fill_preview() -> void:
	_preview_queued = false
	if not is_instance_valid(_preview):
		return
	clear(_preview)
	var k := _colors
	var frame := PanelContainer.new()
	frame.add_theme_stylebox_override("panel", UiKit.box(k.BG, 12, 0, k.LINE))
	_preview.add_child(frame)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	frame.add_child(col)

	var bar := PanelContainer.new()
	var bar_style := UiKit.box(k.ACCENT, 0, 10)
	bar_style.corner_radius_top_left = 12
	bar_style.corner_radius_top_right = 12
	bar.add_theme_stylebox_override("panel", bar_style)
	bar.add_child(UiKit.line("Boogawise", 18, k.ON_ACCENT))
	col.add_child(bar)
	var loading := ColorRect.new()
	loading.color = k.ACCENT_2
	loading.custom_minimum_size.y = 3
	col.add_child(loading)

	var pad := MarginContainer.new()
	for side in ["left", "right", "top", "bottom"]:
		pad.add_theme_constant_override("margin_" + side, 10)
	col.add_child(pad)
	var inner := VBoxContainer.new()
	inner.add_theme_constant_override("separation", 8)
	pad.add_child(inner)
	inner.add_child(_mini_card(k, "Dinner", "Dec 3 · Food & drink", "you lent $12.00", k.OWED))
	inner.add_child(_mini_card(k, "Taxi", "Dec 4 · not synced yet", "you borrowed $4.50", k.OWE))
	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 8)
	buttons.add_child(_mini_button("Save", k.ACCENT, k.ON_ACCENT, Color(0, 0, 0, 0)))
	buttons.add_child(_mini_button("Cancel", k.CARD, k.TEXT, k.LINE))
	buttons.add_child(_mini_button("Delete", k.CARD, k.DANGER, k.DANGER))
	inner.add_child(buttons)
	inner.add_child(UiKit.line("Privacy policy", 15, k.LINK))
	var toast := PanelContainer.new()
	toast.add_theme_stylebox_override("panel", UiKit.box(k.TOAST, 10, 10))
	toast.add_child(UiKit.line("Saved. It syncs when you're online.", 14, k.TOAST_TEXT))
	inner.add_child(toast)


func _mini_card(k: Dictionary, what: String, sub: String, amount: String, amount_color: Color) -> Control:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", UiKit.box(k.CARD, 10, 10, k.LINE))
	var row := HBoxContainer.new()
	p.add_child(row)
	var words := VBoxContainer.new()
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.add_theme_constant_override("separation", 0)
	words.add_child(UiKit.line(what, 16, k.TEXT))
	words.add_child(UiKit.line(sub, 13, k.MUTED))
	row.add_child(words)
	var a := UiKit.tag(amount, 14, amount_color)
	a.size_flags_vertical = SIZE_SHRINK_CENTER
	row.add_child(a)
	return p


func _mini_button(text: String, bg: Color, fg: Color, edge: Color) -> Control:
	var p := PanelContainer.new()
	p.add_theme_stylebox_override("panel", UiKit.box(bg, 10, 10, edge))
	p.size_flags_horizontal = SIZE_EXPAND_FILL
	var l := UiKit.tag(text, 15, fg)
	l.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	p.add_child(l)
	return p

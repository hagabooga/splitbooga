class_name ImageViewerScreen
extends Screen
## A photo on its own, filling the screen (an expense's receipt): pinch,
## double-tap, the mouse wheel or the − and + buttons zoom in and out; drag to
## move around; the arrow button turns it a quarter turn. Back closes it, and
## a turn is handed back then (to save). The mascot steps aside meanwhile.

var sha := ""
var start_turns := 0          # how it's turned when it opens
## Called with the new turns when the viewer closes with the photo turned
## differently, to keep it that way. Empty: turning is just for looking, and
## `only_for_now` says so the first time it's turned.
var on_turned := Callable()
var only_for_now := ""
var view: ZoomView
var _note: Label
var _spinner: Spinner
var _hint: PanelContainer
var _hint_text: Label
var _hint_tween: Tween
var _told := false
var _minus: Button
var _plus: Button


static func make(p_sha: String, p_turns: int = 0, p_on_turned: Callable = Callable(), p_only_for_now: String = "") -> ImageViewerScreen:
	var s := ImageViewerScreen.new()
	s.sha = p_sha
	s.start_turns = posmod(p_turns, 4)
	s.on_turned = p_on_turned
	s.only_for_now = p_only_for_now
	s.title = "Receipt"
	return s


## A photo to tap for the viewer: a button with a circle going round until
## show_photo() puts the picture in it. `open` makes the viewer (an
## ImageViewerScreen) when it's tapped, once the picture shows.
static func photo_button(nav_node: Node, height: int, open: Callable) -> Button:
	var b := Button.new()
	b.flat = true
	b.custom_minimum_size.y = height
	b.tooltip_text = "Tap to zoom in"
	var pic := TextureRect.new()
	pic.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	pic.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	pic.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	pic.mouse_filter = MOUSE_FILTER_IGNORE
	b.add_child(pic)
	b.set_meta("picture", pic)
	b.set_meta("spinner", Spinner.over(b, UiKit.ACCENT))
	b.pressed.connect(func():
		if pic.texture and is_instance_valid(nav_node):
			nav_node.push(open.call()))
	return b


## Loading is over: shows the picture (null: there's none to show).
static func show_photo(b: Button, texture: Texture2D) -> void:
	(b.get_meta("picture") as TextureRect).texture = texture
	(b.get_meta("spinner") as Spinner).hide()


func wants_mascot() -> bool:
	return false


func set_bottom_room(_px: float) -> void:
	pass  # the photo has the whole screen (the mascot steps aside)


## Back: hand the turn over, if it changed and there's someone to keep it.
func closing() -> void:
	if view and view.texture and view.turns != start_turns and on_turned.is_valid():
		on_turned.call(view.turns)


func is_form() -> bool:
	return true


func build() -> void:
	vertical_scroll_mode = SCROLL_MODE_DISABLED
	for side in ["left", "right", "top", "bottom"]:
		_pad.add_theme_constant_override("margin_" + side, 0)
	_pad.size_flags_vertical = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 0)
	view = ZoomView.new()
	view.size_flags_vertical = SIZE_EXPAND_FILL
	view.size_flags_horizontal = SIZE_EXPAND_FILL
	body.add_child(view)

	_spinner = Spinner.over(view, Color.WHITE)
	_note = UiKit.label("", 16, Color(1, 1, 1, 0.85))
	_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_note.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_note.offset_left = 24
	_note.offset_right = -24
	_note.mouse_filter = MOUSE_FILTER_IGNORE
	view.add_child(_note)

	# How it works, for a moment (on a dark pill: readable over any photo).
	var pill := PanelContainer.new()
	pill.add_theme_stylebox_override("panel", UiKit.box(Color(0, 0, 0, 0.6), 16, 8))
	pill.mouse_filter = MOUSE_FILTER_IGNORE
	_hint_text = UiKit.tag("", 14, Color.WHITE)
	pill.add_child(_hint_text)
	pill.set_anchors_and_offsets_preset(PRESET_CENTER_TOP)
	pill.grow_horizontal = GROW_DIRECTION_BOTH
	pill.offset_top = 12
	pill.visible = false
	_hint = pill
	view.add_child(pill)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 16)
	row.set_anchors_and_offsets_preset(PRESET_CENTER_BOTTOM)
	row.grow_horizontal = GROW_DIRECTION_BOTH
	row.grow_vertical = GROW_DIRECTION_BEGIN
	row.offset_bottom = -20
	_minus = _round_button("−", "Zoom out")
	_minus.pressed.connect(func(): view.zoom_by(1.0 / 1.6, null, true))
	_plus = _round_button("+", "Zoom in")
	_plus.pressed.connect(func(): view.zoom_by(1.6, null, true))
	var turn := _round_button("", "Turn a quarter turn")
	var arrow := TurnIcon.new()
	arrow.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	arrow.mouse_filter = MOUSE_FILTER_IGNORE
	turn.add_child(arrow)
	turn.pressed.connect(func(): view.turn_by(1, true))
	turn.name = "Turn"
	row.add_child(_minus)
	row.add_child(_plus)
	row.add_child(turn)
	row.visible = false
	view.add_child(row)
	view.zoom_changed.connect(func(z: float):
		_minus.disabled = z <= 1.001
		_plus.disabled = z >= ZoomView.MAX_ZOOM - 0.001)
	view.turned.connect(func(_t: int):
		if not on_turned.is_valid() and only_for_now != "" and not _told:
			_told = true
			_say(only_for_now, 4.0))
	_load(row)


func _round_button(text: String, tip: String) -> Button:
	var b := Button.new()
	b.text = text
	b.tooltip_text = tip
	b.custom_minimum_size = Vector2(56, 56)
	b.add_theme_font_size_override("font_size", 28)
	b.add_theme_stylebox_override("normal", UiKit.box(Color(0, 0, 0, 0.55), 28, 0, Color(1, 1, 1, 0.25)))
	b.add_theme_stylebox_override("hover", UiKit.box(Color(0.15, 0.12, 0.17, 0.75), 28, 0, Color(1, 1, 1, 0.4)))
	b.add_theme_stylebox_override("pressed", UiKit.box(UiKit.ACCENT, 28, 0))
	b.add_theme_stylebox_override("disabled", UiKit.box(Color(0, 0, 0, 0.3), 28, 0))
	b.add_theme_stylebox_override("focus", UiKit.box(Color(0, 0, 0, 0), 28, 0, UiKit.ACCENT))
	for state in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		b.add_theme_color_override(state, Color.WHITE)
	b.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.35))
	return b


## A message on the pill at the top for a few seconds.
func _say(text: String, seconds: float) -> void:
	_hint_text.text = text
	_hint.modulate.a = 1.0
	_hint.visible = true
	if _hint_tween:
		_hint_tween.kill()
	_hint_tween = create_tween()
	_hint_tween.tween_interval(seconds)
	_hint_tween.tween_property(_hint, "modulate:a", 0.0, 0.6)
	_hint_tween.tween_callback(_hint.hide)


func _load(buttons: Control) -> void:
	var bytes: PackedByteArray = await app.blobs.fetch(sha)
	if not is_instance_valid(view):
		return
	_spinner.hide()
	var img := Receipts.decode(bytes) if not bytes.is_empty() else null
	if img == null:
		_note.text = "The photo isn't available yet: it's still uploading from the other device, or you're offline."
		return
	img.generate_mipmaps()  # sharp when drawn smaller than it is (see ZoomView)
	view.texture = ImageTexture.create_from_image(img)
	view.turns = start_turns
	_note.text = ""
	buttons.visible = true
	var touch := DisplayServer.is_touchscreen_available()
	_say("Pinch or double-tap to zoom, drag to move" if touch else "Scroll or double-click to zoom, drag to move", 2.5)


## A clockwise arrow round a circle, drawn (phone fonts may not have one).
class TurnIcon extends Control:
	func _draw() -> void:
		var c := size * 0.5
		var r := minf(size.x, size.y) * 0.24
		var end := deg_to_rad(235.0)
		draw_arc(c, r, deg_to_rad(-60.0), end, 40, Color.WHITE, maxf(2.0, r * 0.22), true)
		# The head at the end, pointing on round (clockwise: the angle grows).
		var at := c + Vector2(cos(end), sin(end)) * r
		var along := Vector2(-sin(end), cos(end))
		var out := Vector2(cos(end), sin(end))
		var h := r * 0.62
		draw_colored_polygon(PackedVector2Array([at + along * h, at + out * h * 0.7, at - out * h * 0.7]), Color.WHITE)

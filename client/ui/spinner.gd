class_name Spinner
extends Control
## A circle going round where a photo will be, while it loads.

const LOOP_S := 0.9
const SIDE := 44.0

var color := Color.WHITE
var _t := 0.0


## Puts one in the middle of `parent`. Hide it once there's something to see.
static func over(parent: Control, p_color: Color) -> Spinner:
	var s := Spinner.new()
	s.color = p_color
	s.mouse_filter = MOUSE_FILTER_IGNORE
	s.set_anchors_preset(PRESET_CENTER)
	s.offset_left = -SIDE / 2.0
	s.offset_top = -SIDE / 2.0
	s.offset_right = SIDE / 2.0
	s.offset_bottom = SIDE / 2.0
	parent.add_child(s)
	return s


func _process(delta: float) -> void:
	if is_visible_in_tree():
		_t = fmod(_t + delta / LOOP_S, 1.0)
		queue_redraw()


func _draw() -> void:
	var r := size.x * 0.5 - 3.0
	draw_arc(size * 0.5, r, 0.0, TAU, 40, Color(color, 0.2), 4.0, true)
	var from := _t * TAU
	draw_arc(size * 0.5, r, from, from + TAU * 0.28, 16, color, 4.0, true)

class_name ZoomView
extends Control
## A picture to zoom into, move around and turn (a receipt photo). It starts
## fitted to the space. Zoom: pinch with two fingers, double-tap (or
## double-click), the mouse wheel, a trackpad pinch, or zoom_by(). Move: drag
## with a finger or the mouse. Turn: turn_by(), a quarter turn at a time.
## It never gets smaller than the fit and never leaves the view.

signal zoom_changed(zoom: float)
signal turned(turns: int)

const MAX_ZOOM := 8.0          # times the fitted size
const DOUBLE_TAP_ZOOM := 2.5
const TAP_MS := 300            # the longest press that counts as a tap
const DOUBLE_TAP_MS := 350     # the most time between the two taps of a double-tap
const TAP_MOVE := 16.0         # how far (px) a finger may move during a tap
const WHEEL_STEP := 1.15
const TURN_SECONDS := 0.25

var background := Color("#0b090d")

var texture: Texture2D:
	set(t):
		texture = t
		reset()

## 1 = the whole picture fits; 2 = twice that, and so on.
var zoom := 1.0
## Where the picture's middle is, from the middle of this view, in pixels.
var pan := Vector2.ZERO
## Quarter turns clockwise (0..3). Setting it shows the whole picture that way
## up; turn_by() turns it from where it is.
var turns: int:
	get:
		return _turns
	set(t):
		_turns = posmod(t, 4)
		reset()

var _turns := 0
var _angle := 0.0             # the angle shown (and where a turn is headed)
var _turn_from := {}          # while turning: what was shown when it started
var _turn_t := 1.0            # how far through the turn (eased), 0..1
var _touches := {}            # finger index -> position
var _pinch := {}              # while two fingers are down: where they started
var _mouse_down := false
var _last_mouse := Vector2.ZERO
var _down_at := Vector2.ZERO
var _down_ms := 0
var _moved := false
var _last_tap_ms := -100000
var _last_tap_at := Vector2.ZERO
var _tween: Tween


func _init() -> void:
	mouse_filter = MOUSE_FILTER_STOP
	clip_contents = true
	# Zoomed out, the picture is drawn smaller than it is: without mipmaps
	# (made by whoever sets `texture`) small print would shimmer.
	texture_filter = TEXTURE_FILTER_LINEAR_WITH_MIPMAPS


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_set_view(zoom, pan)  # e.g. the phone turned: still in view


## How many screen pixels one picture pixel takes at zoom `z`.
func scale_for(z: float) -> float:
	if texture == null or size.x <= 0.0 or size.y <= 0.0:
		return 1.0
	var t := _turned_size()
	return minf(size.x / t.x, size.y / t.y) * z


## The picture's rectangle on screen, the way it's turned, in this view's
## coordinates.
func picture_rect() -> Rect2:
	if texture == null:
		return Rect2()
	var d := _turned_size() * scale_for(zoom)
	return Rect2(size * 0.5 + pan - d * 0.5, d)


## Back to the whole picture (turned as it is).
func reset() -> void:
	_stop_tween()
	_angle = _turns * PI / 2.0
	_set_view(1.0, Vector2.ZERO)


## Zooms by `factor`, keeping the point `at` (this view's coordinates; the
## middle when null) where it is on screen.
func zoom_by(factor: float, at: Variant = null, animate: bool = false) -> void:
	var p: Vector2 = at if at is Vector2 else size * 0.5
	if animate:
		_animate_zoom(zoom * factor, p)
	else:
		_stop_tween()
		var z := clampf(zoom * factor, 1.0, MAX_ZOOM)
		_set_view(z, _pan_keeping(p, zoom, pan, z))


## Turns the picture a quarter turn clockwise per step (negative: the other
## way) about the middle of the view, keeping the zoom and what's in the middle.
func turn_by(quarters: int = 1, animate: bool = false) -> void:
	if texture == null or quarters == 0:
		return
	var from := {"angle": _shown_angle(), "scale": _shown_scale(), "pan": _shown_pan()}
	_stop_tween()  # a turn already going finishes at once (`from` is where it had got to)
	var s0 := scale_for(zoom)
	var pan0 := pan
	_turns = posmod(_turns + quarters, 4)
	_angle += quarters * PI / 2.0
	# Turning about the view's middle turns the picture's offset from it too;
	# the fit (so the scale) changes when width and height swap.
	_set_view(zoom, pan0.rotated(quarters * PI / 2.0) * (scale_for(zoom) / s0))
	turned.emit(_turns)
	if animate and is_inside_tree():
		_turn_from = from
		_turn_t = 0.0
		_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
		_tween.tween_method(func(t: float):
			_turn_t = t
			queue_redraw(), 0.0, 1.0, TURN_SECONDS)
		_tween.tween_callback(_end_turn)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), background)
	if texture == null:
		return
	var d := texture.get_size() * _shown_scale()
	draw_set_transform(size * 0.5 + _shown_pan(), _shown_angle(), Vector2.ONE)
	draw_texture_rect(texture, Rect2(-d * 0.5, d), false)
	draw_set_transform_matrix(Transform2D.IDENTITY)


# ================================================================ the view

## The picture's size the way it's turned (a quarter turn swaps width and height).
func _turned_size() -> Vector2:
	var t := texture.get_size()
	return Vector2(t.y, t.x) if _turns % 2 == 1 else t


## The pan that keeps the picture point under `p` (at zoom z0 with pan0) under
## `p` at zoom z1. (On screen: p = middle + pan + turned picture point * scale.)
func _pan_keeping(p: Vector2, z0: float, pan0: Vector2, z1: float) -> Vector2:
	var c := size * 0.5
	return (p - c) - (p - c - pan0) * (z1 / z0)


func _set_view(z: float, p: Vector2) -> void:
	zoom = clampf(z, 1.0, MAX_ZOOM)
	pan = _clamped(p, zoom)
	queue_redraw()
	zoom_changed.emit(zoom)


## The picture always covers the view where it's bigger than it, and is
## centred where it's smaller.
func _clamped(p: Vector2, z: float) -> Vector2:
	if texture == null:
		return Vector2.ZERO
	var room := ((_turned_size() * scale_for(z) - size) * 0.5).max(Vector2.ZERO)
	return p.clamp(-room, room)


# While turning, what's drawn goes from `_turn_from` to the view (angle, size
# and offset together); otherwise it's the view itself.

func _shown_angle() -> float:
	if _turn_from.is_empty():
		return _angle
	return lerpf(_turn_from.angle, _angle, _turn_t)


func _shown_scale() -> float:
	if _turn_from.is_empty():
		return scale_for(zoom)
	return lerpf(_turn_from.scale, scale_for(zoom), _turn_t)


## The offset swings round the middle with the picture, ending at the view's.
func _shown_pan() -> Vector2:
	if _turn_from.is_empty():
		return pan
	var swing: float = _angle - _turn_from.angle
	var k: float = _shown_scale() / _turn_from.scale
	var swung: Vector2 = (_turn_from.pan as Vector2).rotated(swing * _turn_t) * k
	var landed: Vector2 = (_turn_from.pan as Vector2).rotated(swing) * (scale_for(zoom) / _turn_from.scale)
	return swung + (pan - landed) * _turn_t


## (The angle isn't wrapped round here: a turn pressed during this one goes
## on from where this one was, the short way.)
func _end_turn() -> void:
	_turn_from = {}
	_turn_t = 1.0
	queue_redraw()


func _animate_zoom(z1: float, p: Vector2) -> void:
	_stop_tween()
	var z0 := zoom
	var pan0 := pan
	z1 = clampf(z1, 1.0, MAX_ZOOM)
	_tween = create_tween().set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_tween.tween_method(func(z: float): _set_view(z, _pan_keeping(p, z0, pan0, z)), z0, z1, 0.22)


func _stop_tween() -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	_tween = null
	if not _turn_from.is_empty():
		_end_turn()


func is_animating() -> bool:
	return _tween != null and _tween.is_valid() and _tween.is_running()


# ================================================================ input

func _gui_input(event: InputEvent) -> void:
	if texture == null:
		return
	if event is InputEventScreenTouch:
		_on_touch(event)
	elif event is InputEventScreenDrag:
		_on_finger_drag(event)
	elif event is InputEventMouse and event.device == InputEvent.DEVICE_ID_EMULATION:
		pass  # a finger's copy as a mouse: the touch events handle that finger
	elif event is InputEventMouseButton:
		_on_mouse_button(event)
	elif event is InputEventMouseMotion:
		if _mouse_down:
			if event.position.distance_to(_down_at) > TAP_MOVE:
				_moved = true
			_set_view(zoom, pan + (event.position - _last_mouse))
			_last_mouse = event.position
	elif event is InputEventMagnifyGesture:
		# A trackpad pinch. (Android sends these for two fingers as well:
		# those are already handled as touches.)
		if _touches.size() < 2:
			zoom_by(event.factor, event.position)
	elif event is InputEventPanGesture:
		if _touches.is_empty():
			_set_view(zoom, pan - event.delta * 24.0)
	else:
		return
	accept_event()


func _on_touch(e: InputEventScreenTouch) -> void:
	if e.pressed:
		_stop_tween()
		_touches[e.index] = e.position
		if _touches.size() == 1:
			_press(e.position)
		else:
			_moved = true  # two fingers: a pinch, not a tap
			_start_pinch()
	else:
		_touches.erase(e.index)
		_pinch = {}
		if _touches.size() >= 2:
			_start_pinch()  # a third finger lifted: the other two go on
		if _touches.is_empty():
			_release(e.position)


func _on_finger_drag(e: InputEventScreenDrag) -> void:
	var before: Vector2 = _touches.get(e.index, e.position)
	_touches[e.index] = e.position
	if _touches.size() >= 2:
		_pinch_move()
	elif _touches.size() == 1:
		if e.position.distance_to(_down_at) > TAP_MOVE:
			_moved = true
		_set_view(zoom, pan + (e.position - before))


func _two_fingers() -> Array:
	var v := _touches.values()
	return [v[0], v[1]]


func _start_pinch() -> void:
	var f := _two_fingers()
	_pinch = {"dist": maxf((f[0] as Vector2).distance_to(f[1]), 1.0), "mid": (f[0] + f[1]) * 0.5, "zoom": zoom, "pan": pan}


## Two fingers: the picture point that was between them stays between them,
## and it grows or shrinks as they move apart or together.
func _pinch_move() -> void:
	if _pinch.is_empty():
		_start_pinch()
		return
	var f := _two_fingers()
	var mid: Vector2 = (f[0] + f[1]) * 0.5
	var z := clampf(float(_pinch.zoom) * (f[0] as Vector2).distance_to(f[1]) / float(_pinch.dist), 1.0, MAX_ZOOM)
	_set_view(z, _pan_keeping(_pinch.mid, _pinch.zoom, _pinch.pan, z) + (mid - _pinch.mid))


func _on_mouse_button(e: InputEventMouseButton) -> void:
	if e.button_index == MOUSE_BUTTON_WHEEL_UP or e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		if e.pressed:
			# (Smooth-scrolling wheels and trackpads report how far: `factor`.)
			var steps := clampf(e.factor, 0.1, 3.0) if e.factor > 0.0 else 1.0
			zoom_by(pow(WHEEL_STEP, steps if e.button_index == MOUSE_BUTTON_WHEEL_UP else -steps), e.position)
	elif e.button_index == MOUSE_BUTTON_LEFT:
		if e.pressed:
			_stop_tween()
			_mouse_down = true
			_last_mouse = e.position
			_press(e.position)
		elif _mouse_down:
			_mouse_down = false
			_release(e.position)


func _press(at: Vector2) -> void:
	_down_at = at
	_down_ms = Time.get_ticks_msec()
	_moved = false


## A quick tap twice in about the same place: zoom in there, or back out.
func _release(at: Vector2) -> void:
	var now := Time.get_ticks_msec()
	if _moved or now - _down_ms > TAP_MS or at.distance_to(_down_at) > TAP_MOVE:
		_last_tap_ms = -100000
		return
	if now - _last_tap_ms <= DOUBLE_TAP_MS and at.distance_to(_last_tap_at) <= TAP_MOVE * 3.0:
		_last_tap_ms = -100000
		_animate_zoom(1.0 if zoom > 1.01 else DOUBLE_TAP_ZOOM, at)
	else:
		_last_tap_ms = now
		_last_tap_at = at

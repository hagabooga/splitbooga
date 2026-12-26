extends TestCase
## The photo viewer's zoom and pan (ZoomView), driven like fingers and a mouse.


## A 400x800 view of a 1600x1200 picture: it fits at a quarter of its size,
## 400x300, in the middle (y 250..550).
func _view() -> ZoomView:
	var v := ZoomView.new()
	tree.root.add_child(v)
	v.position = Vector2.ZERO
	v.size = Vector2(400, 800)
	v.texture = ImageTexture.create_from_image(Image.create_empty(1600, 1200, false, Image.FORMAT_RGB8))
	return v


func _touch(v: ZoomView, index: int, at: Vector2, pressed: bool) -> void:
	var e := InputEventScreenTouch.new()
	e.index = index
	e.position = at
	e.pressed = pressed
	v._gui_input(e)


func _drag(v: ZoomView, index: int, at: Vector2) -> void:
	var e := InputEventScreenDrag.new()
	e.index = index
	e.position = at
	v._gui_input(e)


func _near(a: Vector2, b: Vector2) -> bool:
	return a.distance_to(b) < 0.01


## Which picture pixel (from the picture's middle, as stored) is at screen point `p`.
func _picture_point(v: ZoomView, p: Vector2) -> Vector2:
	return ((p - v.size * 0.5 - v.pan) / v.scale_for(v.zoom)).rotated(-v.turns * PI / 2.0)


## Where picture pixel `q` (as _picture_point gives) is on screen.
func _screen_point(v: ZoomView, q: Vector2) -> Vector2:
	return v.size * 0.5 + v.pan + (q * v.scale_for(v.zoom)).rotated(v.turns * PI / 2.0)


func test_starts_fitted_and_zooms_around_a_point() -> void:
	var v := _view()
	eq(v.scale_for(1.0), 0.25, "fits the width")
	eq(v.picture_rect(), Rect2(0, 250, 400, 300), "whole picture, in the middle")
	# The picture point under (100, 400) stays there.
	var p := Vector2(100, 400)
	var under := (p - v.picture_rect().position) / v.scale_for(v.zoom)
	v.zoom_by(2.0, p)
	eq(v.zoom, 2.0)
	check(_near(v.picture_rect().position + under * v.scale_for(v.zoom), p), "same point under the cursor: %s" % v.picture_rect())
	# It can't leave the view: wider than the view, so its edges stay outside it;
	# shorter (600 < 800), so it stays centred vertically.
	v._set_view(2.0, Vector2(1000, 1000))
	eq(v.pan, Vector2(200, 0), "pushed as far as it goes")
	eq(v.picture_rect().position.x, 0.0, "left edge at the view's edge")
	v.zoom_by(0.1)
	eq(v.zoom, 1.0, "never smaller than the fit")
	eq(v.pan, Vector2.ZERO, "and then centred")
	v.zoom_by(100.0)
	eq(v.zoom, ZoomView.MAX_ZOOM, "has a limit")
	v.size = Vector2(800, 400)  # the phone turned
	check(absf(v.pan.x) <= (v.picture_rect().size.x - 800) / 2.0 + 0.01, "still covering the view after a resize")
	v.free()


func test_fingers_pinch_and_drag() -> void:
	var v := _view()
	# Two fingers 100 px apart around (200, 400), moving to 300 px apart: 3x.
	_touch(v, 0, Vector2(150, 400), true)
	_touch(v, 1, Vector2(250, 400), true)
	_drag(v, 0, Vector2(100, 400))
	_drag(v, 1, Vector2(400, 400))
	check(absf(v.zoom - 3.0) < 0.001, "pinched to 3x: %s" % v.zoom)
	_touch(v, 1, Vector2(400, 400), false)
	# One finger left: it drags the picture. (No jump when the pinch ends.)
	var before := v.pan
	_drag(v, 0, Vector2(60, 380))
	check(_near(v.pan, v._clamped(before + Vector2(-40, -20), v.zoom)), "dragged by the finger: %s -> %s" % [before, v.pan])
	_touch(v, 0, Vector2(60, 380), false)
	# A finger's copy as a mouse doesn't move it a second time.
	var pan_now := v.pan
	var fake := InputEventMouseMotion.new()
	fake.device = InputEvent.DEVICE_ID_EMULATION
	fake.position = Vector2(0, 0)
	v._mouse_down = true
	v._gui_input(fake)
	v._mouse_down = false
	eq(v.pan, pan_now, "emulated mouse ignored")
	# Pinching in past the fit stops at the fit.
	_touch(v, 0, Vector2(100, 400), true)
	_touch(v, 1, Vector2(300, 400), true)
	_drag(v, 1, Vector2(101, 400))
	eq(v.zoom, 1.0, "not smaller than the fit")
	_touch(v, 0, Vector2(100, 400), false)
	_touch(v, 1, Vector2(101, 400), false)
	v.free()


func test_double_tap_and_mouse() -> void:
	var v := _view()
	for i in 2:
		_touch(v, 0, Vector2(300, 300), true)
		_touch(v, 0, Vector2(300, 300), false)
	check(v.is_animating(), "zooming in")
	check(await wait_until(func(): return not v.is_animating(), 2.0), "settles")
	eq(v.zoom, ZoomView.DOUBLE_TAP_ZOOM, "double-tap zooms in")
	for i in 2:
		_touch(v, 0, Vector2(300, 300), true)
		_touch(v, 0, Vector2(300, 300), false)
	check(await wait_until(func(): return not v.is_animating(), 2.0), "settles again")
	eq(v.zoom, 1.0, "and back out")
	eq(v.pan, Vector2.ZERO)
	# Two taps far apart aren't a double-tap.
	_touch(v, 0, Vector2(50, 300), true)
	_touch(v, 0, Vector2(50, 300), false)
	_touch(v, 0, Vector2(350, 700), true)
	_touch(v, 0, Vector2(350, 700), false)
	check(not v.is_animating(), "two single taps")
	# Mouse: the wheel zooms at the cursor; dragging with the button down moves it.
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_UP
	wheel.pressed = true
	wheel.position = Vector2(200, 400)
	v._gui_input(wheel)
	check(absf(v.zoom - ZoomView.WHEEL_STEP) < 0.001, "wheel zooms in")
	v.zoom_by(2.0)
	var down := InputEventMouseButton.new()
	down.button_index = MOUSE_BUTTON_LEFT
	down.pressed = true
	down.position = Vector2(200, 400)
	v._gui_input(down)
	var move := InputEventMouseMotion.new()
	move.position = Vector2(230, 400)
	var before := v.pan
	v._gui_input(move)
	eq(v.pan, before + Vector2(30, 0), "mouse drag moves it")
	v.free()


func test_turning() -> void:
	var v := _view()
	var said := []
	v.turned.connect(func(t: int): said.append(t))
	# A quarter turn: 1200 wide and 1600 tall now, so it fits the width at 1/3.
	v.turn_by(1)
	eq(v.turns, 1)
	eq(said, [1], "says so")
	check(absf(v.scale_for(1.0) - 1.0 / 3.0) < 0.0001, "fitted again: %s" % v.scale_for(1.0))
	var r := v.picture_rect()
	check(_near(r.size, Vector2(400, 1600.0 / 3.0)) and _near(r.position, Vector2(0, 400 - 800.0 / 3.0)), "whole and upright: %s" % r)
	v._set_view(1.0, Vector2(500, 500))
	eq(v.pan, Vector2.ZERO, "fitted, it can't be dragged off")
	# Setting the turns shows the whole picture that way up.
	v._set_view(3.0, Vector2(50, 0))
	v.turns = 0
	eq(v.zoom, 1.0)
	eq(v.pan, Vector2.ZERO)
	# Zoomed in and moved, a turn keeps the zoom and what's in the middle.
	v._set_view(4.0, Vector2(100, 50))  # 1600x1200 on screen
	var mid := v.size * 0.5
	var spot := _picture_point(v, mid)
	v.turn_by(1)
	eq(v.zoom, 4.0, "same zoom")
	check(_near(_screen_point(v, spot), mid), "same spot in the middle: %s" % _screen_point(v, spot))
	v.turn_by(-1)
	eq(v.turns, 0, "and back the other way")
	check(_near(_screen_point(v, spot), mid), "still in the middle")
	check(_near(v.pan, Vector2(100, 50)), "exactly where it was: %s" % v.pan)
	for i in 4:
		v.turn_by(1)
	eq(v.turns, 0, "four quarter turns: once round")

	# Animated: what's drawn swings round from where it was to the new view.
	v.reset()
	v.turn_by(1, true)
	check(v.is_animating(), "turning")
	check(absf(v._shown_angle()) < 0.001, "starts from where it was")
	eq(v.turns, 1, "the view itself is already turned")
	check(await wait_until(func(): return not v.is_animating(), 2.0), "settles")
	check(absf(v._shown_angle() - PI / 2.0) < 0.001, "a quarter turn round: %s" % v._shown_angle())
	eq(v._shown_scale(), v.scale_for(v.zoom), "drawn at the view's size")
	# Pressed again mid-turn: it goes on round from there, not back.
	v.turn_by(1, true)
	await frames(3)
	var midway := v._shown_angle()
	v.turn_by(1, true)
	check(v._turn_from.angle == midway and v._angle - midway > 0.0 and v._angle - midway < PI, "on round: %s -> %s" % [midway, v._angle])
	check(await wait_until(func(): return not v.is_animating(), 2.0), "settles again")
	eq(v.turns, 3)
	check(absf(fposmod(v._shown_angle(), TAU) - 1.5 * PI) < 0.001, "three quarters round")
	# A finger stops a turn at once, at the view.
	v.turn_by(1, true)
	_touch(v, 0, Vector2(200, 400), true)
	check(not v.is_animating() and v._turn_from.is_empty(), "stopped")
	eq(v._shown_pan(), v.pan)
	_touch(v, 0, Vector2(200, 400), false)
	v.free()

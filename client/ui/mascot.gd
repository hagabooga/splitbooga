class_name Mascot
extends Control
## The app's mascot: a little 3D girl standing on the screen.
##   - Tap her: she strikes a cute pose (wave, peace sign, hands on cheeks, ...).
##     Hold your finger on her: she enjoys the head pat.
##   - Drag her: she's picked up (legs kicking) and stays where you put her
##     (dropped: the shell remembers the spot; drag_area limits it).
##   - Press any button: she points at it, then bobs, nods or tilts her head (notice()).
##   - Pinch her with two fingers (or the mouse wheel over her): she grows or
##     shrinks (scaled: the shell remembers it).
##   - The app tells her what happened: play("cheer") for a new expense, ...
##   - Toasts: she says them (say(): her mouth moves).
##   - Her head follows your finger (or the mouse).
##   - Nobody around for a while: she dozes off until the screen is touched.
## She only renders while something moves; standing still costs nothing.
##
## The model is a humanoid avatar slimmed by tools/slim_avatar.js and loaded
## at runtime (its .import is "keep"), so another avatar can be dropped in;
## MascotRig poses it.

const MODEL := "res://client/mascot/mascot.glb"
## Credit for the model (shown under Account > Appearance; keep it in step
## with the model: tests check it names the author in the model's metadata).
const CREDIT := "\"Chibi catgirl\" by DarienToad, CC BY 4.0 (made smaller, rig simplified)"
const CREDIT_URL := "https://sketchfab.com/3d-models/chibi-catgirl-539a6c09c45048949ec5b70e51198c00"
const SIZE := Vector2(100, 150)     # UI pixels
const RETURN_TIME := 0.45            # from the end of a pose back to standing (s)
const DOZE_AFTER_MS := 90_000        # no input for this long: she naps

## Poses are angles in degrees per humanoid bone, (x, y, z) in the avatar's
## own frame, on top of its rest T-pose. The avatar faces -Z with her left
## at -X, so: x+ tips a bone back (the head looks up), y+ turns it to her
## left, z+ rolls it toward her left. Arms: leftUpperArm z+ / rightUpperArm
## z- lower them, then x+ swings them forward (a level arm swings forward with
## y: rightUpperArm y+, leftUpperArm y-); elbows bend forward with
## leftLowerArm y- / rightLowerArm y+. Legs: upper leg x+ lifts the knee
## forward, lower leg x- bends the knee.
## Other channels: "face:<expression>" 0..1 (joy, fun, sorrow, angry, a, i, u,
## e, o, blink, wink), "lift" (hips up, as a share of her height), "spin"
## (degrees around her vertical axis).
const IDLE := {
	"leftUpperArm": Vector3(6, 0, 70), "rightUpperArm": Vector3(6, 0, -70),
	"leftLowerArm": Vector3(0, -14, 0), "rightLowerArm": Vector3(0, 14, 0),
	"head": Vector3(0, 0, 3),
}

## Poses tapping her cycles through (in a shuffled order).
const TAP_POSES := ["wave", "peace", "cheeks", "twirl", "cheer", "dance", "nyan", "salute", "kiss",
	"shy", "clap", "flex", "kawaii", "heart", "wiggle", "bounce"]
## Little reactions to a button press.
const SMALL := ["nod", "hop", "tilt"]
## Now and then, while someone is using the app and she has nothing to do.
const FIDGETS := ["hum", "peek", "think", "tilt", "nyan"]
## What the app tells her (react()) -> one of these poses, for some variety.
const MOODS := {
	"cheer": ["cheer", "clap", "bounce", "wiggle"],    # something added
	"cheeks": ["cheeks", "heart", "nyan", "clap"],     # paid back
	"wave": ["wave", "salute", "kiss", "flex"],         # hello, a reminder sent
}

## She was dragged and put down: her new position (in the parent).
signal dropped(at: Vector2)
## She was resized (pinched or wheeled): her new zoom.
signal scaled(zoom: float)

const MIN_ZOOM := 0.6
const MAX_ZOOM := 2.5

## The avatar file (set before adding her to the tree to show another one).
var model := MODEL
## Where her top-left corner may be dragged (parent coordinates; empty: anywhere).
var drag_area := Rect2()
## Her size, as a multiple of SIZE (set_zoom()).
var zoom := 1.0
var _clips := {}
var _vp: SubViewport
var _view: TextureRect
var _cam: Camera3D
var _rig: MascotRig
var _height := 1.0
var _head_ui := Vector2(0.5, 0.3)  # where her head is, as a share of SIZE

# --- what she's doing
var _cur := {}         # channel -> value now (missing = standing)
var _start := {}       # _cur when the clip started
var _clip: Array = []  # [[time, {channel: value}], ...]
var _clip_name := ""
var _clip_t := 0.0
var _priority := 0
var _lively := 0.0     # seconds of breathing left after moving
var _look := Vector2.ZERO        # (yaw, pitch) degrees, now
var _pointer := Vector2.ZERO     # (yaw, pitch) toward the finger/mouse
var _pointer_ms := -100000
var _pointer_down := false
var _glance := Vector2.ZERO
var _glance_until_ms := 0
var _blink := 0.0      # > 0 while blinking (seconds into it)
var _blink_in := 2.0
var _talk := 0.0       # seconds of talking left
var _pet := 0.0        # head-pat smile, 0..1
var _bob := 0.0        # a keystroke's little hop: 1 just typed .. 0 done
var _bob_side := 1.0   # her head bobs to alternate sides
var _bob_shake := false  # a deleted character: a head shake, not a hop
var _dozing := false
var _last_input_ms := 0
var _tap_bag: Array = []
var _taps: Array = []    # times of the last taps (many quick ones: dizzy)
var _fidget_at := 0      # when she may fidget next
var _duck := 1.0       # 0 = standing in view, 1 = hidden below the edge
var _duck_goal := 0.0
var _grab := false
var _grab_pos := Vector2.ZERO
var _grab_ms := 0
var _grab_offset := Vector2.ZERO  # finger - her corner
var _dragging := false
var _touches := {}       # touch index -> position (for pinching)
var _pinching := false
var _pinch_from := 0.0   # finger distance when the pinch began
var _pinch_zoom := 1.0
var _swing := 0.0      # degrees she swings while carried
var _last_x := 0.0
var _img: Image        # last rendered frame, for tapping exactly on her
var _idle_frames := 0
var _touch := false


func _ready() -> void:
	mouse_filter = MOUSE_FILTER_IGNORE
	clip_contents = true
	if size == Vector2.ZERO:
		size = SIZE * zoom
	_touch = DisplayServer.is_touchscreen_available()
	_clips = _make_clips()
	_last_input_ms = Time.get_ticks_msec()

	_vp = SubViewport.new()
	_vp.own_world_3d = true
	_vp.transparent_bg = true
	_vp.msaa_3d = Viewport.MSAA_4X
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_vp)
	_view = TextureRect.new()
	_view.texture = _vp.get_texture()
	_view.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_view.stretch_mode = TextureRect.STRETCH_SCALE
	_view.mouse_filter = MOUSE_FILTER_IGNORE
	var premult := CanvasItemMaterial.new()
	premult.blend_mode = CanvasItemMaterial.BLEND_MODE_PREMULT_ALPHA
	_view.material = premult
	_view.visible = false
	add_child(_view)
	resized.connect(_fit)
	# After the first screen is up: loading the model takes a moment.
	get_tree().create_timer(0.3).timeout.connect(_load)


func _load() -> void:
	_rig = MascotRig.open(model)
	if _rig == null:
		hide()
		return
	_rig.smooth_textures()
	_vp.add_child(_rig.root)
	_rig.build_eyelids()  # over the next frames
	# Light, for avatars whose materials aren't unlit.
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color.WHITE
	env.environment.ambient_light_energy = 0.7
	_vp.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-35, 25, 0)
	sun.light_energy = 0.6
	_vp.add_child(sun)

	_height = _rig.height
	var top := _rig.bottom + _height * 1.16   # room for arms up and jumps
	var bottom := _rig.bottom - _height * 0.04
	_cam = Camera3D.new()
	_cam.fov = 24.0
	var half := (top - bottom) / 2.0
	_cam.position = Vector3(0, bottom + half, half / tan(deg_to_rad(_cam.fov / 2.0)))
	_vp.add_child(_cam)
	_fit()
	_head_ui = _cam.unproject_position(_rig.head_position() + Vector3(0, _height * 0.06, 0)) / Vector2(_vp.size)

	_apply()
	_render()
	_view.visible = true
	_duck = 1.0
	_duck_goal = 0.0
	play("wave")


## Renders at the screen's real pixel size (the UI is scaled up on phones).
func _fit() -> void:
	if _view == null:
		return
	_view.size = size
	var scale := get_viewport().get_final_transform().get_scale()
	var s := clampf(maxf(scale.x, scale.y), 1.0, 3.0)
	_vp.size = Vector2i((size * s).round()).max(Vector2i(16, 16))
	if _rig:
		_render()


# ================================================================ what the app calls

## A pose: "wave", "cheer", "sad", ... A pose doesn't interrupt a more
## important one (priority: 1 small reaction, 2 pose, 3 waking/dozing).
func play(clip: String, priority: int = 2) -> void:
	if _clips.has(clip):
		_start_clip(_clips[clip], clip, priority)


func _start_clip(frames: Array, clip: String, priority: int) -> void:
	if _rig == null:
		return
	if not _clip.is_empty() and priority < _priority:
		return
	if _dozing and clip != "doze":
		_dozing = false
	_start = _cur.duplicate()
	_clip = frames
	_clip_name = clip
	_clip_t = 0.0
	_priority = priority
	_fidget_at = Time.get_ticks_msec() + randi_range(20000, 40000)


## Something happened: a mood from MOODS (one of its poses, at random) or a pose.
func react(mood: String) -> void:
	var options: Array = MOODS.get(mood, [mood])
	play(options.pick_random())


## A button was pressed at `point` (UI coordinates): she looks and points at
## it with the arm on that side, bobs with a wink, then nods, hops or tilts.
func notice(point: Vector2) -> void:
	if _rig == null or _duck_goal > 0.0 or _dragging or _pinching:
		return
	glance_at(point, 1700)
	_start_clip(_point_clip(point), "point", 1)


## A character was typed (or deleted, `removed`): a little hop with her head
## bobbing to one side, then the other (or a tiny head shake). Typing fast
## keeps her bouncing along.
func bobble(removed: bool = false) -> void:
	if _rig == null or _dragging or _pinching:
		return
	_bob = 1.0
	_bob_side = -_bob_side
	_bob_shake = removed
	_last_input_ms = Time.get_ticks_msec()


## Looks at `point` (UI coordinates) for a while.
func glance_at(point: Vector2, ms: int = 1200) -> void:
	if _rig == null:
		return
	_glance = _angles_to(point)
	_glance_until_ms = Time.get_ticks_msec() + ms


## Pointing at `point`: the arm aims from her shoulder to it (a little toward
## you, as the screen is in front of her), her body turns a bit that way.
func _point_clip(point: Vector2) -> Array:
	var side := "left" if point.x > global_position.x + size.x * 0.5 else "right"
	var d := point - _screen_pos(side + "UpperArm")
	# Screen right is her left (-X in the pose frame), screen up is +Y, toward
	# you is -Z (she faces -Z there).
	var dir := Vector3(-d.x, -d.y, -maxf(80.0, d.length() * 0.35)).normalized()
	var rest_dir := Vector3.LEFT if side == "left" else Vector3.RIGHT
	var arm := Quaternion(rest_dir, dir).get_euler() * (180.0 / PI)
	var aim := {side + "UpperArm": arm, side + "LowerArm": Vector3.ZERO,
		"spine": Vector3(0, clampf(d.x / 18.0, -12.0, 12.0), 0), "face:fun": 0.7}
	var bob := aim.duplicate()
	bob["lift"] = 0.02
	bob["face:wink"] = 1.0
	var frames := [[0.16, aim], [0.3, bob], [0.44, aim], [0.95, aim]]
	for f in _clips[SMALL.pick_random()]:
		frames.append([0.95 + f[0], f[1]])
	return frames


## Where a humanoid bone of hers is on screen (UI coordinates).
func _screen_pos(bone: String) -> Vector2:
	if _cam == null or not _rig.bones.has(bone):
		return global_position + size * Vector2(0.5, 0.4)
	var p := _cam.unproject_position(_rig.bone_position(bone))
	return global_position + p / Vector2(_vp.size) * size


## Her size as a multiple of SIZE; she grows and shrinks around her feet.
func set_zoom(z: float) -> void:
	z = clampf(z, MIN_ZOOM, MAX_ZOOM)
	var feet := position + Vector2(size.x * 0.5, size.y)
	zoom = z
	size = SIZE * z
	position = feet - Vector2(size.x * 0.5, size.y)


## She says a toast: her mouth moves for a bit; `mood` is an optional pose.
func say(text: String, mood: String = "") -> void:
	if _rig == null:
		return
	_talk = clampf(text.length() * 0.045, 0.8, 2.4)
	if mood != "":
		react(mood)


## Out of the way (a keyboard is up) or back.
func set_ducked(on: bool) -> void:
	_duck_goal = 1.0 if on else 0.0


func is_ducked() -> bool:
	return _duck_goal > 0.0


## Shows `clip` at `t` seconds, for screenshots and checks.
func preview(clip: String, t: float, look := Vector2.ZERO) -> void:
	_cur = {}
	_start = {}
	_clip = _clips.get(clip, [])
	_clip_t = t
	_look = look
	_blink = 0.0
	_talk = 0.0
	_duck = 0.0
	_duck_goal = 0.0
	_dragging = false
	_pinching = false
	_swing = 0.0
	_view.position.y = 0.0
	if not _clip.is_empty():
		_eval_clip()
	_apply()
	_render()
	queue_redraw()


func is_loaded() -> bool:
	return _rig != null


# ================================================================ input

func _input(event: InputEvent) -> void:
	if _rig == null or not is_visible_in_tree():
		return
	if _resize_input(event):
		get_viewport().set_input_as_handled()
		return
	var now := Time.get_ticks_msec()
	if event is InputEventMouse or event is InputEventScreenTouch or event is InputEventScreenDrag:
		_last_input_ms = now
		if _dozing:
			_dozing = false
			play("wake", 3)
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_pointer_down = event.pressed
		if event.pressed:
			if _hit(event.position):
				_grab = true
				_grab_pos = event.position
				_grab_ms = now
				_grab_offset = event.position - global_position
				get_viewport().set_input_as_handled()
		elif _grab:
			_grab = false
			get_viewport().set_input_as_handled()
			if _dragging:
				_put_down()
			elif event.position.distance_to(_grab_pos) < 16 and now - _grab_ms < 600:
				_tapped()
		_point(event.position)
	elif event is InputEventMouseMotion:
		if _grab:
			if not _dragging and event.position.distance_to(_grab_pos) >= 12:
				_pick_up()
			if _dragging:
				_carry(event.position)
			get_viewport().set_input_as_handled()
		elif _pointer_down or not _touch:
			_point(event.position)
	elif event is InputEventScreenTouch:
		if _grab or (event.pressed and _hit(event.position)):
			get_viewport().set_input_as_handled()
	elif event is InputEventScreenDrag and _grab:
		get_viewport().set_input_as_handled()


## Pinching her (two fingers), the mouse wheel or a trackpad pinch over her:
## she grows or shrinks. True if the event was hers.
func _resize_input(event: InputEvent) -> bool:
	if event is InputEventScreenTouch:
		if event.pressed:
			_touches[event.index] = event.position
		else:
			_touches.erase(event.index)
		if event.pressed and _touches.size() == 2 and not _pinching and (_grab or _hit(_touches.values()[0]) or _hit(_touches.values()[1])):
			_pinching = true
			_grab = false
			_dragging = false
			var pts: Array = _touches.values()
			_pinch_from = maxf((pts[0] as Vector2).distance_to(pts[1]), 1.0)
			_pinch_zoom = zoom
			play("surprised", 3)
			return true
		if not event.pressed and _pinching and _touches.size() < 2:
			_pinching = false
			scaled.emit(zoom)
			dropped.emit(position)
			play("hop", 3)
			return true
		return _pinching
	if event is InputEventScreenDrag:
		_touches[event.index] = event.position
		if _pinching and _touches.size() >= 2:
			var pts: Array = _touches.values()
			set_zoom(_pinch_zoom * (pts[0] as Vector2).distance_to(pts[1]) / _pinch_from)
			return true
		return _pinching
	if _pinching and event is InputEventMouse:
		return true  # the first finger's copy as a mouse: not a drag
	if event is InputEventMouseButton and event.pressed and _hit(event.position) 			and (event.button_index == MOUSE_BUTTON_WHEEL_UP or event.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		_zoom_by(1.1 if event.button_index == MOUSE_BUTTON_WHEEL_UP else 1.0 / 1.1)
		return true
	if event is InputEventMagnifyGesture and _hit(event.position):
		_zoom_by(event.factor)
		return true
	return false


func _zoom_by(factor: float) -> void:
	set_zoom(zoom * factor)
	scaled.emit(zoom)
	dropped.emit(position)


func _point(p: Vector2) -> void:
	_pointer = _angles_to(p)
	_pointer_ms = Time.get_ticks_msec()


## (yaw, pitch) for her head to face a point on screen.
func _angles_to(p: Vector2) -> Vector2:
	var d := p - (global_position + _head_ui * size)
	return Vector2(clampf(rad_to_deg(atan2(d.x, 170.0)), -50.0, 50.0),
		clampf(rad_to_deg(atan2(-d.y, 240.0)), -22.0, 32.0))


## Exactly on her (not the empty corners of her box)?
func _hit(p: Vector2) -> bool:
	if _duck > 0.01 or not get_global_rect().has_point(p):
		return false
	if _img == null:
		_img = _vp.get_texture().get_image()
	if _img == null or _img.is_empty():
		return false
	var at := (p - global_position) / size * Vector2(_img.get_size())
	for dy in [-8, 0, 8]:
		for dx in [-8, 0, 8]:
			var x := clampi(int(at.x) + dx, 0, _img.get_width() - 1)
			var y := clampi(int(at.y) + dy, 0, _img.get_height() - 1)
			if _img.get_pixel(x, y).a > 0.3:
				return true
	return false


func _pick_up() -> void:
	_dragging = true
	_pet = 0.0
	_last_x = position.x
	play("held", 3)


## Follows the finger, inside drag_area.
func _carry(p: Vector2) -> void:
	var origin := Vector2.ZERO
	var parent := get_parent() as CanvasItem
	if parent:
		origin = parent.get_global_transform().origin
	var to := p - _grab_offset - origin
	if drag_area.has_area():
		to = to.clamp(drag_area.position, drag_area.end)
	position = to


func _put_down() -> void:
	_dragging = false
	play("land", 3)
	dropped.emit(position)


func _tapped() -> void:
	var now := Time.get_ticks_msec()
	_taps = _taps.filter(func(t: int): return now - t < 3000)
	_taps.append(now)
	if _taps.size() >= 5:  # tapped and tapped and tapped...
		_taps.clear()
		play("dizzy")
		return
	if _tap_bag.is_empty():
		_tap_bag = TAP_POSES.duplicate()
		_tap_bag.shuffle()
	play(_tap_bag.pop_back())


# ================================================================ animation

func _process(delta: float) -> void:
	if _rig == null:
		return
	var now := Time.get_ticks_msec()
	if not is_equal_approx(_duck, _duck_goal):
		_duck = move_toward(_duck, _duck_goal, delta * 5.0)
		_view.position.y = ease(_duck, 2.0) * size.y
		_view.visible = _duck < 1.0
		queue_redraw()
	if _duck >= 1.0:
		return  # hidden: nothing to draw
	var moving := false
	if not _clip.is_empty():
		_clip_t += delta
		_eval_clip()
		moving = true
	elif _lively > 0.0:
		_lively -= delta
		moving = true

	if _grab and not _dragging and now - _grab_ms > 600:
		_pet = 1.0  # held still on her: a head pat
	# Carried: she swings with the movement (and settles after).
	if _dragging or _swing != 0.0:
		var vel := (position.x - _last_x) / maxf(delta, 0.001)
		_last_x = position.x
		var want := clampf(vel * 0.03, -28.0, 28.0) if _dragging else 0.0
		_swing = lerpf(_swing, want, 1.0 - exp(-8.0 * delta))
		if not _dragging and absf(_swing) < 0.1:
			_swing = 0.0
		moving = true

	var goal := Vector2.ZERO
	if _dragging:
		goal = Vector2(0, 6)  # looks at you, "whee"
	elif now < _glance_until_ms:
		goal = _glance
	elif _pointer_down or now - _pointer_ms < (900 if _touch else 2500):
		goal = _pointer
	if _dozing:
		goal = Vector2.ZERO
	_look = _look.lerp(goal, 1.0 - exp(-9.0 * delta))
	if _look.distance_to(goal) > 0.2:
		moving = true
		_lively = maxf(_lively, 1.5)
	elif _look != goal:
		_look = goal
		moving = true

	if not _dozing:
		_blink_in -= delta
		if _blink_in <= 0.0:
			_blink_in = randf_range(2.0, 5.5)
			_blink = 0.0001
	if _blink > 0.0:
		_blink += delta
		if _blink > 0.18:
			_blink = 0.0
		moving = true
	if _talk > 0.0:
		_talk = maxf(_talk - delta, 0.0)
		moving = true
	if _pet > 0.0:
		_pet = maxf(_pet - delta * (0.0 if _grab else 1.5), 0.0)
		moving = true
	if _bob > 0.0:
		_bob = maxf(_bob - delta * 4.5, 0.0)  # about 0.22 s per hop
		_lively = maxf(_lively, 1.0)
		moving = true

	if _fidget_at == 0:
		_fidget_at = now + randi_range(20000, 40000)
	if _clip.is_empty() and not _dozing and not _grab and now > _fidget_at and now - _last_input_ms < 60000:
		play(FIDGETS.pick_random(), 1)

	if not _dozing and _clip.is_empty() and now - _last_input_ms > DOZE_AFTER_MS:
		_dozing = true
		play("doze", 3)

	if moving:
		_apply()
		_render()
	elif _vp.render_target_update_mode != SubViewport.UPDATE_DISABLED:
		_idle_frames += 1
		if _idle_frames > 2:  # the last pose is drawn: stop rendering
			_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED


func _render() -> void:
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_idle_frames = 0
	_img = null
	_view.queue_redraw()
	queue_redraw()


func _eval_clip() -> void:
	var prev_t := 0.0
	var prev: Dictionary = _start
	for f in _clip:
		var ft: float = f[0]
		if _clip_t <= ft:
			_blend(prev, f[1], smoothstep(prev_t, ft, _clip_t) if ft > prev_t else 1.0)
			return
		prev_t = ft
		prev = f[1]
	if prev.get("hold", false):
		_blend(prev, prev, 1.0)
		_clip = []
		_clip_name = ""
		return
	var end_t := prev_t + RETURN_TIME
	if _clip_t < end_t:
		_blend(prev, {"spin": snappedf(float(prev.get("spin", 0.0)), 360.0)}, smoothstep(prev_t, end_t, _clip_t))
		return
	_cur = {}
	_clip = []
	_clip_name = ""
	_priority = 0
	_lively = 2.5


func _blend(a: Dictionary, b: Dictionary, s: float) -> void:
	var out := {}
	for k in _channels(a, b):
		out[k] = lerp(_value(a, k), _value(b, k), s)
	_cur = out


func _channels(a: Dictionary, b: Dictionary) -> Array:
	var keys := {}
	for d in [a, b, IDLE]:
		for k in d:
			if k != "hold":
				keys[k] = true
	return keys.keys()


static func _value(d: Dictionary, k: String) -> Variant:
	if d.has(k):
		return d[k]
	if IDLE.has(k):
		return IDLE[k]
	if k.begins_with("face:") or k == "lift" or k == "spin":
		return 0.0
	return Vector3.ZERO


## Writes the current pose, look, breathing and face onto the avatar.
func _apply() -> void:
	var t := Time.get_ticks_msec() / 1000.0
	var breath := sin(t * 2.4) * 1.4 * clampf(_lively / 0.8, 0.0, 1.0) if _clip.is_empty() else 0.0
	var hop := sin(PI * (1.0 - _bob)) if _bob > 0.0 else 0.0  # 0 -> 1 -> 0 over a keystroke
	var angles := {}
	for b in _rig.bones:
		var e: Vector3 = _value(_cur, b)
		match b:
			"head":
				e += Vector3(_look.y * 0.55, _look.x * 0.5, 0)
				if _bob_shake:
					e += Vector3(0, sin(TAU * (1.0 - _bob)) * 10.0 * _bob, 0)
				else:
					e += Vector3(-hop * 3.0, 0, _bob_side * hop * 9.0)
				if _talk > 0.0 and not _rig.can_talk():  # no mouth shapes: she nods along
					e += Vector3(sin(t * 14.0) * 2.5, 0, sin(t * 7.0) * 2.0)
			"neck":
				e += Vector3(_look.y * 0.35, _look.x * 0.35, 0)
			"chest":
				e += Vector3(breath, _look.x * 0.1, 0)
			"hips":
				e += Vector3(0, float(_value(_cur, "spin")), _swing)
		if _dragging and b.ends_with("Leg"):  # legs kicking in the air
			var k := sin(t * 10.0) * 16.0 * (1.0 if b.begins_with("left") else -1.0)
			e += Vector3(12.0 + k, 0, 0) if b.ends_with("UpperLeg") else Vector3(-22.0 - absf(k), 0, 0)
		angles[b] = e
	_rig.pose(angles, float(_value(_cur, "lift")) + (0.0 if _bob_shake else hop * 0.022))

	var w := {}
	for k in _cur:
		if k.begins_with("face:"):
			_add_face(w, k.substr(5), float(_cur[k]))
	if _blink > 0.0:
		_add_face(w, "blink", sin(PI * clampf(_blink / 0.18, 0.0, 1.0)))
	if _talk > 0.0:
		var mouths := ["a", "o", "i", "u", "e"]
		var k := int(t * 9.0)
		_add_face(w, mouths[(k * 7 + 3) % mouths.size()], 0.45 + 0.35 * absf(sin(t * 18.0)))
	if _pet > 0.0:
		_add_face(w, "joy", _pet)
	if _bob > 0.0 and not _bob_shake:
		_add_face(w, "fun", 0.6)
	_rig.set_face(w)


static func _add_face(w: Dictionary, expr: String, v: float) -> void:
	w[expr] = maxf(float(w.get(expr, 0.0)), v)


func _draw() -> void:
	if _rig == null or _duck >= 1.0:
		return
	# A soft shadow at her feet (smaller while she's in the air).
	var lift := maxf(float(_value(_cur, "lift")), 0.0)
	var r := size.x * 0.24 * (1.0 - clampf(lift * 4.0, 0.0, 0.5))
	draw_set_transform(Vector2(size.x * 0.5, size.y * (1.0 - 0.035) + ease(_duck, 2.0) * size.y), 0.0, Vector2(1.0, 0.22))
	draw_circle(Vector2.ZERO, r, Color(0, 0, 0, 0.16 * (1.0 - _duck)))
	draw_set_transform(Vector2.ZERO)


# ================================================================ the poses

static func _make_clips() -> Dictionary:
	var c := {}
	var joy := {"face:joy": 1.0}

	# Wave with the right hand, head tilted toward it.
	var wave := []
	var up := {"rightUpperArm": Vector3(10, 0, 28), "head": Vector3(0, 0, -8), "spine": Vector3(0, 0, -3)}
	for i in 5:
		var k := up.duplicate()
		k.merge(joy)
		k["rightLowerArm"] = Vector3(0, 25, 30 if i % 2 == 0 else 72)
		wave.append([0.25 + i * 0.2, k])
	c["wave"] = wave + [[1.3, wave[-1][1]]]

	# Two happy jumps, arms up.
	var arms_up := {"leftUpperArm": Vector3(0, 0, -30), "rightUpperArm": Vector3(0, 0, 30),
		"leftLowerArm": Vector3(0, 0, -15), "rightLowerArm": Vector3(0, 0, 15), "face:fun": 1.0}
	var crouch := {"leftUpperLeg": Vector3(25, 0, 0), "rightUpperLeg": Vector3(25, 0, 0),
		"leftLowerLeg": Vector3(-45, 0, 0), "rightLowerLeg": Vector3(-45, 0, 0),
		"leftFoot": Vector3(20, 0, 0), "rightFoot": Vector3(20, 0, 0), "lift": -0.05}
	var c1 := arms_up.duplicate()
	c1.merge(crouch)
	var j1 := arms_up.duplicate()
	j1["lift"] = 0.09
	var j2 := arms_up.duplicate()
	j2["lift"] = 0.06
	c["cheer"] = [[0.15, c1], [0.33, j1], [0.5, c1], [0.66, j2], [0.82, c1], [1.0, arms_up], [1.25, arms_up]]

	# Hands on cheeks, swaying.
	var cheeks := {"leftUpperArm": Vector3(40, 0, 62), "rightUpperArm": Vector3(40, 0, -62),
		"leftLowerArm": Vector3(0, -130, 0), "rightLowerArm": Vector3(0, 130, 0), "face:joy": 1.0}
	var sway := []
	for i in 4:
		var k := cheeks.duplicate()
		k["head"] = Vector3(0, 0, 12 if i % 2 == 0 else -12)
		k["spine"] = Vector3(0, 0, 4 if i % 2 == 0 else -4)
		sway.append([0.3 + i * 0.4, k])
	c["cheeks"] = sway + [[1.75, sway[-1][1]]]

	# Peace sign by her face, with a wink.
	var peace := {"rightUpperArm": Vector3(15, 0, -25), "rightLowerArm": Vector3(0, 35, 115),
		"rightHand": Vector3(0, 0, 0), "head": Vector3(0, 0, -10), "spine": Vector3(0, 0, -3),
		"face:fun": 0.8, "face:wink": 1.0}
	var peace_up := peace.duplicate()
	peace_up["lift"] = 0.02
	c["peace"] = [[0.3, peace], [0.45, peace_up], [0.6, peace], [1.5, peace]]

	# A twirl.
	var arms_out := {"leftUpperArm": Vector3(0, 0, 40), "rightUpperArm": Vector3(0, 0, -40), "face:joy": 1.0}
	var spun := arms_out.duplicate()
	spun["spin"] = 360.0
	var spun_up := spun.duplicate()
	spun_up["lift"] = 0.02
	c["twirl"] = [[0.12, arms_out], [0.75, spun_up], [0.95, spun]]

	# A little dance: one arm up, then the other, bouncing.
	var dance := []
	for i in 4:
		var left := i % 2 == 0
		dance.append([0.22 + i * 0.3, {
			"leftUpperArm": Vector3(0, 0, -30) if left else IDLE.leftUpperArm,
			"rightUpperArm": Vector3(0, 0, 30) if not left else IDLE.rightUpperArm,
			"leftLowerArm": Vector3(0, 0, -15) if left else IDLE.leftLowerArm,
			"rightLowerArm": Vector3(0, 0, 15) if not left else IDLE.rightLowerArm,
			"head": Vector3(0, 0, -10 if left else 10), "spine": Vector3(0, 0, -5 if left else 5),
			"hips": Vector3(0, 0, 4 if left else -4), "lift": 0.025, "face:fun": 1.0}])
	c["dance"] = dance + [[1.35, {"face:joy": 1.0}]]

	# Thank-you bow.
	var bow := {"spine": Vector3(-22, 0, 0), "chest": Vector3(-10, 0, 0), "head": Vector3(-12, 0, 0),
		"leftUpperArm": Vector3(25, 0, 72), "rightUpperArm": Vector3(25, 0, -72), "face:joy": 1.0}
	c["bow"] = [[0.35, bow], [0.8, bow]]

	# Sad: head down.
	var sad := {"head": Vector3(-18, 0, 8), "neck": Vector3(-6, 0, 0), "spine": Vector3(-6, 0, 0),
		"leftUpperArm": Vector3(10, 0, 80), "rightUpperArm": Vector3(10, 0, -80), "face:sorrow": 1.0}
	c["sad"] = [[0.45, sad], [1.7, sad]]

	# Pout: hands on hips, looking away.
	var pout := {"leftUpperArm": Vector3(-15, 0, 55), "rightUpperArm": Vector3(-15, 0, -55),
		"leftLowerArm": Vector3(0, 0, 70), "rightLowerArm": Vector3(0, 0, -70),
		"head": Vector3(4, 22, -6), "face:angry": 1.0}
	c["pout"] = [[0.3, pout], [1.5, pout]]

	# Surprised: a little jump, mouth open.
	var wow := {"leftUpperArm": Vector3(20, 0, 35), "rightUpperArm": Vector3(20, 0, -35),
		"leftLowerArm": Vector3(0, -60, 0), "rightLowerArm": Vector3(0, 60, 0),
		"head": Vector3(8, 0, 0), "face:o": 1.0}
	var wow_up := wow.duplicate()
	wow_up["lift"] = 0.04
	c["surprised"] = [[0.12, wow_up], [0.3, wow], [1.1, wow]]

	# Small reactions to a button press.
	c["nod"] = [[0.15, {"head": Vector3(-12, 0, 3), "face:joy": 0.6}], [0.32, {"head": Vector3(2, 0, 3), "face:joy": 0.6}],
		[0.48, {"head": Vector3(-8, 0, 3), "face:joy": 0.6}]]
	var hop_down := crouch.duplicate()
	hop_down["lift"] = -0.02
	c["hop"] = [[0.1, hop_down], [0.25, {"lift": 0.04, "face:joy": 1.0}], [0.4, {"face:joy": 1.0}]]
	# Picked up (held while carried), then put down.
	c["held"] = [[0.18, {"leftUpperArm": Vector3(0, 0, -45), "rightUpperArm": Vector3(0, 0, 45),
		"leftLowerArm": Vector3(0, 0, -10), "rightLowerArm": Vector3(0, 0, 10),
		"head": Vector3(6, 0, 0), "face:o": 1.0, "lift": 0.03, "hold": true}]]
	c["land"] = [[0.08, hop_down], [0.24, {"lift": 0.03, "face:joy": 1.0}], [0.42, {"face:joy": 1.0}]]
	c["tilt"] = [[0.25, {"head": Vector3(0, 0, 14), "spine": Vector3(0, 0, 3), "face:joy": 0.8}],
		[0.7, {"head": Vector3(0, 0, 14), "spine": Vector3(0, 0, 3), "face:joy": 0.8}]]

	# Napping, and waking up with a stretch.
	c["doze"] = [[1.2, {"head": Vector3(-16, 0, 14), "neck": Vector3(-6, 0, 0), "spine": Vector3(-4, 0, 0),
		"face:blink": 1.0, "hold": true}]]
	var stretch := {"leftUpperArm": Vector3(0, 0, -35), "rightUpperArm": Vector3(0, 0, 35),
		"leftLowerArm": Vector3(0, 0, -20), "rightLowerArm": Vector3(0, 0, 20),
		"head": Vector3(10, 0, 0), "face:blink": 0.7, "face:o": 0.7, "lift": 0.01}
	c["wake"] = [[0.45, stretch], [0.9, stretch]]

	# Cat paws by her cheeks, "nya~", swaying from side to side.
	var nyan := []
	for i in 4:
		var l := i % 2 == 0
		nyan.append([0.22 + i * 0.28, {
			"leftUpperArm": Vector3(35, 0, 45 if l else 58), "leftLowerArm": Vector3(0, -128 if l else -112, 0),
			"rightUpperArm": Vector3(35, 0, -58 if l else -45), "rightLowerArm": Vector3(0, 112 if l else 128, 0),
			"head": Vector3(0, 0, 14 if l else -14), "spine": Vector3(0, 0, 4 if l else -4),
			"lift": 0.015 if l else 0.0, "face:joy": 1.0}])
	c["nyan"] = nyan + [[1.4, nyan[-1][1]]]

	# A salute with a wink.
	var salute := {"rightUpperArm": Vector3(25, 0, 5), "rightLowerArm": Vector3(0, 30, 120),
		"head": Vector3(0, 0, -6), "chest": Vector3(5, 0, 0), "face:fun": 0.8, "face:wink": 1.0}
	var salute_up := salute.duplicate()
	salute_up["lift"] = 0.025
	c["salute"] = [[0.25, salute], [0.4, salute_up], [0.55, salute], [1.4, salute]]

	# Blowing a kiss: hand to her mouth, then out to you.
	var kiss_mouth := {"rightUpperArm": Vector3(25, 0, -35), "rightLowerArm": Vector3(0, 40, 120),
		"head": Vector3(0, 0, -6), "face:blink": 1.0}
	var kiss_out := {"rightUpperArm": Vector3(0, 65, -10), "rightLowerArm": Vector3(0, 15, 10),
		"head": Vector3(0, 0, 8), "face:wink": 1.0, "face:fun": 0.8, "lift": 0.02}
	c["kiss"] = [[0.3, kiss_mouth], [0.6, kiss_mouth], [0.8, kiss_out], [1.5, kiss_out]]

	# Shy: hands behind her back, swaying, tapping a toe.
	var shy := []
	for i in 4:
		var l := i % 2 == 0
		shy.append([0.3 + i * 0.35, {"leftUpperArm": Vector3(-22, 0, 75), "rightUpperArm": Vector3(-22, 0, -75),
			"leftLowerArm": Vector3(0, -40, 0), "rightLowerArm": Vector3(0, 40, 0),
			"head": Vector3(-10, 0, 12 if l else 7), "hips": Vector3(0, 0, 4 if l else -4), "spine": Vector3(0, 0, -3 if l else 3),
			"rightUpperLeg": Vector3(8, 0, 0), "rightLowerLeg": Vector3(-35 if l else -8, 0, 0), "face:joy": 1.0}])
	c["shy"] = shy + [[1.8, shy[-1][1]]]

	# Clapping.
	var clap := []
	for i in 8:
		var shut := i % 2 == 1
		clap.append([0.18 + i * 0.13, {
			"leftUpperArm": Vector3(30, 0, 66 if shut else 62), "rightUpperArm": Vector3(30, 0, -66 if shut else -62),
			"leftLowerArm": Vector3(0, -78 if shut else -42, 0), "rightLowerArm": Vector3(0, 78 if shut else 42, 0),
			"lift": 0.015 if shut else 0.0, "head": Vector3(0, 0, 5), "face:joy": 1.0}])
	c["clap"] = clap + [[1.4, clap[-1][1]]]

	# Thinking: hand on her chin, looking up.
	var think := {"rightUpperArm": Vector3(40, 0, -62), "rightLowerArm": Vector3(0, 116, 0),
		"leftUpperArm": Vector3(40, 0, 65), "leftLowerArm": Vector3(0, -95, 0),
		"head": Vector3(8, 15, -10), "neck": Vector3(0, 5, 0)}
	var think2 := think.duplicate()
	think2["head"] = Vector3(10, 22, -14)
	c["think"] = [[0.35, think], [0.9, think2], [1.4, think], [1.9, think2]]

	# "Ganbatte!": a fist pump, the other hand on her hip.
	var fist_down := {"leftUpperArm": Vector3(-15, 0, 55), "leftLowerArm": Vector3(0, 0, 70),
		"rightUpperArm": Vector3(20, 0, -45), "rightLowerArm": Vector3(0, 0, 100), "face:fun": 1.0}
	var fist_up := fist_down.duplicate()
	fist_up.merge({"rightUpperArm": Vector3(0, 0, 25), "rightLowerArm": Vector3(0, 0, 85),
		"lift": 0.03, "head": Vector3(5, 0, -5)}, true)
	c["flex"] = [[0.2, fist_down], [0.38, fist_up], [0.56, fist_down], [0.74, fist_up], [1.4, fist_up]]

	# The kawaii pose: one foot kicked up behind, hands together at her cheek, a wink.
	var kawaii := {"leftUpperArm": Vector3(40, 0, 62), "leftLowerArm": Vector3(0, -130, 0),
		"rightUpperArm": Vector3(55, 0, -40), "rightLowerArm": Vector3(0, 105, 0),
		"head": Vector3(0, 0, 14), "spine": Vector3(0, 0, 4), "hips": Vector3(0, 0, -3),
		"rightUpperLeg": Vector3(-8, 0, 0), "rightLowerLeg": Vector3(-75, 0, 0), "face:wink": 1.0, "face:fun": 0.8}
	c["kawaii"] = [[0.3, kawaii], [1.5, kawaii]]

	# A big heart with her arms over her head.
	var heart := {"leftUpperArm": Vector3(0, 0, -55), "rightUpperArm": Vector3(0, 0, 55),
		"leftLowerArm": Vector3(0, 0, -95), "rightLowerArm": Vector3(0, 0, 95), "head": Vector3(0, 0, 8), "face:joy": 1.0}
	var heart2 := heart.duplicate()
	heart2["head"] = Vector3(0, 0, -8)
	heart2["lift"] = 0.02
	c["heart"] = [[0.35, heart], [0.75, heart2], [1.15, heart], [1.6, heart]]

	# A happy hip wiggle.
	var wiggle := []
	for i in 6:
		var l := i % 2 == 0
		wiggle.append([0.15 + i * 0.15, {"hips": Vector3(0, 10 if l else -10, 8 if l else -8), "spine": Vector3(0, 0, -6 if l else 6),
			"leftUpperArm": Vector3(10, 0, 50), "rightUpperArm": Vector3(10, 0, -50),
			"leftLowerArm": Vector3(0, -45, 0), "rightLowerArm": Vector3(0, 45, 0),
			"head": Vector3(0, 0, 6 if l else -6), "face:fun": 1.0}])
	c["wiggle"] = wiggle + [[1.15, wiggle[-1][1]]]

	# Looking around, a hand shading her eyes.
	var shade := {"rightUpperArm": Vector3(20, 0, 0), "rightLowerArm": Vector3(0, 40, 110)}
	var peek_l := shade.duplicate()
	peek_l.merge({"head": Vector3(5, 30, 0), "spine": Vector3(0, 10, 0)})
	var peek_r := shade.duplicate()
	peek_r.merge({"head": Vector3(5, -30, 0), "spine": Vector3(0, -10, 0)})
	c["peek"] = [[0.35, peek_l], [0.8, peek_l], [1.3, peek_r], [1.8, peek_r]]

	# Humming and swaying, eyes closed.
	var hum := []
	for i in 4:
		var l := i % 2 == 0
		hum.append([0.5 + i * 0.6, {"spine": Vector3(0, 0, 4 if l else -4), "head": Vector3(0, 0, 9 if l else -9),
			"hips": Vector3(0, 0, -2 if l else 2), "face:joy": 1.0}])
	c["hum"] = hum

	# Dizzy (tapped too often): her head goes round, then she wobbles.
	var dizzy := []
	for i in 8:
		var a := i * PI / 2.0
		dizzy.append([0.15 + i * 0.15, {"head": Vector3(sin(a) * 10, 0, cos(a) * 12), "spine": Vector3(-sin(a) * 4, 0, -cos(a) * 5),
			"leftUpperArm": Vector3(0, 0, 45 + sin(a) * 10), "rightUpperArm": Vector3(0, 0, -45 + sin(a) * 10), "face:blink": 1.0}])
	var wobble := crouch.duplicate()
	wobble.merge({"lift": -0.03, "head": Vector3(-6, 0, 10), "face:blink": 0.6}, true)
	c["dizzy"] = dizzy + [[1.6, wobble], [1.9, wobble]]

	# Excited bouncing, arms flapping.
	var bounce := []
	var knees := {"leftUpperLeg": Vector3(15, 0, 0), "rightUpperLeg": Vector3(15, 0, 0),
		"leftLowerLeg": Vector3(-28, 0, 0), "rightLowerLeg": Vector3(-28, 0, 0), "lift": -0.02}
	for i in 6:
		var up_now := i % 2 == 0
		var k := {"leftUpperArm": Vector3(0, 0, 40 if up_now else 65), "rightUpperArm": Vector3(0, 0, -40 if up_now else -65), "face:fun": 1.0}
		if up_now:
			k["lift"] = 0.06
		else:
			k.merge(knees)
		bounce.append([0.14 + i * 0.15, k])
	c["bounce"] = bounce + [[1.1, {"face:fun": 1.0}]]
	return c

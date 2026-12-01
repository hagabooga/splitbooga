extends Control
## UI shell: top bar (back, title, action, sync status) + a navigation stack
## of Screen nodes. Everything works offline except signing in; changes show
## immediately and sync when the connection is back.

var app: ClientApp

var _title: Label
var _back: Button
var _action: Button
var _status: Label
var _holder: VBoxContainer
var _stack: Array = []
var _safe: MarginContainer
var _insets := Vector4.ZERO
var _keyboard_px := 0.0      # on-screen keyboard height, in UI pixels
var _last_focus: Control


func _ready() -> void:
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	UiKit.set_dark(_wants_dark())
	theme = UiKit.make_theme()
	get_tree().set_quit_on_go_back(false)
	get_tree().node_added.connect(_on_node_added)
	_build_shell()
	_setup_web_history()
	app.signed_in.connect(func():
		app.trace("ui: signed in, opening the first screen")
		reset_to(_home())
		mascot("wave")
		app.trace("ui: showing %s" % current().get_script().get_global_name()))
	app.signed_out.connect(func(): reset_to(SignInScreen.new()))
	app.profile_changed.connect(_on_profile_changed)
	app.data_changed.connect(func(_scopes): _refresh_top())
	app.sync.status_changed.connect(func(_s):
		_update_status()
		var top := current()
		if top is SignInScreen:
			top.refresh())
	app.sync.op_rejected.connect(func(op: Dictionary, reason: String):
		toast("The server didn't accept a change to a %s: %s" % [op.get("type", "item"), Screen.friendly(reason.get_slice(":", 0))], 5.0, "pout"))
	reset_to(_home() if app.is_signed_in() else SignInScreen.new())


# ================================================================ light / dark

const SETTINGS_FILE := "user://settings.cfg"
var _bg: ColorRect
var _bar: PanelContainer


## "dark" (the default), "light" or "system" (this device's choice).
func theme_choice() -> String:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	return str(cfg.get_value("ui", "theme", "dark"))


## Saves the choice and redraws everything in it (staying on the Account screen).
func set_theme_choice(choice: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	cfg.set_value("ui", "theme", choice)
	cfg.save(SETTINGS_FILE)
	UiKit.set_dark(_wants_dark())
	theme = UiKit.make_theme()
	_bg.color = UiKit.BG
	_bar.add_theme_stylebox_override("panel", _bar_style())
	if _toast:
		_toast.add_theme_stylebox_override("panel", UiKit.box(UiKit.TOAST, 12, 14))
	if app.is_signed_in():
		reset_to(_home())
		push(AccountScreen.new())
	else:
		reset_to(SignInScreen.new())


func _wants_dark() -> bool:
	match theme_choice():
		"dark":
			return true
		"light":
			return false
	# System: the phone's / browser's / computer's setting.
	if OS.has_feature("web"):
		return JavaScriptBridge.eval("window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches", true) == true
	return DisplayServer.is_dark_mode_supported() and DisplayServer.is_dark_mode()


# ================================================================ mascot

var _mascot: Mascot


## Whether this device shows the mascot (Account > Appearance).
func mascot_enabled() -> bool:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	return bool(cfg.get_value("ui", "mascot", true))


func set_mascot_enabled(on: bool) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	cfg.set_value("ui", "mascot", on)
	cfg.save(SETTINGS_FILE)
	if on and _mascot == null:
		_add_mascot()
	elif not on and _mascot:
		_mascot.queue_free()
		_mascot = null
	for s in _stack:
		s.set_bottom_room(_mascot_room())


## Tells the mascot what happened: a mood or pose name (see Mascot.MOODS).
func mascot(mood: String) -> void:
	if _mascot:
		_mascot.react(mood)


## Where she stands: (0, 0) top-left .. (1, 1) bottom-right of the area she
## can be in (below the top bar, inside the notch insets). People drag her.
var _mascot_at := Vector2.ONE


func _add_mascot() -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	var at = cfg.get_value("ui", "mascot_at", Vector2.ONE)
	_mascot_at = (at as Vector2).clamp(Vector2.ZERO, Vector2.ONE) if at is Vector2 else Vector2.ONE
	_mascot = Mascot.new()
	_mascot.zoom = clampf(float(cfg.get_value("ui", "mascot_zoom", 1.0)), Mascot.MIN_ZOOM, Mascot.MAX_ZOOM)
	add_child(_mascot)
	if _toast:
		move_child(_toast, -1)  # toasts stay on top
	_mascot.dropped.connect(_on_mascot_dropped)
	_mascot.scaled.connect(_on_mascot_scaled)
	if not resized.is_connected(_place_mascot):
		resized.connect(_place_mascot)
		_bar.resized.connect(_place_mascot)
	_place_mascot.call_deferred()  # once the top bar has its height


## The rectangle her top-left corner can be in (this control's coordinates).
func _mascot_area() -> Rect2:
	var top := _insets.y + (_bar.size.y if _bar else 0.0)
	var from := Vector2(_insets.x + 2, top)
	var to := Vector2(size.x - _insets.z - 2, size.y - maxf(_insets.w, _keyboard_px)) - Mascot.SIZE * _mascot.zoom
	return Rect2(from, (to - from).max(Vector2.ZERO))


func _place_mascot() -> void:
	if _mascot == null:
		return
	var area := _mascot_area()
	_mascot.set_anchors_preset(PRESET_TOP_LEFT)
	_mascot.size = Mascot.SIZE * _mascot.zoom
	_mascot.position = area.position + area.size * _mascot_at
	_mascot.drag_area = area


## She was pinched to another size: remember it.
func _on_mascot_scaled(z: float) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	cfg.set_value("ui", "mascot_zoom", z)
	cfg.save(SETTINGS_FILE)


## She was put down somewhere: remember it (as a share of the area, so it
## fits other screen sizes too).
func _on_mascot_dropped(at: Vector2) -> void:
	var area := _mascot_area()
	_mascot_at = Vector2(
		(at.x - area.position.x) / area.size.x if area.size.x > 0 else 1.0,
		(at.y - area.position.y) / area.size.y if area.size.y > 0 else 1.0).clamp(Vector2.ZERO, Vector2.ONE)
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	cfg.set_value("ui", "mascot_at", _mascot_at)
	cfg.save(SETTINGS_FILE)
	for s in _stack:
		s.set_bottom_room(_mascot_room())
	_place_mascot()  # back inside the area if she was pinched past its edge


## Room at the end of screens so the last things scroll clear of her (only
## when she stands low).
func _mascot_room() -> float:
	return _mascot.size.y - 24 if _mascot and _mascot_at.y > 0.5 else 0.0


## Every button in the app: the mascot glances at it when it's pressed.
func _on_node_added(n: Node) -> void:
	if n is BaseButton and not n.has_meta("mascot_hook"):  # moved buttons come back here
		n.set_meta("mascot_hook", true)
		n.pressed.connect(_on_button_pressed.bind(n))


func _on_button_pressed(b: BaseButton) -> void:
	if _mascot and is_instance_valid(b) and b.is_inside_tree():
		_mascot.notice(b.get_global_rect().get_center())


## While you type she looks at the box you're typing in and bobs along with
## each character. (She stays visible; with an on-screen keyboard her area
## ends above it, see _follow_keyboard.) The text is compared each frame, as
## phone keyboards in a browser don't send key events.
var _typing_in: Control
var _typed := ""


func _watch_typing() -> void:
	if _mascot == null:
		return
	var focus := get_viewport().gui_get_focus_owner()
	var box: Control = focus if (focus is LineEdit or focus is TextEdit) else null
	if box != _typing_in:
		_typing_in = box
		_typed = box.text if box else ""
		if box:
			_mascot.glance_at(box.get_global_rect().get_center(), 2500)
	elif box and box.text != _typed:
		_mascot.bobble(box.text.length() < _typed.length())
		_mascot.glance_at(box.get_global_rect().get_center(), 2500)
		_typed = box.text


## Where a signed-in person starts: their groups, or first their profile.
func _home() -> Screen:
	return ProfileSetupScreen.new() if app.needs_username() else GroupsScreen.new()


## Username saved (here or on another device), or found missing.
func _on_profile_changed() -> void:
	if not app.is_signed_in() or _stack.is_empty():
		return
	var on_setup: bool = _stack[0] is ProfileSetupScreen
	if app.needs_username() != on_setup:
		reset_to(_home())
	else:
		_refresh_top()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_GO_BACK_REQUEST:
		if _stack.size() > 1:
			pop()
		else:
			get_tree().quit()  # Android back on the home screen leaves the app


func _process(_delta: float) -> void:
	_web_poll_back()
	_update_status()
	_follow_keyboard()
	_watch_typing()


## Godot doesn't move the UI for the phone's on-screen keyboard, so pad the
## bottom by the keyboard height and keep the focused field scrolled into view.
func _follow_keyboard() -> void:
	var kb := 0.0
	# Only the installed app can ask for the keyboard's height. In a browser
	# Godot can't (it warns every frame); the page shrinks for the keyboard
	# instead (index.html: interactive-widget=resizes-content).
	if OS.has_feature("mobile") and DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
		var win := DisplayServer.window_get_size()
		if win.y > 0:
			kb = DisplayServer.virtual_keyboard_get_height() * get_viewport_rect().size.y / win.y
	var focus := get_viewport().gui_get_focus_owner()
	if is_equal_approx(kb, _keyboard_px) and focus == _last_focus:
		return
	if not is_equal_approx(kb, _keyboard_px):
		_keyboard_px = kb
		_place_mascot()  # above the keyboard
	_last_focus = focus
	_safe.add_theme_constant_override("margin_bottom", int(maxf(_insets.w, kb)))
	var top := current()
	if top and focus and top.is_ancestor_of(focus):
		top.ensure_control_visible.call_deferred(focus)


# ================================================================ navigation

func current() -> Screen:
	return _stack.back() if not _stack.is_empty() else null


func push(screen: Screen) -> void:
	_add(screen)
	_web_record()


## Back one screen. On the web this goes through the browser's history (the
## popstate that follows does the pop), so the phone's Back button and ours agree.
func pop() -> void:
	if _stack.size() <= 1:
		return
	if _web_history:
		_web_pop_requested_ms = Time.get_ticks_msec()
		JavaScriptBridge.eval("history.back();", true)
		return
	_pop_now()


func pop_to_root() -> void:
	var popped := 0
	while _stack.size() > 1:
		_stack.pop_back().queue_free()
		popped += 1
	_web_rewind(popped)
	var top := current()
	if top:
		top.visible = true
		top.refresh()
	update_bar()


func replace(screen: Screen) -> void:
	if not _stack.is_empty():
		_stack.pop_back().queue_free()
	_add(screen)  # same depth: the history entry stays


func reset_to(screen: Screen) -> void:
	_web_rewind(_stack.size() - 1)
	for s in _stack:
		s.queue_free()
	_stack.clear()
	_add(screen)


func _add(screen: Screen) -> void:
	var top := current()
	if top:
		top.visible = false
	screen.app = app
	screen.nav = self
	_stack.append(screen)
	_holder.add_child(screen)
	screen.set_bottom_room(_mascot_room())
	screen.build()
	update_bar()


func _pop_now() -> void:
	if _stack.size() <= 1:
		return
	var s: Screen = _stack.pop_back()
	s.queue_free()
	var top := current()
	top.visible = true
	top.refresh()
	update_bar()


# ================================================================ browser Back (web)
# On the web, the phone's Back button (and the browser's) walks the page's
# history; without this it would leave the app (to Google's sign-in pages,
# say) instead of going back a screen. Every screen pushed adds a history
# entry {sb: depth}; Back brings us to a lower entry and we pop down to it.
# On the first screen, Back leaves the page as usual.

var _web_history := false
var _web_back_pending := false
var _web_pop_requested_ms := 0
var _web_popstate_cb = null  # the JS callback; must stay referenced


func _setup_web_history() -> void:
	if not OS.has_feature("web"):
		return
	JavaScriptBridge.eval("""
		history.replaceState({sb: 0}, '');
		window.__sbDepth = 0;
		window.addEventListener('popstate', function (e) {
			window.__sbDepth = (e.state && typeof e.state.sb === 'number') ? e.state.sb : 0;
		});""", true)
	_web_popstate_cb = JavaScriptBridge.create_callback(func(_args: Array): _web_back_pending = true)
	JavaScriptBridge.get_interface("window").addEventListener("popstate", _web_popstate_cb)
	_web_history = true


## Called every frame: applies Back presses.
func _web_poll_back() -> void:
	if not _web_history:
		return
	if _web_back_pending:
		_web_back_pending = false
		_web_pop_requested_ms = 0
		var depth := int(JavaScriptBridge.eval("window.__sbDepth", true))
		while _stack.size() - 1 > maxi(depth, 0):
			_pop_now()
	elif _web_pop_requested_ms > 0 and Time.get_ticks_msec() - _web_pop_requested_ms > 700:
		# Our history.back() didn't come back as a popstate (history out of
		# step after a reload, say): pop directly.
		_web_pop_requested_ms = 0
		_pop_now()


## A screen was pushed: give it a history entry.
func _web_record() -> void:
	if _web_history:
		JavaScriptBridge.eval("history.pushState({sb: %d}, '');" % (_stack.size() - 1), true)


## `count` screens were closed at once: step history back over their entries.
func _web_rewind(count: int) -> void:
	if _web_history and count > 0:
		JavaScriptBridge.eval("history.go(%d);" % -count, true)


var _action_fn := Callable()  # the top bar button's current screen action


func update_bar() -> void:
	var top := current()
	if top == null:
		return
	_title.text = top.title
	_back.visible = _stack.size() > 1
	var a := top.action()
	_action.visible = not a.is_empty()
	if not a.is_empty():
		_action.text = a.text
		# Only the previous screen's action: the mascot listens to this button too.
		if _action_fn.is_valid() and _action.pressed.is_connected(_action_fn):
			_action.pressed.disconnect(_action_fn)
		_action_fn = a.fn
		_action.pressed.connect(_action_fn)


var _toast: PanelContainer
var _toast_label: Label
var _toast_tween: Tween


## A short message at the bottom of the screen that fades out. The mascot
## says it (next to her), with an optional pose: "pout" for errors, ...
func toast(text: String, seconds: float = 5.0, mood: String = "") -> void:
	if _toast == null:
		_toast = PanelContainer.new()
		_toast.add_theme_stylebox_override("panel", UiKit.box(UiKit.TOAST, 12, 14))
		_toast.set_anchors_and_offsets_preset(PRESET_BOTTOM_WIDE)
		_toast.offset_left = 16
		_toast.offset_right = -16
		_toast.offset_bottom = -24
		_toast.grow_vertical = GROW_DIRECTION_BEGIN
		_toast.mouse_filter = MOUSE_FILTER_IGNORE
		_toast_label = UiKit.label("", 15, Color.WHITE)
		_toast.add_child(_toast_label)
		add_child(_toast)
	_toast_label.text = text
	_toast.offset_bottom = -24 - maxf(_insets.w, _keyboard_px)
	_toast.offset_left = 16
	_toast.offset_right = -16
	if _mascot and not _mascot.is_ducked():
		_mascot.say(text, mood)
		# Beside her when she stands at the bottom, as if she says it.
		var her := _mascot.get_rect()
		if her.end.y > size.y - _insets.w - 90:
			if her.get_center().x > size.x / 2.0:
				_toast.offset_right = minf(-16.0, her.position.x - size.x + 4)
			else:
				_toast.offset_left = maxf(16.0, her.end.x - 4)
	_toast.modulate.a = 1.0
	_toast.visible = true
	if _toast_tween:
		_toast_tween.kill()
	_toast_tween = create_tween()
	_toast_tween.tween_interval(seconds)
	_toast_tween.tween_property(_toast, "modulate:a", 0.0, 0.4)
	_toast_tween.tween_callback(func(): _toast.visible = false)


func _refresh_top() -> void:
	var top := current()
	if top and is_instance_valid(top):
		top.refresh()
		update_bar()


# ================================================================ shell

func _build_shell() -> void:
	_bg = ColorRect.new()
	_bg.color = UiKit.BG
	_bg.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	add_child(_bg)

	_safe = MarginContainer.new()
	_safe.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	_insets = _safe_insets()
	_safe.add_theme_constant_override("margin_left", int(_insets.x))
	_safe.add_theme_constant_override("margin_top", int(_insets.y))
	_safe.add_theme_constant_override("margin_right", int(_insets.z))
	_safe.add_theme_constant_override("margin_bottom", int(_insets.w))
	add_child(_safe)

	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 0)
	_safe.add_child(col)

	var bar := PanelContainer.new()
	_bar = bar
	bar.add_theme_stylebox_override("panel", _bar_style())
	col.add_child(bar)
	var bar_col := VBoxContainer.new()
	bar_col.add_theme_constant_override("separation", 0)
	bar.add_child(bar_col)
	var bar_row := HBoxContainer.new()
	bar_col.add_child(bar_row)
	_back = UiKit.link_button("‹ Back", Color.WHITE)
	_back.pressed.connect(pop)
	bar_row.add_child(_back)
	_title = UiKit.line("", 22, Color.WHITE)
	_title.size_flags_horizontal = SIZE_EXPAND_FILL
	bar_row.add_child(_title)
	_action = UiKit.link_button("", Color.WHITE)
	_action.add_theme_font_size_override("font_size", 17)
	bar_row.add_child(_action)
	_status = UiKit.line("", 13, Color(1, 1, 1, 0.85))
	bar_col.add_child(_status)

	_holder = VBoxContainer.new()
	_holder.size_flags_vertical = SIZE_EXPAND_FILL
	col.add_child(_holder)

	if mascot_enabled():
		_add_mascot()


## The top bar: pink like her hoodie, with a teal edge like her skirt.
func _bar_style() -> StyleBoxFlat:
	var s := UiKit.box(UiKit.ACCENT, 0, 12)
	s.border_width_bottom = 3
	s.border_color = UiKit.ACCENT_2
	return s


func _update_status() -> void:
	if _status == null or app == null or app.sync == null:
		return
	var s := ""
	match app.sync.status():
		"online", "signed_out":
			s = "● Online"
		"syncing":
			s = "↻ Syncing…"
		"connecting":
			s = "… Connecting"
		_:
			s = "○ Offline"
	var pending := app.pending_count()
	if pending > 0:
		s += " · %d change%s not synced yet" % [pending, "" if pending == 1 else "s"]
	if app.blobs and app.blobs.pending_count() > 0:
		s += " · %d photo%s uploading" % [app.blobs.pending_count(), "" if app.blobs.pending_count() == 1 else "s"]
	if _status.text != s:
		_status.text = s


## Left/top/right/bottom insets for notches and home indicators (mobile only),
## converted from screen pixels to UI pixels.
func _safe_insets() -> Vector4:
	if not OS.has_feature("mobile"):
		return Vector4.ZERO
	var win := DisplayServer.window_get_size()
	var safe := DisplayServer.get_display_safe_area()
	if win.x <= 0 or win.y <= 0:
		return Vector4.ZERO
	var scale := get_viewport_rect().size / Vector2(win)
	return Vector4(
		safe.position.x * scale.x, safe.position.y * scale.y,
		(win.x - safe.end.x) * scale.x, (win.y - safe.end.y) * scale.y)

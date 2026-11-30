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
	_build_shell()
	_setup_web_history()
	app.signed_in.connect(func():
		app.trace("ui: signed in, opening the first screen")
		reset_to(_home())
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
		toast("The server didn't accept a change to a %s: %s" % [op.get("type", "item"), Screen.friendly(reason.get_slice(":", 0))]))
	reset_to(_home() if app.is_signed_in() else SignInScreen.new())


# ================================================================ light / dark

const SETTINGS_FILE := "user://settings.cfg"
var _bg: ColorRect
var _bar: PanelContainer


## "system", "light" or "dark" (this device's choice).
func theme_choice() -> String:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	return str(cfg.get_value("ui", "theme", "system"))


## Saves the choice and redraws everything in it (staying on the Account screen).
func set_theme_choice(choice: String) -> void:
	var cfg := ConfigFile.new()
	cfg.load(SETTINGS_FILE)
	cfg.set_value("ui", "theme", choice)
	cfg.save(SETTINGS_FILE)
	UiKit.set_dark(_wants_dark())
	theme = UiKit.make_theme()
	_bg.color = UiKit.BG
	_bar.add_theme_stylebox_override("panel", UiKit.box(UiKit.ACCENT, 0, 12))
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
	_keyboard_px = kb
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
		for c in _action.pressed.get_connections():
			_action.pressed.disconnect(c.callable)
		_action.pressed.connect(a.fn)


var _toast: PanelContainer
var _toast_label: Label
var _toast_tween: Tween


## A short message at the bottom of the screen that fades out.
func toast(text: String, seconds: float = 5.0) -> void:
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
	bar.add_theme_stylebox_override("panel", UiKit.box(UiKit.ACCENT, 0, 12))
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
			s = "○ Offline" if app.sync.enabled else "○ Working offline"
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

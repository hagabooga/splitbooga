class_name UserPicker
extends VBoxContainer
## Search box + results for finding people by username (needs a connection).
## Emits `picked` with {"id", "username"}. `status_of(user) -> String` lets the
## owner mark people who can't be picked again ("In group", "Added").

signal picked(user: Dictionary)

const DEBOUNCE_MS := 300

var app: ClientApp
var status_of: Callable = func(_u: Dictionary) -> String: return ""

## func(email: String): set by an owner that can invite people by email. Typing
## an address then offers that.
var invite := Callable()

var _query: LineEdit
var _hint: Label
var _results: VBoxContainer
var _users: Array = []
var _due_ms := 0
var _seq := 0


func _init(p_app: ClientApp) -> void:
	app = p_app
	add_theme_constant_override("separation", 8)
	_query = UiKit.username_edit("Search by username")
	_query.clear_button_enabled = true
	UiKit.on_text_change(_query, func(_t): _due_ms = Time.get_ticks_msec() + DEBOUNCE_MS)
	_query.text_submitted.connect(func(_t): _due_ms = 1)
	add_child(_query)
	_hint = UiKit.label("", 14, UiKit.MUTED)
	_hint.visible = false
	add_child(_hint)
	_results = VBoxContainer.new()
	_results.add_theme_constant_override("separation", 6)
	add_child(_results)


func _process(_delta: float) -> void:
	if _due_ms != 0 and Time.get_ticks_msec() >= _due_ms:
		_due_ms = 0
		_search()


## Redraws the current results (after the owner's state changed).
func redraw() -> void:
	for ch in _results.get_children():
		ch.queue_free()
	for u in _users:
		_results.add_child(_row(u))


func _set_hint(text: String) -> void:
	_hint.text = text
	_hint.visible = text != ""


func _search() -> void:
	_seq += 1
	var mine := _seq
	_users = []
	redraw()
	var typed := _query.text.strip_edges()
	var q := Schema.username_query(typed)
	if typed == "" or typed == "@":
		_set_hint("")
		return
	var email := Schema.normalize_email(typed)
	if email != "" and not typed.begins_with("@"):
		if invite.is_valid():
			_set_hint("That's an email address. If they aren't on Boogawise yet, invite them:")
			var b := UiKit.button("Invite by email", true)
			b.pressed.connect(func(): invite.call(email))
			_results.add_child(b)
		else:
			_set_hint("People are found by username. This server can't invite them by email.")
		return
	if q == "":
		_set_hint("Usernames only use letters, numbers, _ and .")
		return
	if q.length() < 2:
		_set_hint("Keep typing…")
		return
	_set_hint("Searching…")
	var r: Dictionary = await app.search_users(q)
	if mine != _seq or not is_inside_tree():
		return  # a newer search started, or the screen closed
	if not r.ok:
		_set_hint("You're offline. Finding people needs a connection." if r.error == "offline" else Screen.friendly(r.error))
		return
	_users = r.users
	_set_hint("Nobody's username starts with \"%s\"." % q if _users.is_empty() else "")
	redraw()


func _row(u: Dictionary) -> Control:
	var p := UiKit.panel(10)
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.custom_minimum_size.y = 44  # same height with or without the Add button
	p.add_child(row)
	var name_label := UiKit.line("@" + str(u.username), 17, UiKit.TEXT)
	name_label.size_flags_horizontal = SIZE_EXPAND_FILL
	row.add_child(name_label)
	var status: String = status_of.call(u)
	if status != "":
		row.add_child(UiKit.tag(status, 15, UiKit.MUTED))
	else:
		var add := UiKit.button("Add", true)
		add.custom_minimum_size = Vector2(88, 44)
		add.pressed.connect(func(): picked.emit(u))
		row.add_child(add)
	return p

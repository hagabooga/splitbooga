class_name NewGroupScreen
extends Screen
## Create a group and add people found by username.

var _name: LineEdit
var _currency: OptionButton
var _people: Array = []   # [{"id", "username"}]
var _chosen: VBoxContainer
var _picker: UserPicker


func build() -> void:
	title = "New group"
	_name = UiKit.line_edit("e.g. Lisbon trip, Flat 3B")
	body.add_child(UiKit.field("Group name", _name))
	var profile := ledger().profile()
	var cur := str(Merge.value(profile, "default_currency")) if not profile.is_empty() else "USD"
	_currency = UiKit.currency_option(cur)
	body.add_child(UiKit.field("Currency", _currency))

	body.add_child(UiKit.section("People"))
	_chosen = VBoxContainer.new()
	_chosen.add_theme_constant_override("separation", 6)
	body.add_child(_chosen)
	_picker = UserPicker.new(app)
	_picker.status_of = func(u: Dictionary) -> String:
		return "Added" if _index_of(str(u.id)) >= 0 else ""
	_picker.picked.connect(func(u: Dictionary):
		if _index_of(str(u.id)) < 0:
			_people.append(u)
		_redraw())
	body.add_child(_picker)
	body.add_child(UiKit.label("You can add more people later.", 14, UiKit.MUTED))

	body.add_child(error_slot())
	var create := UiKit.button("Create group", true)
	create.pressed.connect(_create)
	body.add_child(create)
	_redraw()
	UiKit.autofocus(_name)


func _index_of(user_id: String) -> int:
	for i in _people.size():
		if str(_people[i].id) == user_id:
			return i
	return -1


func _redraw() -> void:
	clear(_chosen)
	_chosen.add_child(UiKit.line(ledger().my_name() + " (you)", 17, UiKit.TEXT))
	for u in _people:
		var user_id := str(u.id)
		var name_label := UiKit.line("@" + str(u.username), 17, UiKit.TEXT)
		name_label.size_flags_horizontal = SIZE_EXPAND_FILL
		var rm := UiKit.link_button("Remove", UiKit.DANGER)
		rm.pressed.connect(func():
			var i := _index_of(user_id)
			if i >= 0:
				_people.remove_at(i)
			_redraw())
		_chosen.add_child(UiKit.hrow([name_label, rm]))
	_picker.redraw()


func _create() -> void:
	var group_name := _name.text.strip_edges()
	if group_name == "":
		show_error("Give the group a name.")
		return
	var r := ledger().create_group(group_name, str(UiKit.selected_meta(_currency)), _people)
	if not r.ok:
		show_error(friendly(r.error))
		return
	react("cheer")
	nav.replace(GroupScreen.make(r.scope))

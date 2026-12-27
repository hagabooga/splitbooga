class_name NewGroupScreen
extends Screen
## Create a group and add people: found by username, or invited by email. The
## emails go out once the group is on the server. If some can't be sent, this
## stays open with the reasons, so nobody has to be typed in again.

var scope := ""           # the group, once it's made
var _name: LineEdit
var _currency: OptionButton
var _people: Array = []   # [{"id", "username"}]
var _invites: Array = []  # [{"name", "email", "member_id", "error"}]
var _chosen: VBoxContainer
var _picker: UserPicker
var _invite: Button
var _hint: Label
var _create_button: Button
var _open: Button
var _sending := false


func is_form() -> bool:
	return true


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
	_invite = UiKit.button("Invite by email")
	_invite.pressed.connect(func(): nav.push(InviteScreen.for_new_group(_add_invite)))
	body.add_child(_invite)
	_hint = UiKit.label("You can add more people later.", 14, UiKit.MUTED)
	body.add_child(_hint)

	body.add_child(error_slot())
	_create_button = UiKit.button("Create group", true)
	_create_button.pressed.connect(_create)
	body.add_child(_create_button)
	_open = UiKit.link_button("Open the group")
	_open.pressed.connect(func(): nav.replace(GroupScreen.make(scope)))
	body.add_child(_open)
	if not app.invites_done.is_connected(_on_invites_done):
		app.invites_done.connect(_on_invites_done)
	_redraw()
	UiKit.autofocus(_name)


func refresh() -> void:
	_redraw()


func _index_of(user_id: String) -> int:
	for i in _people.size():
		if str(_people[i].id) == user_id:
			return i
	return -1


## Someone to invite, from InviteScreen. Returns "" or what's wrong.
func _add_invite(person_name: String, email: String) -> String:
	var address := Schema.normalize_email(email)
	if address == Schema.normalize_email(app.session.user.get("email", "")):
		return "already_in_group"
	if _invites.any(func(p): return p.email == address):
		return "already_listed"
	_invites.append({"name": person_name, "email": address, "member_id": "", "error": ""})
	return ""


func _redraw() -> void:
	clear(_chosen)
	_chosen.add_child(UiKit.line(ledger().my_name() + " (you)", 17, UiKit.TEXT))
	for u in _people:
		var user_id := str(u.id)
		_person("@" + str(u.username), func():
			var i := _index_of(user_id)
			if i >= 0:
				_people.remove_at(i))
	for p in _invites:
		_person(p.name, func(): _invites.erase(p))
		_chosen.add_child(UiKit.label(friendly(p.error) if p.error != "" else "Gets an invite at %s" % p.email, 14, UiKit.DANGER if p.error != "" else UiKit.MUTED))
	var made := scope != ""
	var can_invite := app.can_invite_by_email()
	_name.editable = not made
	_currency.disabled = made
	_picker.visible = not made
	_picker.invite = (func(email: String): nav.push(InviteScreen.for_new_group(_add_invite, email))) if can_invite else Callable()
	_picker.redraw()
	_invite.visible = can_invite and not made
	_hint.visible = not made
	_open.visible = made
	_create_button.disabled = _sending
	_create_button.text = "Sending invites…" if _sending else ("Try again" if made else "Create group")
	_create_button.visible = not made or not _invites.is_empty()


func _person(text: String, remove: Callable) -> void:
	var name_label := UiKit.line(text, 17, UiKit.TEXT)
	name_label.size_flags_horizontal = SIZE_EXPAND_FILL
	var row: Array = [name_label]
	if scope == "" or (text.left(1) != "@" and not _sending):  # (who was added by username is in the group now)
		var rm := UiKit.link_button("Remove", UiKit.DANGER)
		rm.pressed.connect(func():
			remove.call()
			_redraw())
		row.append(rm)
	_chosen.add_child(UiKit.hrow(row))


func _create() -> void:
	if _sending:
		return
	if scope == "":
		var group_name := _name.text.strip_edges()
		if group_name == "":
			show_error("Give the group a name.")
			return
		var r := ledger().create_group(group_name, str(UiKit.selected_meta(_currency)), _people)
		if not r.ok:
			show_error(friendly(r.error))
			return
		scope = r.scope
		react("cheer")
	if _invites.is_empty():
		nav.replace(GroupScreen.make(scope))
		return
	show_error("")
	_sending = true
	for p in _invites:
		p.error = ""
	_redraw()
	app.invite_all(scope, _invites.duplicate(true))


func _on_invites_done(for_scope: String, _sent: Array, left: Array) -> void:
	if for_scope != scope or not _sending:
		return
	_sending = false
	_invites = left
	if left.is_empty():
		if nav.current() == self:
			nav.replace(GroupScreen.make(scope))
		return
	show_error("The group is made, but %s." % ("this invite wasn't sent" if left.size() == 1 else "these invites weren't sent"))
	_redraw()

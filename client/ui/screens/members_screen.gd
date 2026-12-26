class_name MembersScreen
extends Screen
## People in a group: find and add by username, invite by email, remove (when settled up).

var scope := ""
var _picker: UserPicker
var _list: VBoxContainer
var _invite: Button


static func make(p_scope: String) -> MembersScreen:
	var s := MembersScreen.new()
	s.scope = p_scope
	return s


func build() -> void:
	title = "People"
	body.add_child(UiKit.section("Add a person"))
	_picker = UserPicker.new(app)
	_picker.status_of = func(u: Dictionary) -> String:
		return "In group" if ledger().has_member_user(scope, str(u.id)) else ""
	_picker.picked.connect(_add)
	body.add_child(_picker)
	_invite = UiKit.button("Invite by email")
	_invite.pressed.connect(func(): nav.push(InviteScreen.make(scope)))
	body.add_child(_invite)
	body.add_child(error_slot())
	body.add_child(UiKit.section("People"))
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 8)
	body.add_child(_list)
	refresh()


func refresh() -> void:
	if not app.is_signed_in():
		return
	if ledger().group(scope).is_empty():
		nav.pop_to_root.call_deferred()
		return
	rebuild(_list, _fill)
	_invite.visible = app.can_invite_by_email()
	if _picker:
		_picker.invite = (func(email: String): nav.push(InviteScreen.make(scope, "", email))) if _invite.visible else Callable()
		_picker.redraw()


func _add(user: Dictionary) -> void:
	var r := ledger().add_member(scope, user)
	show_error("" if r.ok else friendly(r.error))
	_picker.redraw()


func _fill(list: Container) -> void:
	var l := ledger()
	var mine := l.my_member_id(scope)
	var net: Dictionary = l.balances(scope).net
	for m in l.members(scope):
		var p := UiKit.panel(12)
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 8)
		p.add_child(row)
		var info := VBoxContainer.new()
		info.size_flags_horizontal = SIZE_EXPAND_FILL
		info.add_theme_constant_override("separation", 2)
		row.add_child(info)
		var is_me: bool = m.id == mine
		info.add_child(UiKit.line(str(Merge.value(m, "display_name")) + (" (you)" if is_me else ""), 18, UiKit.TEXT))
		var status := ""
		if m.get("pending", false):
			status = "not synced yet"
		elif Merge.value(m, "user_id") == null:
			status = "invited, hasn't joined yet"
		if status != "":
			info.add_child(UiKit.line(status, 14))
		var bal_parts := []
		for cur in net:
			var v := int(net[cur].get(m.id, 0))
			if v != 0:
				bal_parts.append(("gets back " if v > 0 else "owes ") + Money.format(absi(v), cur))
		if not bal_parts.is_empty():
			info.add_child(UiKit.line(", ".join(bal_parts), 14, UiKit.TEXT))
		if not is_me:
			var member_id: String = m.id
			if Merge.value(m, "user_id") == null and app.can_invite_by_email():
				var again := UiKit.link_button("Invite again")
				again.pressed.connect(func(): nav.push(InviteScreen.make(scope, member_id)))
				row.add_child(again)
			var who := str(Merge.value(m, "display_name"))
			var rm := UiKit.link_button("Remove", UiKit.DANGER)
			rm.pressed.connect(func():
				confirm("Remove person", "Remove %s from this group?" % who, "Remove", func():
					var r := ledger().remove_member(scope, member_id)
					if not r.ok:
						show_error(friendly(r.error))))
			row.add_child(rm)
		list.add_child(p)

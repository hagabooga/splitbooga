class_name GroupSettingsScreen
extends Screen
## Rename, default currency, simplify debts, leave or delete the group.

var scope := ""
var _name: LineEdit


static func make(p_scope: String) -> GroupSettingsScreen:
	var s := GroupSettingsScreen.new()
	s.scope = p_scope
	return s


func build() -> void:
	title = "Group settings"
	var l := ledger()
	var g := l.group(scope)
	_name = UiKit.line_edit("Group name", str(Merge.value(g, "name")))
	var save := UiKit.button("Save", true)
	save.custom_minimum_size.x = 96
	save.pressed.connect(func():
		var r := l.update_group(scope, {"name": _name.text})
		show_error("" if r.ok else "Give the group a name."))
	body.add_child(UiKit.field("Name", UiKit.hrow([UiKit.expand(_name), save])))

	var cur := UiKit.currency_option(str(Merge.value(g, "default_currency")))
	cur.item_selected.connect(func(_i): l.update_group(scope, {"default_currency": str(UiKit.selected_meta(cur))}))
	body.add_child(UiKit.field("Default currency for new expenses", cur))

	var simplify := CheckButton.new()
	simplify.text = "Simplify debts"
	simplify.custom_minimum_size.y = 48
	simplify.button_pressed = Merge.value(g, "simplify_debts") == true
	simplify.toggled.connect(func(on): l.update_group(scope, {"simplify_debts": on}))
	body.add_child(simplify)
	body.add_child(UiKit.label("Combines debts so the group settles with as few payments as possible. Example: if Ann owes Ben and Ben owes Cat the same amount, Ann just pays Cat.", 14, UiKit.MUTED))
	body.add_child(error_slot())

	body.add_child(UiKit.spacer(8))
	var export := UiKit.button("Export as spreadsheet (CSV)")
	export.pressed.connect(func():
		var csv := char(0xFEFF) + l.export_csv(scope)  # the mark lets Excel read it as UTF-8 (€, names)
		var r := app.save_file(l.export_file_name(scope), csv.to_utf8_buffer(), "text/csv")
		show_error(("Saved to %s." % r.where) if r.ok else friendly(r.error)))
	body.add_child(export)
	body.add_child(UiKit.label("Every expense and payment, with a column per person showing how it changed their balance. Opens in Excel, Google Sheets or Numbers.", 14, UiKit.MUTED))

	body.add_child(UiKit.spacer(12))
	body.add_child(UiKit.section("Danger zone"))
	var leave := UiKit.link_button("Leave group", UiKit.DANGER)
	leave.pressed.connect(func():
		var alone := l.members(scope).size() <= 1
		var msg := ("You're the only one in \"%s\". Leaving deletes the group and everything in it." if alone \
			else "Leave \"%s\"? You need to be settled up first.") % Merge.value(g, "name")
		confirm("Leave group", msg, "Leave and delete" if alone else "Leave", func():
			var r := l.leave_group(scope)
			if r.ok:
				react("sad")
				nav.pop_to_root()
			else:
				show_error(friendly(r.error))))
	body.add_child(leave)
	body.add_child(UiKit.spacer(8))
	var del := UiKit.danger_button("Delete group")
	body.add_child(del)
	if l.can_delete_group(scope):
		del.pressed.connect(_delete_step_1)
	else:
		del.disabled = true
		var owner_id := l.owner_member_id(scope)
		body.add_child(UiKit.label("Only %s, who created this group, can delete it." % l.who(scope, owner_id), 14, UiKit.MUTED))


## Deleting asks twice: what it means, then type the group's name.
func _delete_step_1() -> void:
	var l := ledger()
	var group_name := str(Merge.value(l.group(scope), "name"))
	var expenses := l.expenses(scope).size()
	var payments := l.settlements(scope).size()
	var people := l.members(scope).size()
	var msg := "Delete \"%s\" for all %d %s in it?\n\nIts %d %s and %d %s will disappear for everyone, and nobody will see this group any more." % [
		group_name, people, "person" if people == 1 else "people",
		expenses, "expense" if expenses == 1 else "expenses", payments, "payment" if payments == 1 else "payments"]
	confirm("Delete group?", msg, "Continue", func(): _delete_step_2.call_deferred())


func _delete_step_2() -> void:
	var group_name := str(Merge.value(ledger().group(scope), "name"))
	confirm_typed("Are you sure?", "To delete it, type the group's name:\n%s" % group_name, group_name, "Delete group", func():
		var r := ledger().delete_group(scope)
		if r.ok:
			react("sad")
			nav.pop_to_root()
		else:
			show_error(friendly(r.error)))


func refresh() -> void:
	if not app.is_signed_in():
		return
	var g := ledger().group(scope)
	if g.is_empty() or Merge.value(g, "deleted"):
		nav.pop_to_root.call_deferred()  # deleted (maybe by the owner, elsewhere), or you left

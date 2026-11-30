class_name PersonScreen
extends Screen
## You and one person across all the groups you share: the total, then each
## group with what's open between you and a "Settle up" button per payment.

var user_id := ""
var _list: VBoxContainer


static func make(p_user_id: String) -> PersonScreen:
	var s := PersonScreen.new()
	s.user_id = p_user_id
	return s


func build() -> void:
	var p := ledger().person(user_id)
	title = str(p.get("name", "Person"))
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 10)
	body.add_child(_list)
	refresh()


func refresh() -> void:
	if not app.is_signed_in():
		return
	if ledger().person(user_id).is_empty():
		nav.pop_to_root.call_deferred()  # no group in common any more
		return
	rebuild(_list, _fill)


func _fill(list: Container) -> void:
	var l := ledger()
	var p := l.person(user_id)
	var card := UiKit.panel(16)
	var card_col := VBoxContainer.new()
	card.add_child(card_col)
	var total := UiKit.label(between_text(str(p.name), p.net), 20)
	total.add_theme_color_override("font_color", UiKit.position_color(p.net) if not p.net.is_empty() else UiKit.TEXT)
	card_col.add_child(total)
	var approx := UiKit.approx_text(l.approx_total(p.net), str(p.name))
	if approx != "":
		card_col.add_child(UiKit.label(approx, 14, UiKit.MUTED))
	list.add_child(card)
	list.add_child(UiKit.section("By group"))
	for ge in p.groups:
		var scope: String = ge.scope
		var panel := UiKit.panel(12)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 6)
		panel.add_child(col)
		var head := HBoxContainer.new()
		var name_label := UiKit.line(str(ge.name), 18, UiKit.TEXT)
		name_label.size_flags_horizontal = SIZE_EXPAND_FILL
		head.add_child(name_label)
		var open := UiKit.link_button("Open")
		open.pressed.connect(func(): nav.push(GroupScreen.make(scope)))
		head.add_child(open)
		col.add_child(head)
		col.add_child(UiKit.line(between_text(str(p.name), ge.net), 15, UiKit.position_color(ge.net) if not ge.net.is_empty() else UiKit.MUTED))
		for t in ge.payments:
			var payment: Dictionary = t
			var amount := Money.format(int(payment.amount), str(payment.currency))
			var you_pay: bool = payment.from == l.my_member_id(scope)
			var settle := UiKit.button(("Settle up: you pay %s %s" % [p.name, amount]) if you_pay else ("Settle up: %s pays you %s" % [p.name, amount]))
			settle.pressed.connect(func(): nav.push(SettleScreen.make(scope, payment)))
			col.add_child(settle)
			if not you_pay:
				var remind := UiKit.link_button("Remind %s to pay" % p.name)
				remind.pressed.connect(func(): send_reminder(scope, str(payment.from)))
				col.add_child(remind)
		list.add_child(panel)


## "bob owes you €12", "you owe bob €5, $3", "settled up with bob".
static func between_text(name: String, net: Dictionary) -> String:
	if net.is_empty():
		return "You're settled up with %s." % name
	var owes_you := []
	var you_owe := []
	var curs := net.keys()
	curs.sort()
	for cur in curs:
		var v := int(net[cur])
		(owes_you if v > 0 else you_owe).append(Money.format(absi(v), cur))
	var parts := []
	if not owes_you.is_empty():
		parts.append("%s owes you %s" % [name, ", ".join(owes_you)])
	if not you_owe.is_empty():
		parts.append("you owe %s %s" % [name, ", ".join(you_owe)])
	var s: String = " and ".join(parts)
	if s.begins_with("you "):
		s = "Y" + s.substr(1)  # a username stays exactly as written
	return s + "."

class_name GroupsScreen
extends Screen
## Home: your overall balance, then your groups or the people you share
## groups with (tabs).

var _list: VBoxContainer
var _totals: Label
var _approx: Label
var _create: Button
var _tab_groups: Button
var _tab_people: Button
var _mode := "groups"


func build() -> void:
	title = "Groups"
	var head := HBoxContainer.new()
	var who := UiKit.line("@" + app.username(), 15, UiKit.MUTED)
	who.size_flags_horizontal = SIZE_EXPAND_FILL
	head.add_child(who)
	body.add_child(head)

	var card := UiKit.panel(16)
	var card_col := VBoxContainer.new()
	card.add_child(card_col)
	_totals = UiKit.label("", 20)
	card_col.add_child(_totals)
	_approx = UiKit.label("", 14, UiKit.MUTED)
	card_col.add_child(_approx)
	body.add_child(card)

	_tab_groups = UiKit.button("Groups")
	_tab_people = UiKit.button("People")
	_tab_groups.pressed.connect(func(): _switch("groups"))
	_tab_people.pressed.connect(func(): _switch("people"))
	body.add_child(UiKit.hrow([UiKit.expand(_tab_groups), UiKit.expand(_tab_people)]))

	_create = UiKit.button("+  New group", true)
	_create.pressed.connect(func(): nav.push(NewGroupScreen.new()))
	body.add_child(_create)

	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 10)
	body.add_child(_list)
	_switch(_mode)


func action() -> Dictionary:
	return {"text": "Account", "fn": func(): nav.push(AccountScreen.new())}


func _switch(mode: String) -> void:
	_mode = mode
	UiKit.set_primary(_tab_groups, mode == "groups")
	UiKit.set_primary(_tab_people, mode == "people")
	_create.visible = mode == "groups"
	refresh()


func refresh() -> void:
	if not app.is_signed_in():
		return
	var totals := ledger().my_totals()
	_totals.text = "Overall, " + UiKit.position_text(totals) if not totals.is_empty() else "You're all settled up."
	_totals.add_theme_color_override("font_color", UiKit.position_color(totals) if not totals.is_empty() else UiKit.TEXT)
	_approx.text = UiKit.approx_text(ledger().approx_total(totals))
	_approx.visible = _approx.text != ""
	rebuild(_list, _fill_people if _mode == "people" else _fill)


func _fill(list: Container) -> void:
	var groups := ledger().groups()
	if groups.is_empty():
		list.add_child(UiKit.label("No groups yet. Create one and add people by their username.", 16, UiKit.MUTED))
		return
	for g in groups:
		var scope: String = g.scope
		var net := ledger().my_net(scope)
		var people := ledger().members(scope).size()
		var sub := "%d %s" % [people, "person" if people == 1 else "people"]
		if g.get("pending", false):
			sub += " · not synced yet"
		var card := UiKit.card_button(76)
		UiKit.card_row(card, str(Merge.value(g, "name")), sub, _short(net), UiKit.position_color(net))
		card.pressed.connect(func(): nav.push(GroupScreen.make(scope)))
		list.add_child(card)


func _fill_people(list: Container) -> void:
	var people := ledger().people()
	if people.is_empty():
		list.add_child(UiKit.label("Nobody here yet. People you share a group with show up here, with what's between you across all your groups.", 16, UiKit.MUTED))
		return
	for p in people:
		var user_id: String = p.user_id
		var n: int = p.groups.size()
		var card := UiKit.card_button(76)
		UiKit.card_row(card, str(p.name), "%d shared %s" % [n, "group" if n == 1 else "groups"], _short_person(p.net), UiKit.position_color(p.net))
		card.pressed.connect(func(): nav.push(PersonScreen.make(user_id)))
		list.add_child(card)


static func _short(net: Dictionary) -> String:
	if net.is_empty():
		return "settled up"
	var curs := net.keys()
	curs.sort()
	var v: int = net[curs[0]]
	var s := ("owed " if v > 0 else "owe ") + Money.format(absi(v), curs[0])
	if curs.size() > 1:
		s += " +%d" % (curs.size() - 1)
	return s


static func _short_person(net: Dictionary) -> String:
	if net.is_empty():
		return "settled up"
	var curs := net.keys()
	curs.sort()
	var v: int = net[curs[0]]
	var s := ("owes you " if v > 0 else "you owe ") + Money.format(absi(v), curs[0])
	if curs.size() > 1:
		s += " +%d" % (curs.size() - 1)
	return s

class_name GroupScreen
extends Screen
## One group: your position, suggested payments, expenses and payments.

var scope := ""
var _dyn: VBoxContainer
var _feed: VBoxContainer
# Search / filter (built once, so typing isn't interrupted by refreshes)
var _search: LineEdit
var _filters: VBoxContainer
var _filter_toggle: Button
var _member: OptionButton
var _category: OptionButton
var _month: OptionButton
var _count: Label


static func make(p_scope: String) -> GroupScreen:
	var s := GroupScreen.new()
	s.scope = p_scope
	return s


func build() -> void:
	_dyn = VBoxContainer.new()
	_dyn.add_theme_constant_override("separation", 12)
	body.add_child(_dyn)

	body.add_child(UiKit.section("Expenses & payments"))
	_search = UiKit.line_edit("Search expenses")
	_search.clear_button_enabled = true
	UiKit.on_text_change(_search, func(_t): _refresh_feed())
	_filter_toggle = UiKit.button("Filter")
	_filter_toggle.custom_minimum_size.x = 96
	_filter_toggle.pressed.connect(func():
		_filters.visible = not _filters.visible
		_update_filter_button())
	body.add_child(UiKit.hrow([UiKit.expand(_search), _filter_toggle]))
	_filters = VBoxContainer.new()
	_filters.add_theme_constant_override("separation", 8)
	_filters.visible = false
	_member = OptionButton.new()
	_category = OptionButton.new()
	_month = OptionButton.new()
	for o in [_member, _category, _month]:
		o.custom_minimum_size.y = 48
		o.item_selected.connect(func(_i):
			_update_filter_button()
			_refresh_feed())
	_filters.add_child(UiKit.field("Person", _member))
	_filters.add_child(UiKit.field("Category", _category))
	_filters.add_child(UiKit.field("Month", _month))
	var clear := UiKit.link_button("Clear filters")
	clear.pressed.connect(_clear_filters)
	_filters.add_child(clear)
	body.add_child(_filters)
	_count = UiKit.line("", 14)
	body.add_child(_count)
	_feed = VBoxContainer.new()
	_feed.add_theme_constant_override("separation", 12)
	body.add_child(_feed)
	refresh()


func action() -> Dictionary:
	return {"text": "Settings", "fn": func(): nav.push(GroupSettingsScreen.make(scope))}


func refresh() -> void:
	if not app.is_signed_in():
		return
	var g := ledger().group(scope)
	if g.is_empty() or Merge.value(g, "deleted"):
		nav.pop_to_root.call_deferred()  # deleted, or you were removed / left
		return
	title = str(Merge.value(g, "name"))
	rebuild(_dyn, _fill)
	_fill_filter_options()
	_refresh_feed()


## The filter drop-downs, from the group's current members/categories/months
## (keeping what's selected).
func _fill_filter_options() -> void:
	var l := ledger()
	var people := [["", "Anyone"]]
	for m in l.members(scope, true):
		people.append([m.id, l.who(scope, m.id)])
	var cats := [["", "All categories"], ["payments", "Payments only"]]
	for c in UiKit.CATEGORIES:
		cats.append([c, c])
	var months := [["", "Any time"]]
	for m in l.feed_months(scope):
		months.append([m, UiKit.month_name(m)])
	_set_options(_member, people)
	_set_options(_category, cats)
	_set_options(_month, months)


static func _set_options(o: OptionButton, items: Array) -> void:
	var keep: Variant = UiKit.selected_meta(o) if o.item_count > 0 else ""
	o.clear()
	for i in items.size():
		o.add_item(str(items[i][1]), i)
		o.set_item_metadata(i, items[i][0])
		if items[i][0] == keep:
			o.select(i)
	if o.selected < 0:
		o.select(0)


func _filter() -> Dictionary:
	return {"text": _search.text, "member": str(UiKit.selected_meta(_member)),
		"category": str(UiKit.selected_meta(_category)), "month": str(UiKit.selected_meta(_month))}


func _filters_active() -> bool:
	return _member.selected > 0 or _category.selected > 0 or _month.selected > 0


func _update_filter_button() -> void:
	_filter_toggle.text = "Filter •" if _filters_active() else "Filter"


func _clear_filters() -> void:
	_search.text = ""
	for o in [_member, _category, _month]:
		o.select(0)
	_update_filter_button()
	_refresh_feed()


func _refresh_feed() -> void:
	if not app.is_signed_in() or _feed == null:
		return
	var l := ledger()
	var all := l.feed(scope)
	var shown := l.filter_feed(scope, _filter())
	var filtering := _search.text.strip_edges() != "" or _filters_active()
	_count.visible = filtering
	_count.text = "Showing %d of %d" % [shown.size(), all.size()]
	rebuild(_feed, func(c: Container):
		if all.is_empty():
			c.add_child(UiKit.label("No expenses yet. Tap \"Add expense\" to add the first one.", 16, UiKit.MUTED))
		elif shown.is_empty():
			c.add_child(UiKit.label("Nothing matches. Try other words or clear the filters.", 16, UiKit.MUTED))
		for item in shown:
			c.add_child(_expense_card(item.row) if item.kind == "expense" else _settlement_card(item.row)))


func _fill(c: Container) -> void:
	var l := ledger()
	var mine := l.my_member_id(scope)
	var net := l.my_net(scope)

	var pos := UiKit.panel(16)
	var pos_col := VBoxContainer.new()
	pos.add_child(pos_col)
	if net.is_empty():
		pos_col.add_child(UiKit.label("You're all settled up.", 20))
	else:
		var curs := net.keys()
		curs.sort()
		for cur in curs:
			var v: int = net[cur]
			pos_col.add_child(UiKit.label(("You're owed " if v > 0 else "You owe ") + Money.format(absi(v), cur), 20, UiKit.OWED if v > 0 else UiKit.OWE))
		var approx := UiKit.approx_text(l.approx_total(net))
		if approx != "":
			pos_col.add_child(UiKit.label(approx, 14, UiKit.MUTED))
	c.add_child(pos)

	var add := UiKit.expand(UiKit.button("Add expense", true))
	add.pressed.connect(func(): nav.push(ExpenseEditScreen.make(scope)))
	var settle := UiKit.expand(UiKit.button("Settle up"))
	settle.pressed.connect(func(): nav.push(SettleScreen.make(scope)))
	c.add_child(UiKit.hrow([add, settle]))

	var bal := l.balances(scope)
	var suggested: Array = bal.suggested
	if not suggested.is_empty():
		c.add_child(UiKit.section("Suggested payments (simplified)" if bal.simplify else "Who owes whom"))
		for t in suggested:
			var from_name := l.who(scope, t.from)
			var to_name := UiKit.obj(l.who(scope, t.to))
			var color := UiKit.OWE if t.from == mine else (UiKit.OWED if t.to == mine else UiKit.TEXT)
			var card := UiKit.card_button(56)
			var mine_involved: bool = t.from == mine or t.to == mine
			UiKit.card_row(card, "%s %s %s" % [from_name, "owe" if from_name == "You" else "owes", to_name],
				"Tap to record this payment" if mine_involved else "", Money.format(t.amount, t.currency), color)
			var payment: Dictionary = t
			card.pressed.connect(func(): nav.push(SettleScreen.make(scope, payment)))
			c.add_child(card)
			if t.to == mine and t.from != mine and Merge.value(l.store.get_row(t.from), "user_id") != null:  # (someone who hasn't joined can't be reached)
				var remind := UiKit.link_button("Remind %s" % from_name)
				remind.alignment = HORIZONTAL_ALIGNMENT_RIGHT
				remind.pressed.connect(func(): send_reminder(scope, str(payment.from)))
				c.add_child(remind)

	var rules := l.recurring(scope)
	if not rules.is_empty():
		c.add_child(UiKit.section("Repeating"))
		for rule in rules:
			var rfin: Dictionary = Merge.value(rule, "fin")
			var every := str(Merge.value(rule, "every"))
			var next := Recurrence.next_after(str(Merge.value(rule, "start")), every, Schema.today())
			var rname := str(Merge.value(rule, "description"))
			var card := UiKit.card_button(64)
			UiKit.card_row(card, rname, "Every %s · next on %s" % [every, UiKit.short_date(next)], Money.format(rfin.amount, rfin.currency), UiKit.TEXT)
			var rid: String = rule.id
			if l.can_change(rule):
				card.pressed.connect(func(): nav.push(ExpenseEditScreen.make_rule(scope, rid)))
			else:
				var by := l.who(scope, l.author_of(rule))
				card.pressed.connect(func(): alert(rname, "%s set this up to repeat. Only they can change it or stop it." % by))
			c.add_child(card)

	var people := UiKit.expand(UiKit.button("People (%d)" % l.members(scope).size()))
	people.pressed.connect(func(): nav.push(MembersScreen.make(scope)))
	var activity := UiKit.expand(UiKit.button("Activity"))
	activity.pressed.connect(func(): nav.push(ActivityScreen.make(scope)))
	c.add_child(UiKit.hrow([people, activity]))


func _expense_card(e: Dictionary) -> Button:
	var l := ledger()
	var fin: Dictionary = Merge.value(e, "fin")
	var paid := ""
	if fin.payers.size() == 1:
		paid = "%s paid %s" % [l.who(scope, fin.payers[0].m), Money.format(fin.amount, fin.currency)]
	else:
		paid = "%d people paid %s" % [fin.payers.size(), Money.format(fin.amount, fin.currency)]
	var sub := UiKit.short_date(str(Merge.value(e, "date"))) + " · " + paid
	if Merge.value(e, "receipt") != null:
		sub += " · receipt"
	if Merge.value(e, "recurring") != null:
		sub += " · repeats"
	if e.get("pending", false):
		sub += " · not synced yet"
	var share := l.my_share(e)
	var value := "not involved"
	var color := UiKit.MUTED
	if share > 0:
		value = "you lent " + Money.format(share, fin.currency)
		color = UiKit.OWED
	elif share < 0:
		value = "you borrowed " + Money.format(-share, fin.currency)
		color = UiKit.OWE
	var card := UiKit.card_button(72)
	UiKit.card_row(card, str(Merge.value(e, "description")), sub, value, color)
	var id: String = e.id
	card.pressed.connect(func(): nav.push(ExpenseScreen.make(id)))
	return card


func _settlement_card(s: Dictionary) -> Button:
	var l := ledger()
	var fin: Dictionary = Merge.value(s, "fin")
	var text := "%s paid %s" % [l.who(scope, fin.from), UiKit.obj(l.who(scope, fin.to))]
	var sub := UiKit.short_date(str(Merge.value(s, "date"))) + " · payment"
	if str(Merge.value(s, "notes")) != "":
		sub += " · " + str(Merge.value(s, "notes"))
	if s.get("pending", false):
		sub += " · not synced yet"
	var card := UiKit.card_button(64)
	UiKit.card_row(card, text, sub, Money.format(fin.amount, fin.currency), UiKit.TEXT)
	var id: String = s.id
	var about := "%s\n%s on %s." % [text, Money.format(fin.amount, fin.currency), UiKit.short_date(str(Merge.value(s, "date")))]
	var author := l.author_of(s)
	if author != "":
		var by := l.who(scope, author)
		about += "\nRecorded by %s." % ("you" if by == "You" else by)
	if l.can_change(s):
		card.pressed.connect(func():
			confirm("Payment", about + "\n\nDelete this payment?", "Delete", func():
				ledger().delete_settlement(id)
				react("sad")))
	else:
		card.pressed.connect(func(): alert("Payment", about + " Only they can delete it."))
	return card

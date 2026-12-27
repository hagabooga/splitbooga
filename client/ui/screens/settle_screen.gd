class_name SettleScreen
extends Screen
## Record a payment between two members ("Bob paid Alice €30").

var scope := ""
var prefill := {}   # optional {"from", "to", "amount", "currency"}
var _members: Array = []
var _from: OptionButton
var _to: OptionButton
var _amount: LineEdit
var _currency: OptionButton
var _date: LineEdit
var _notes: LineEdit


static func make(p_scope: String, p_prefill: Dictionary = {}) -> SettleScreen:
	var s := SettleScreen.new()
	s.scope = p_scope
	s.prefill = p_prefill
	return s


func is_form() -> bool:
	return true


func build() -> void:
	title = "Settle up"
	var l := ledger()
	_members = l.members(scope)
	var mine := l.my_member_id(scope)
	var p := prefill
	if p.is_empty():
		# Default: the biggest suggested payment that involves you.
		for t in l.balances(scope).suggested:
			if t.from == mine or t.to == mine:
				p = t
				break
	var names := []
	for m in _members:
		names.append(l.who(scope, m.id))
	var from_id: String = p.get("from", mine)
	var to_id: String = p.get("to", "")
	if to_id == "":
		for m in _members:
			if m.id != from_id:
				to_id = m.id
				break
	_from = UiKit.option(names, _index(from_id))
	_to = UiKit.option(names, _index(to_id))
	body.add_child(UiKit.field("Who paid", _from))
	body.add_child(UiKit.field("Who received it", _to))
	var cur: String = p.get("currency", str(Merge.value(l.group(scope), "default_currency")))
	_amount = UiKit.amount_edit("0.00", Money.to_input_text(p.amount, cur) if p.has("amount") else "")
	_currency = UiKit.currency_option(cur)
	_currency.custom_minimum_size.x = 130
	body.add_child(UiKit.field("Amount", UiKit.hrow([UiKit.expand(_amount), _currency])))
	_add_other_currency()
	_date = UiKit.line_edit("YYYY-MM-DD", Schema.today())
	body.add_child(UiKit.field("Date", _date))
	_notes = UiKit.line_edit("Optional, e.g. bank transfer")
	body.add_child(UiKit.field("Note", _notes))
	body.add_child(UiKit.label("This only records the payment. Money moves outside the app (cash, bank transfer…).", 14, UiKit.MUTED))
	body.add_child(error_slot())
	var save := UiKit.button("Record payment", true)
	save.pressed.connect(_save)
	body.add_child(save)


## "Paid in another currency": the debt is in one currency, the money moved
## in another. The payment is still recorded in the debt's currency (so the
## balance goes to zero), converted at today's rate; the note keeps what was
## actually paid.
func _add_other_currency() -> void:
	var toggle := CheckButton.new()
	toggle.text = "Paid in another currency"
	toggle.custom_minimum_size.y = 48
	body.add_child(toggle)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 6)
	box.visible = false
	body.add_child(box)
	toggle.toggled.connect(func(on): box.visible = on)
	var fx: Dictionary = ledger().fx
	if fx.is_empty():
		box.add_child(UiKit.label("Exchange rates aren't on this device yet. Connect once and try again.", 14, UiKit.MUTED))
		return
	var paid := UiKit.amount_edit("0.00")
	var paid_cur := UiKit.currency_option(ledger().home_currency())
	paid_cur.custom_minimum_size.x = 130
	box.add_child(UiKit.field("What was actually paid", UiKit.hrow([UiKit.expand(paid), paid_cur])))
	var info := UiKit.label("", 14, UiKit.MUTED)
	box.add_child(info)
	var update := func(_changed: Variant):  # (the text, or the picked index)
		var from := str(UiKit.selected_meta(paid_cur))
		var to := str(UiKit.selected_meta(_currency))
		var minor := Money.parse(paid.text, from)
		if minor <= 0:
			info.text = ""
			return
		var converted: Variant = Fx.exchange(minor, from, to, fx)
		if converted == null:
			info.text = "No exchange rate for %s or %s." % [from, to]
			return
		_amount.text = Money.to_input_text(int(converted), to)
		var shown := Money.format(minor, from)
		info.text = "= %s at the rates of %s." % [Money.format(int(converted), to), UiKit.short_date(str(fx.get("date", "")))]
		if from != to:
			_notes.text = "Paid %s" % shown
	UiKit.on_text_change(paid, update)
	paid_cur.item_selected.connect(update)
	_currency.item_selected.connect(update)


func _index(member_id: String) -> int:
	for i in _members.size():
		if _members[i].id == member_id:
			return i
	return 0


func _save() -> void:
	if _members.size() < 2:
		show_error("Add someone to the group first.")
		return
	var from_id: String = _members[_from.selected].id
	var to_id: String = _members[_to.selected].id
	if from_id == to_id:
		show_error("Pick two different people.")
		return
	var cur := str(UiKit.selected_meta(_currency))
	var amount := Money.parse(_amount.text, cur)
	if amount <= 0:
		show_error("Enter the amount.")
		return
	var date := _date.text.strip_edges()
	if not Schema.is_valid_date(date):
		show_error("Use the date format YYYY-MM-DD.")
		return
	var r := ledger().add_settlement(scope, from_id, to_id, amount, cur, date, _notes.text.strip_edges())
	if r.ok:
		react("cheeks")
		nav.pop()
	else:
		show_error(friendly(r.error))

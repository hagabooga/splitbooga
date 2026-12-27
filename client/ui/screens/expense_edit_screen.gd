class_name ExpenseEditScreen
extends Screen
## Add or edit an expense: amount + currency, who paid (one or several
## people), how it's split (equally / exact amounts / percentages / shares),
## date, category, notes and an optional receipt photo. A live summary shows
## each person's share or what doesn't add up yet.

const METHODS := ["equal", "exact", "percent", "shares"]
const METHOD_LABELS := ["Split equally", "Exact amounts", "Percentages", "Shares"]

var scope := ""
var expense_id := ""   # "" = new expense
var rule_id := ""      # editing a repeating expense's rule instead (see make_rule)

var _members: Array = []
var _desc: LineEdit
var _amount: LineEdit
var _currency: OptionButton
var _date: LineEdit
var _repeat: OptionButton   # new expenses only
var _category: OptionButton
var _payer: OptionButton
var _payer_box: VBoxContainer
var _payer_edits := {}      # member_id -> LineEdit
var _method: OptionButton
var _split_box: VBoxContainer
var _split_inputs := {}     # member_id -> CheckBox | LineEdit
var _summary: Label
var _notes: TextEdit
var _receipt: Variant = null
var _receipt_box: VBoxContainer
var _thumb: Button      # the photo shown here
var _photo: Image            # ...as stored (shown turned as _receipt says)
var _photo_sha := ""
var _picker: ImagePicker
var _orig: Dictionary = {}  # the row being edited


static func make(p_scope: String, p_expense_id: String = "") -> ExpenseEditScreen:
	var s := ExpenseEditScreen.new()
	s.scope = p_scope
	s.expense_id = p_expense_id
	return s


## Edits a repeating expense: its money, split, description, category and
## notes, for the ones still to come (start date and interval stay).
static func make_rule(p_scope: String, p_rule_id: String) -> ExpenseEditScreen:
	var s := ExpenseEditScreen.new()
	s.scope = p_scope
	s.rule_id = p_rule_id
	return s


func is_form() -> bool:
	return true


func build() -> void:
	var l := ledger()
	var editing := expense_id if expense_id != "" else rule_id
	_orig = app.store.get_row(editing) if editing != "" else {}
	var fin: Variant = Merge.value(_orig, "fin") if not _orig.is_empty() else null
	var g := l.group(scope)
	title = "Edit repeating expense" if rule_id != "" else ("Edit expense" if expense_id != "" else "Add expense")
	if rule_id != "":
		body.add_child(UiKit.label("Changes apply to the ones still to come; those already added stay as they are.", 14, UiKit.MUTED))
	_members = l.members_for_edit(scope, fin)
	var mine := l.my_member_id(scope)
	var cur: String = fin.currency if fin else str(Merge.value(g, "default_currency"))

	_desc = UiKit.line_edit("What was it? e.g. Dinner, Taxi", str(Merge.value(_orig, "description")) if not _orig.is_empty() else "")
	body.add_child(UiKit.field("Description", _desc))

	_amount = UiKit.amount_edit("0.00", Money.to_input_text(fin.amount, cur) if fin else "")
	_currency = UiKit.currency_option(cur)
	_currency.custom_minimum_size.x = 130
	body.add_child(UiKit.field("Amount", UiKit.hrow([UiKit.expand(_amount), _currency])))

	_date = UiKit.line_edit("YYYY-MM-DD", str(Merge.value(_orig, "date")) if not _orig.is_empty() else Schema.today())
	var cat := str(Merge.value(_orig, "category")) if not _orig.is_empty() else ""
	_category = UiKit.option(UiKit.CATEGORIES, maxi(0, UiKit.CATEGORIES.find(cat)))
	if rule_id != "":
		# The schedule can't change (stop it and add a new one for that).
		body.add_child(UiKit.label("Repeats every %s, from %s." % [Merge.value(_orig, "every"), UiKit.short_date(str(Merge.value(_orig, "start")))], 16))
		_date.visible = false
		body.add_child(_date)
		body.add_child(UiKit.field("Category", _category))
	else:
		body.add_child(UiKit.hrow([UiKit.expand(UiKit.field("Date", _date)), UiKit.expand(UiKit.field("Category", _category))]))
	if expense_id == "" and rule_id == "":
		_repeat = UiKit.option(["Doesn't repeat", "Every week", "Every month", "Every year"], 0)
		body.add_child(UiKit.field("Repeat (added again automatically from the date above)", _repeat))

	# ---- who paid
	_payer = OptionButton.new()
	_payer.custom_minimum_size.y = 48
	for i in _members.size():
		_payer.add_item(_name(_members[i].id), i)
	_payer.add_item("Several people…", _members.size())
	_payer_box = VBoxContainer.new()
	_payer_box.add_theme_constant_override("separation", 6)
	for m in _members:
		var e := UiKit.amount_edit("0.00")
		e.custom_minimum_size.x = 140
		UiKit.on_text_change(e, func(_t): _update_summary())
		_payer_edits[m.id] = e
		_payer_box.add_child(UiKit.hrow([UiKit.expand(UiKit.line(_name(m.id), 17, UiKit.TEXT)), e]))
	var payer_idx := _index_of(mine)
	if fin:
		if fin.payers.size() == 1:
			payer_idx = _index_of(fin.payers[0].m)
		else:
			payer_idx = _members.size()
			for p in fin.payers:
				if _payer_edits.has(p.m):
					_payer_edits[p.m].text = Money.to_input_text(p.a, cur)
	_payer.select(maxi(0, payer_idx))
	_payer_box.visible = _payer.selected == _members.size()
	body.add_child(UiKit.field("Paid by", _payer))
	body.add_child(_payer_box)

	# ---- split
	var method_idx := METHODS.find(fin.split.method) if fin else 0
	_method = UiKit.option(METHOD_LABELS, method_idx)
	body.add_child(UiKit.field("Split", _method))
	_split_box = VBoxContainer.new()
	_split_box.add_theme_constant_override("separation", 6)
	body.add_child(_split_box)
	_build_split(fin.split if fin else {})
	_summary = UiKit.label("", 15, UiKit.MUTED)
	body.add_child(_summary)

	_notes = TextEdit.new()
	_notes.custom_minimum_size.y = 80
	_notes.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
	_notes.placeholder_text = "Optional"
	_notes.text = str(Merge.value(_orig, "notes")) if not _orig.is_empty() else ""
	body.add_child(UiKit.field("Notes", _notes))

	_receipt = Merge.value(_orig, "receipt") if not _orig.is_empty() and rule_id == "" else null
	_receipt_box = VBoxContainer.new()
	_picker = ImagePicker.new()
	add_child(_picker)
	_picker.picked.connect(_on_photo)
	if rule_id == "":  # photos belong to one expense, not to a repeating rule
		body.add_child(UiKit.section("Receipt"))
		body.add_child(_receipt_box)
		_fill_receipt()

	body.add_child(error_slot())
	var save := UiKit.button("Save", true)
	save.pressed.connect(_save)
	body.add_child(save)
	if rule_id != "":
		var stop := UiKit.danger_button("Stop repeating")
		stop.pressed.connect(func():
			confirm("Stop repeating", "Stop adding \"%s\"? The ones already added stay." % Merge.value(_orig, "description"), "Stop repeating", func():
				ledger().stop_recurring(rule_id)
				react("nod")
				nav.pop()))
		body.add_child(stop)

	UiKit.on_text_change(_amount, func(_t): _update_summary())
	_currency.item_selected.connect(func(_i): _update_summary())
	_payer.item_selected.connect(func(i):
		_payer_box.visible = i == _members.size()
		_update_summary())
	_method.item_selected.connect(func(_i):
		_build_split({})
		_update_summary())
	_update_summary()
	if expense_id == "":
		_desc.grab_focus.call_deferred()


func _name(member_id: String) -> String:
	var n := ledger().who(scope, member_id)
	var row := app.store.get_row(member_id)
	if not row.is_empty() and Merge.value(row, "removed"):
		n += " (left)"
	return n


func _index_of(member_id: String) -> int:
	for i in _members.size():
		if _members[i].id == member_id:
			return i
	return 0


# ================================================================ split rows

func _method_name() -> String:
	return METHODS[maxi(0, _method.selected)]


## Rebuilds the per-person rows for the current method, pre-filled from
## `split` when it uses that method.
func _build_split(split: Dictionary) -> void:
	clear(_split_box)
	_split_inputs.clear()
	var method := _method_name()
	var given := {}
	if split.get("method") == method:
		for p in split.parts:
			given[p.m] = p.v
	var cur := str(UiKit.selected_meta(_currency))
	for m in _members:
		var removed: bool = Merge.value(m, "removed")
		if removed and not given.has(m.id):
			continue  # people who left can't be added to new splits
		match method:
			"equal":
				var cb := CheckBox.new()
				cb.text = _name(m.id)
				cb.custom_minimum_size.y = 44
				cb.button_pressed = given.has(m.id) if not split.is_empty() else true
				cb.toggled.connect(func(_on): _update_summary())
				_split_inputs[m.id] = cb
				_split_box.add_child(cb)
			_:
				var e := UiKit.amount_edit("0" if method != "exact" else "0.00")
				e.custom_minimum_size.x = 120
				if given.has(m.id):
					match method:
						"exact":
							e.text = Money.to_input_text(given[m.id], cur)
						"percent":
							e.text = Money.to_input_text(given[m.id], "USD").trim_suffix(".00")
						"shares":
							e.text = str(given[m.id])
				elif method == "shares":
					e.text = "1"
				UiKit.on_text_change(e, func(_t): _update_summary())
				_split_inputs[m.id] = e
				var unit: String = {"exact": "", "percent": "%", "shares": "shares"}[method]
				var row := UiKit.hrow([UiKit.expand(UiKit.line(_name(m.id), 17, UiKit.TEXT)), e, UiKit.tag(unit, 15, UiKit.MUTED)])
				_split_box.add_child(row)


## Reads the form. Returns {"ok": true, "amount", "currency", "payers",
## "split", "owed"} or {"ok": false, "error": human message}.
func _collect() -> Dictionary:
	var cur := str(UiKit.selected_meta(_currency))
	var amount := Money.parse(_amount.text, cur)
	if amount <= 0:
		return _bad("Enter the amount.")
	var payers := []
	if _payer.selected == _members.size():
		var paid := 0
		for mid in _payer_edits:
			var t: String = _payer_edits[mid].text.strip_edges()
			if t == "":
				continue
			var v := Money.parse(t, cur)
			if v < 0:
				return _bad("Check the paid amounts.")
			if v > 0:
				payers.append({"m": mid, "a": v})
				paid += v
		if paid != amount:
			return _bad("Paid amounts add up to %s of %s." % [Money.format(paid, cur), Money.format(amount, cur)])
	else:
		payers = [{"m": _members[_payer.selected].id, "a": amount}]

	var method := _method_name()
	var parts := []
	var total := 0
	for mid in _split_inputs:
		var input: Control = _split_inputs[mid]
		if method == "equal":
			if (input as CheckBox).button_pressed:
				parts.append({"m": mid, "v": 1})
			continue
		var t: String = (input as LineEdit).text.strip_edges()
		var v := 0
		if t != "":
			match method:
				"exact":
					v = Money.parse(t, cur)
				"percent":
					v = Money.parse(t, "USD")  # 2 decimals -> basis points
				"shares":
					v = t.to_int() if t.is_valid_int() else -1
		if v < 0:
			return _bad("Check the numbers in the split.")
		if v > 0:
			parts.append({"m": mid, "v": v})
			total += v
	if parts.is_empty():
		return _bad("Choose who shares this expense.")
	match method:
		"exact":
			if total != amount:
				var diff := amount - total
				return _bad("Amounts add up to %s of %s (%s %s)." % [Money.format(total, cur), Money.format(amount, cur),
					Money.format(absi(diff), cur), "left" if diff > 0 else "too much"])
		"percent":
			if total != 10000:
				return _bad("Percentages add up to %s%% (should be 100%%)." % Money.to_input_text(total, "USD"))
	var split := {"method": method, "parts": parts}
	var res := SplitCalc.compute(amount, split)
	if not res.ok:
		return _bad("This split doesn't work (%s)." % res.error)
	return {"ok": true, "amount": amount, "currency": cur, "payers": payers, "split": split, "owed": res.owed}


static func _bad(msg: String) -> Dictionary:
	return {"ok": false, "error": msg}


func _update_summary() -> void:
	var c := _collect()
	if not c.ok:
		_summary.text = c.error
		_summary.add_theme_color_override("font_color", UiKit.OWE)
		return
	_summary.add_theme_color_override("font_color", UiKit.MUTED)
	var owed: Array = c.owed
	var same := true
	for o in owed:
		if o.a != owed[0].a:
			same = false
	if same and owed.size() > 1:
		_summary.text = "%s each (%d people)" % [Money.format(owed[0].a, c.currency), owed.size()]
	else:
		var parts := []
		for o in owed:
			parts.append("%s %s" % [ledger().who(scope, o.m), Money.format(o.a, c.currency)])
		_summary.text = "Shares: " + ", ".join(parts)


# ================================================================ receipt

func _fill_receipt() -> void:
	clear(_receipt_box)
	_thumb = null
	if _receipt is Dictionary:
		var sha: String = _receipt.sha256
		# The viewer turns it too; the turn comes back here when it closes
		# (and is saved with the expense, like everything else on this screen).
		var photo := ImageViewerScreen.photo_button(nav, 180, func():
			return ImageViewerScreen.make(sha, Receipts.turns_of(_receipt), _turn_to))
		photo.name = "Receipt"
		_receipt_box.add_child(photo)
		_thumb = photo
		var turn := UiKit.button("Turn photo")
		turn.name = "TurnPhoto"
		turn.tooltip_text = "A quarter turn clockwise"
		turn.pressed.connect(func(): _turn_to(Receipts.turns_of(_receipt) + 1))
		var rm := UiKit.link_button("Remove photo", UiKit.DANGER)
		rm.pressed.connect(func():
			_receipt = null
			_fill_receipt())
		_receipt_box.add_child(UiKit.hrow([UiKit.expand(turn), rm]))
		if _photo == null or _photo_sha != sha:
			var bytes: PackedByteArray = await app.blobs.fetch(sha)
			if not is_instance_valid(photo) or not (_receipt is Dictionary) or _receipt.sha256 != sha:
				return
			_photo = Receipts.decode(bytes) if not bytes.is_empty() else null
			_photo_sha = sha if _photo else ""
			if _photo == null:
				ImageViewerScreen.show_photo(photo, null)
				_receipt_box.add_child(UiKit.label("The photo isn't available yet: it's still uploading from the other device, or you're offline.", 14, UiKit.MUTED))
				return
		_show_thumb()
	elif ImagePicker.is_supported():
		var attach := UiKit.button("Attach receipt photo")
		attach.pressed.connect(func(): _picker.pick())
		_receipt_box.add_child(attach)
	else:
		_receipt_box.add_child(UiKit.label("Attaching photos isn't available on this device yet.", 15, UiKit.MUTED))


func _on_photo(bytes: PackedByteArray) -> void:
	# Making it ready takes a moment on a phone: say so first.
	clear(_receipt_box)
	var wait := Control.new()
	wait.custom_minimum_size.y = 180
	Spinner.over(wait, UiKit.ACCENT)
	_receipt_box.add_child(wait)
	for i in 2:
		await get_tree().process_frame
	if not is_instance_valid(wait) or not is_inside_tree():
		return  # the screen was closed meanwhile
	var r := app.add_receipt_photo(bytes)
	if not r.ok:
		show_error("That photo couldn't be used (%s)." % r.error)
		_fill_receipt()
		return
	_receipt = r.receipt
	_fill_receipt()


## Shows the photo turned `turns` quarter turns from how it's stored (kept
## when the expense is saved).
func _turn_to(turns: int) -> void:
	if not (_receipt is Dictionary):
		return
	_receipt = Receipts.with_turns(_receipt, turns)
	_show_thumb()


func _show_thumb() -> void:
	if _thumb and is_instance_valid(_thumb) and _photo and _receipt is Dictionary:
		ImageViewerScreen.show_photo(_thumb, ImageTexture.create_from_image(Receipts.turned(_photo.duplicate() as Image, Receipts.turns_of(_receipt))))


# ================================================================ save

func _save() -> void:
	var c := _collect()
	if not c.ok:
		show_error(c.error)
		return
	var desc := _desc.text.strip_edges()
	if desc == "":
		show_error("Add a description.")
		return
	if rule_id != "":
		_save_rule(c, desc)
		return
	var date := _date.text.strip_edges()
	if not Schema.is_valid_date(date):
		show_error("Use the date format YYYY-MM-DD.")
		return
	var data := {
		"description": desc, "date": date, "category": UiKit.CATEGORIES[maxi(0, _category.selected)],
		"notes": _notes.text.strip_edges(), "receipt": _receipt,
		"amount": c.amount, "currency": c.currency, "payers": c.payers, "split": c.split,
	}
	var r: Dictionary
	if expense_id == "":
		if _repeat and _repeat.selected > 0:
			data["repeat"] = Recurrence.EVERY[_repeat.selected - 1]
		r = ledger().add_expense(scope, data)
	else:
		# Only send what changed, so concurrent edits of other fields survive.
		var changes := {}
		for k in ["description", "date", "category", "notes", "receipt"]:
			if Protocol.canonical(data[k]) != Protocol.canonical(Merge.value(_orig, k)):
				changes[k] = data[k]
		var new_fin := SplitCalc.build_fin(c.amount, c.currency, c.payers, c.split)
		if Protocol.canonical(new_fin) != Protocol.canonical(Merge.value(_orig, "fin")):
			for k in ["amount", "currency", "payers", "split"]:
				changes[k] = data[k]
		if changes.is_empty():
			nav.pop()
			return
		r = ledger().update_expense(expense_id, changes)
	if r.ok:
		react("cheer" if expense_id == "" else "nod")
		nav.pop()
	else:
		show_error(friendly(r.error))


func _save_rule(c: Dictionary, desc: String) -> void:
	var changes := {}
	var data := {"description": desc, "category": UiKit.CATEGORIES[maxi(0, _category.selected)], "notes": _notes.text.strip_edges()}
	for k in data:
		if data[k] != Merge.value(_orig, k):
			changes[k] = data[k]
	var new_fin := SplitCalc.build_fin(c.amount, c.currency, c.payers, c.split)
	if Protocol.canonical(new_fin) != Protocol.canonical(Merge.value(_orig, "fin")):
		changes["fin"] = new_fin
	if changes.is_empty():
		nav.pop()
		return
	var r := ledger().update_recurring(rule_id, changes)
	if r.ok:
		react("nod")
		nav.pop()
	else:
		show_error(friendly(r.error))

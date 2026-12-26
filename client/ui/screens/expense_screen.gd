class_name ExpenseScreen
extends Screen
## One expense: who paid, who owes what, receipt photo and comments.

const METHOD_TEXT := {"equal": "split equally", "exact": "split by exact amounts", "percent": "split by percentages", "shares": "split by shares"}
const TAP_HINT := "Tap the photo to see it full screen, zoom in or turn it."

var expense_id := ""
var _dyn: VBoxContainer
var _comment: LineEdit
var _textures := {}  # sha256 -> Texture2D (avoid re-decoding on every refresh)


static func make(p_id: String) -> ExpenseScreen:
	var s := ExpenseScreen.new()
	s.expense_id = p_id
	return s


func build() -> void:
	_dyn = VBoxContainer.new()
	_dyn.add_theme_constant_override("separation", 10)
	body.add_child(_dyn)
	_comment = UiKit.line_edit("Add a comment")
	var send := UiKit.button("Send", true)
	send.custom_minimum_size.x = 96
	send.pressed.connect(_send)
	_comment.text_submitted.connect(func(_t): _send())
	body.add_child(UiKit.hrow([UiKit.expand(_comment), send]))
	body.add_child(error_slot())
	refresh()


func action() -> Dictionary:
	var row := app.store.get_row(expense_id) if app.is_signed_in() else {}
	if row.is_empty() or Merge.value(row, "deleted") or not ledger().can_change(row):
		return {}  # only whoever added it edits it
	return {"text": "Edit", "fn": func(): nav.push(ExpenseEditScreen.make(row.scope, expense_id))}


func refresh() -> void:
	if not app.is_signed_in():
		return
	var row := app.store.get_row(expense_id)
	if row.is_empty():
		nav.pop.call_deferred()
		return
	title = str(Merge.value(row, "description"))
	rebuild(_dyn, _fill)


func _fill(c: Container) -> void:
	var l := ledger()
	var row := app.store.get_row(expense_id)
	var scope: String = row.scope
	var fin: Dictionary = Merge.value(row, "fin")
	var deleted: bool = Merge.value(row, "deleted")
	var mine_to_change := l.can_change(row)
	var author := l.author_of(row)

	# In full here: the top bar only has room for the start of a long one.
	c.add_child(UiKit.label(str(Merge.value(row, "description")), 22))
	c.add_child(UiKit.label(Money.format(fin.amount, fin.currency), 32))
	var meta := UiKit.short_date(str(Merge.value(row, "date")))
	if str(Merge.value(row, "category")) != "":
		meta += " · " + str(Merge.value(row, "category"))
	meta += " · " + str(METHOD_TEXT.get(fin.split.method, ""))
	c.add_child(UiKit.line(meta, 15))
	if author != "":
		var by := l.who(scope, author)
		var added := "Added by you" if by == "You" else "Added by %s" % by
		if not mine_to_change:
			added += ". Only they can edit or delete it."
		c.add_child(UiKit.line(added, 14))
	if row.get("pending", false):
		c.add_child(UiKit.line("Not synced yet", 14, UiKit.OWE))

	if deleted:
		var banner := UiKit.panel()
		var col := VBoxContainer.new()
		banner.add_child(col)
		col.add_child(UiKit.label("This expense was deleted. It no longer counts toward balances.", 16, UiKit.OWE))
		if mine_to_change:
			var restore := UiKit.button("Restore")
			restore.pressed.connect(func(): l.restore_expense(expense_id))
			col.add_child(restore)
		c.add_child(banner)

	var share := l.my_share(row)
	var share_text := "You're not involved."
	var share_color := UiKit.MUTED
	if share > 0:
		share_text = "You lent %s." % Money.format(share, fin.currency)
		share_color = UiKit.OWED
	elif share < 0:
		share_text = "You borrowed %s." % Money.format(-share, fin.currency)
		share_color = UiKit.OWE
	c.add_child(UiKit.label(share_text, 18, share_color))

	c.add_child(UiKit.section("Paid by"))
	for p in fin.payers:
		c.add_child(UiKit.line("%s paid %s" % [l.who(scope, p.m), Money.format(p.a, fin.currency)], 17, UiKit.TEXT))
	c.add_child(UiKit.section("Shares"))
	for o in fin.owed:
		var n := l.who(scope, o.m)
		c.add_child(UiKit.line("%s %s %s" % [n, "owe" if n == "You" else "owes", Money.format(o.a, fin.currency)], 17, UiKit.TEXT))

	if str(Merge.value(row, "notes")) != "":
		c.add_child(UiKit.section("Notes"))
		c.add_child(UiKit.label(str(Merge.value(row, "notes")), 16))

	var receipt: Variant = Merge.value(row, "receipt")
	if receipt is Dictionary:
		c.add_child(UiKit.section("Receipt"))
		var sha: String = receipt.sha256
		var turns := Receipts.turns_of(receipt)
		# Turning it in the viewer keeps it turned, for whoever may change the
		# expense; anyone else turns it just to look.
		var keep := Callable()
		var only_now := ""
		if deleted:
			only_now = "Turned just for now: this expense is deleted."
		elif mine_to_change:
			keep = func(t: int): _keep_turns(sha, t)
		else:
			only_now = "Turned just for now: only %s can save it turned." % l.who(scope, author)
		var photo := ImageViewerScreen.photo_button(nav, 260, func(): return ImageViewerScreen.make(sha, turns, keep, only_now))
		photo.name = "Receipt"
		c.add_child(photo)
		var note := UiKit.label("Loading photo…", 14, UiKit.MUTED)
		c.add_child(note)
		_load_receipt(sha, turns, photo, note)

	if not deleted and mine_to_change:
		var del := UiKit.link_button("Delete expense", UiKit.DANGER)
		del.pressed.connect(func():
			confirm("Delete expense", "Delete \"%s\"? It will stop counting toward balances for everyone." % Merge.value(row, "description"),
				"Delete", func():
					l.delete_expense(expense_id)
					react("sad")))
		c.add_child(del)

	var comments := l.comments(expense_id)
	c.add_child(UiKit.section("Comments (%d)" % comments.size()))
	var mine := l.my_member_id(scope)
	for cm in comments:
		var p := UiKit.panel(12)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 2)
		p.add_child(col)
		var head := "%s · %s" % [l.who(scope, str(Merge.value(cm, "author"))), UiKit.format_time(UiKit.uuid7_time(cm.id))]
		if cm.get("pending", false):
			head += " · not synced yet"
		col.add_child(UiKit.line(head, 14))
		col.add_child(UiKit.label(str(Merge.value(cm, "text")), 17))
		if Merge.value(cm, "author") == mine:
			var cid: String = cm.id
			var rm := UiKit.link_button("Delete", UiKit.DANGER)
			rm.size_flags_horizontal = SIZE_SHRINK_END
			rm.pressed.connect(func(): l.delete_comment(cid))
			col.add_child(rm)
		c.add_child(p)


func _load_receipt(sha: String, turns: int, photo: Button, note: Label) -> void:
	var key := "%s/%d" % [sha, turns]
	if _textures.has(key):
		ImageViewerScreen.show_photo(photo, _textures[key])
		note.text = TAP_HINT
		return
	var bytes: PackedByteArray = await app.blobs.fetch(sha)
	if not is_instance_valid(photo):
		return
	if bytes.is_empty():
		ImageViewerScreen.show_photo(photo, null)
		note.text = "The photo isn't available yet: it's still uploading from the other device, or you're offline."
		return
	var t := Receipts.texture(bytes, turns)
	_textures[key] = t
	ImageViewerScreen.show_photo(photo, t)
	note.text = TAP_HINT if t else "This photo can't be shown."


## The photo was turned in the viewer: keep it that way (one change, made when
## the viewer closes). Not if the photo was swapped for another meanwhile.
func _keep_turns(sha: String, turns: int) -> void:
	var row := app.store.get_row(expense_id) if app.is_signed_in() else {}
	var receipt: Variant = Merge.value(row, "receipt") if not row.is_empty() else null
	if not (receipt is Dictionary) or receipt.sha256 != sha or Receipts.turns_of(receipt) == turns:
		return
	var r := ledger().update_expense(expense_id, {"receipt": Receipts.with_turns(receipt, turns)})
	if not r.ok and nav and is_instance_valid(nav):
		nav.toast(friendly(r.error), 5.0, "pout")


func _send() -> void:
	var text := _comment.text.strip_edges()
	if text == "":
		return
	var r := ledger().add_comment(expense_id, text)
	if r.ok:
		_comment.text = ""
		show_error("")
	else:
		show_error(friendly(r.error))

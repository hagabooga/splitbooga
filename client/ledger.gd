class_name Ledger
extends RefCounted
## The app-facing API: every user action becomes one or more ops, which are
## validated with the shared Schema, written to the local store (visible
## immediately, works offline) and synced later by SyncEngine.
## Methods return {"ok": true, ...} or {"ok": false, "error": code}.

signal op_queued

var store: LocalStore
var hlc: HLC
var me: Dictionary  # {"id", "email", "display_name", "username"}; ClientApp keeps it current
var fx := {}        # exchange rates from the server (Fx), for "about … in total"


func _init(p_store: LocalStore, p_hlc: HLC, p_me: Dictionary) -> void:
	store = p_store
	hlc = p_hlc
	me = p_me


## Your name as others see it: your username.
func my_name() -> String:
	var u := str(me.get("username", ""))
	return u if u != "" else str(me.get("display_name", "me")).left(60)


# ================================================================ groups

## Creates a group with you as owner, plus `people` found by username:
## [{"id", "username"}] as returned by ClientApp.search_users().
func create_group(name: String, currency: String, people: Array = []) -> Dictionary:
	var gid := Uuid7.generate()
	var scope := Schema.group_scope(gid)
	var ops := [
		_op(scope, "group", gid, {"name": name.strip_edges(), "default_currency": currency, "simplify_debts": false, "deleted": false}),
		_op(scope, "member", Uuid7.generate(), {"display_name": my_name(), "user_id": me.id, "role": "owner", "removed": false}),
	]
	var seen := {str(me.id): true}
	for person in people:
		var set := _member_set(person)
		if set.is_empty():
			return _fail("bad_user")
		if seen.has(set.user_id):
			continue
		seen[set.user_id] = true
		ops.append(_op(scope, "member", Uuid7.generate(), set))
	var err := _queue_all(ops)
	if err != "":
		return _fail(err)
	return {"ok": true, "scope": scope, "group_id": gid}


func update_group(scope: String, changes: Dictionary) -> Dictionary:
	var allowed := ["name", "default_currency", "simplify_debts"]
	var set := {}
	for k in changes:
		if not allowed.has(k):
			return _fail("not_editable:" + str(k))
		set[k] = changes[k].strip_edges() if changes[k] is String and k == "name" else changes[k]
	return _result(_queue_all([_op(scope, "group", Schema.scope_id(scope), set)]))


## Deletes the group for everyone in it. Only its owner (creator) may, or
## anyone in it once the owner has left (the server checks the same).
func delete_group(scope: String) -> Dictionary:
	if not can_delete_group(scope):
		return _fail("owner_only")
	return _result(_queue_all([_op(scope, "group", Schema.scope_id(scope), {"deleted": true})]))


func can_delete_group(scope: String) -> bool:
	return owner_member_id(scope) in ["", my_member_id(scope)] and my_member_id(scope) != ""


## The group's owner (its creator) among the active members, or "" if they left.
func owner_member_id(scope: String) -> String:
	for m in members(scope):
		if Merge.value(m, "role") == "owner":
			return m.id
	return ""


func restore_group(scope: String) -> Dictionary:
	return _result(_queue_all([_op(scope, "group", Schema.scope_id(scope), {"deleted": false})]))


# ================================================================ members

## Adds someone found by username ({"id", "username"} from ClientApp.search_users()).
## Works offline once you have them; they see the group after the next sync.
## Someone who was removed earlier comes back as the same member (same history).
func add_member(scope: String, person: Dictionary) -> Dictionary:
	var set := _member_set(person)
	if set.is_empty():
		return _fail("bad_user")
	for m in members(scope, true):
		if Merge.value(m, "user_id") == set.user_id:
			if not Merge.value(m, "removed"):
				return _fail("already_in_group")
			var r := _result(_queue_all([_op(scope, "member", m.id, {"removed": false})]))
			r["member_id"] = m.id
			return r
	var mid := Uuid7.generate()
	var r := _result(_queue_all([_op(scope, "member", mid, set)]))
	r["member_id"] = mid
	return r


## True when this account is an active member of the group.
func has_member_user(scope: String, user_id: String) -> bool:
	for m in members(scope):
		if Merge.value(m, "user_id") == user_id:
			return true
	return false


## Removes a member (only when they are settled up in every currency).
func remove_member(scope: String, member_id: String) -> Dictionary:
	var net: Dictionary = balances(scope).net
	for cur in net:
		if int(net[cur].get(member_id, 0)) != 0:
			return _fail("has_balance")
	return _result(_queue_all([_op(scope, "member", member_id, {"removed": true})]))


## Removes yourself (only when settled up). You stop seeing the group after the next sync.
func leave_group(scope: String) -> Dictionary:
	var mine := my_member_id(scope)
	if mine == "":
		return _fail("not_a_member")
	return remove_member(scope, mine)


# ================================================================ expenses

## e: {"description", "amount" (minor units), "currency"?, "payers"? [{m,a}],
##     "split"? {method, parts}, "date"?, "category"?, "notes"?, "receipt"?}
## Defaults: group currency, you paid everything, equal split among all members.
func add_expense(scope: String, e: Dictionary) -> Dictionary:
	var g := group(scope)
	if g.is_empty():
		return _fail("unknown_group")
	var amount: int = e.get("amount", 0)
	var currency: String = e.get("currency", Merge.value(g, "default_currency"))
	var mine := my_member_id(scope)
	var payers: Array = e.get("payers", [{"m": mine, "a": amount}])
	var split: Dictionary = e.get("split", SplitCalc.equal_split(member_ids(scope)))
	var fin := SplitCalc.build_fin(amount, currency, payers, split)
	if fin.is_empty():
		return _fail(_fin_error(amount, currency, payers, split))
	if mine == "":
		return _fail("not_a_member")
	var set := {
		"fin": fin, "description": str(e.get("description", "")).strip_edges(),
		"date": e.get("date", Schema.today()), "category": e.get("category", ""),
		"notes": e.get("notes", ""), "receipt": e.get("receipt", null), "author": mine, "deleted": false,
	}
	var err := _check_members(scope, Schema.member_refs("expense", "fin", fin))
	if err != "":
		return _fail(err)
	var every := str(e.get("repeat", ""))
	if every != "":
		# A repeating expense: the rule, plus its first occurrence right away
		# (with the id the server would give it, so it is never added twice).
		if not Recurrence.EVERY.has(every):
			return _fail("bad_every")
		var rule_id := Uuid7.generate()
		var rule := {"fin": fin, "description": set.description, "category": set.category, "notes": set.notes,
			"every": every, "start": set.date, "author": mine, "deleted": false}
		var first := Recurrence.occurrence_id(rule_id, set.date)
		set["recurring"] = rule_id
		var rr := _result(_queue_all([_op(scope, "recurring", rule_id, rule), _op(scope, "expense", first, set)]))
		rr["id"] = first
		rr["recurring_id"] = rule_id
		return rr
	var id := Uuid7.generate()
	var r := _result(_queue_all([_op(scope, "expense", id, set)]))
	r["id"] = id
	return r


## Repeating expenses still running in a group, by description.
func recurring(scope: String) -> Array:
	var out := []
	for r in store.rows_in(scope, "recurring"):
		if not Merge.value(r, "deleted"):
			out.append(r)
	out.sort_custom(func(a, b): return str(Merge.value(a, "description")).naturalnocasecmp_to(str(Merge.value(b, "description"))) < 0)
	return out


## Changes a repeating expense for the ones still to come: any of
## "description", "category", "notes", "fin" (a SplitCalc.build_fin() result).
func update_recurring(id: String, changes: Dictionary) -> Dictionary:
	var row := store.get_row(id)
	if row.is_empty() or row.type != "recurring":
		return _fail("unknown_recurring")
	if not can_change(row):
		return _fail("not_author")
	var set := {}
	for k in ["description", "category", "notes", "fin"]:
		if changes.has(k):
			set[k] = changes[k].strip_edges() if k == "description" else changes[k]
	if set.is_empty():
		return _fail("nothing_to_change")
	if set.has("fin"):
		if set.fin.is_empty():
			return _fail("bad_expense")
		var err := _check_members(row.scope, Schema.member_refs("recurring", "fin", set.fin))
		if err != "":
			return _fail(err)
	return _result(_queue_all([_op(row.scope, "recurring", id, set)]))


## Stops a repeating expense (the ones already added stay).
func stop_recurring(id: String) -> Dictionary:
	return _set_flag(id, "recurring", "deleted", true)


## changes may contain description/date/category/notes/receipt and/or any of
## amount/currency/payers/split (the money fields are rebuilt together).
func update_expense(id: String, changes: Dictionary) -> Dictionary:
	var row := store.get_row(id)
	if row.is_empty() or row.type != "expense":
		return _fail("unknown_expense")
	if not can_change(row):
		return _fail("not_author")
	var set := {}
	for k in ["description", "date", "category", "notes", "receipt"]:
		if changes.has(k):
			set[k] = changes[k].strip_edges() if k == "description" else changes[k]
	if changes.has("amount") or changes.has("currency") or changes.has("payers") or changes.has("split"):
		var cur: Dictionary = Merge.value(row, "fin")
		var amount: int = changes.get("amount", cur.amount)
		var payers: Array = changes.get("payers", cur.payers)
		# Single payer + new amount: keep "that person paid all of it".
		if changes.has("amount") and not changes.has("payers") and cur.payers.size() == 1:
			payers = [{"m": cur.payers[0].m, "a": amount}]
		var split: Dictionary = changes.get("split", cur.split)
		if changes.has("amount") and not changes.has("split") and split.method == "exact":
			return _fail("exact_split_needs_new_amounts")
		var fin := SplitCalc.build_fin(amount, changes.get("currency", cur.currency), payers, split)
		if fin.is_empty():
			return _fail(_fin_error(amount, changes.get("currency", cur.currency), payers, split))
		var err := _check_members(row.scope, Schema.member_refs("expense", "fin", fin))
		if err != "":
			return _fail(err)
		set["fin"] = fin
	if set.is_empty():
		return _fail("nothing_to_change")
	return _result(_queue_all([_op(row.scope, "expense", id, set)]))


func delete_expense(id: String) -> Dictionary:
	return _set_flag(id, "expense", "deleted", true)


func restore_expense(id: String) -> Dictionary:
	return _set_flag(id, "expense", "deleted", false)


# ================================================================ settlements

func add_settlement(scope: String, from_member: String, to_member: String, amount: int, currency: String, date: String = "", notes: String = "") -> Dictionary:
	var fin := {"from": from_member, "to": to_member, "amount": amount, "currency": currency}
	var ferr := Schema.validate_settlement_fin(fin)
	if ferr != "":
		return _fail(ferr)
	var err := _check_members(scope, [from_member, to_member])
	if err != "":
		return _fail(err)
	var mine := my_member_id(scope)
	if mine == "":
		return _fail("not_a_member")
	var id := Uuid7.generate()
	var r := _result(_queue_all([_op(scope, "settlement", id,
		{"fin": fin, "date": date if date != "" else Schema.today(), "notes": notes, "author": mine, "deleted": false})]))
	r["id"] = id
	return r


func delete_settlement(id: String) -> Dictionary:
	return _set_flag(id, "settlement", "deleted", true)


# ================================================================ comments

func add_comment(parent_id: String, text: String) -> Dictionary:
	var parent := store.get_row(parent_id)
	if parent.is_empty() or not (parent.type in ["expense", "settlement"]):
		return _fail("unknown_parent")
	var mine := my_member_id(parent.scope)
	if mine == "":
		return _fail("not_a_member")
	var id := Uuid7.generate()
	var r := _result(_queue_all([_op(parent.scope, "comment", id, {"parent_id": parent_id, "author": mine, "text": text.strip_edges(), "deleted": false})]))
	r["id"] = id
	return r


func delete_comment(id: String) -> Dictionary:
	return _set_flag(id, "comment", "deleted", true)


# ================================================================ profile

func update_profile(changes: Dictionary) -> Dictionary:
	var set := {}
	for k in ["display_name", "default_currency"]:
		if changes.has(k):
			set[k] = changes[k]
	return _result(_queue_all([_op(Schema.user_scope(me.id), "profile", me.id, set)]))


func profile() -> Dictionary:
	return store.get_row(me.id)


# ================================================================ queries

## Visible (not deleted) groups, sorted by name, each with your net balance.
func groups() -> Array:
	var out := []
	for scope in store.group_scopes():
		var g := group(scope)
		if g.is_empty() or Merge.value(g, "deleted"):
			continue
		out.append(g)
	out.sort_custom(func(a, b): return str(Merge.value(a, "name")).naturalnocasecmp_to(str(Merge.value(b, "name"))) < 0)
	return out


func group(scope: String) -> Dictionary:
	return store.get_row(Schema.scope_id(scope))


func members(scope: String, include_removed: bool = false) -> Array:
	var out := []
	for m in store.rows_in(scope, "member"):
		if include_removed or not Merge.value(m, "removed"):
			out.append(m)
	out.sort_custom(func(a, b): return str(Merge.value(a, "display_name")).naturalnocasecmp_to(str(Merge.value(b, "display_name"))) < 0)
	return out


func member_ids(scope: String) -> Array:
	var ids := []
	for m in members(scope):
		ids.append(m.id)
	return ids


func member_name(scope: String, member_id: String) -> String:
	var m := store.get_row(member_id)
	if m.is_empty():
		return "?"
	var n := str(Merge.value(m, "display_name"))
	return n + (" (you)" if member_id == my_member_id(scope) else "")


## Your member id in a group (linked by account, or by email while the
## server has not confirmed the link yet).
func my_member_id(scope: String) -> String:
	var by_email := ""
	for m in store.rows_in(scope, "member"):
		if Merge.value(m, "removed"):
			continue
		if Merge.value(m, "user_id") == me.id:
			return m.id
		if Merge.value(m, "email") == me.email:
			by_email = m.id
	return by_email


func expenses(scope: String, include_deleted: bool = false) -> Array:
	var out := []
	for e in store.rows_in(scope, "expense"):
		if include_deleted or not Merge.value(e, "deleted"):
			out.append(e)
	out.sort_custom(func(a, b):
		var da := str(Merge.value(a, "date"))
		var db := str(Merge.value(b, "date"))
		return da > db if da != db else a.id > b.id)
	return out


func settlements(scope: String, include_deleted: bool = false) -> Array:
	var out := []
	for s in store.rows_in(scope, "settlement"):
		if include_deleted or not Merge.value(s, "deleted"):
			out.append(s)
	out.sort_custom(func(a, b): return a.id > b.id)
	return out


func comments(parent_id: String) -> Array:
	var parent := store.get_row(parent_id)
	if parent.is_empty():
		return []
	var out := []
	for c in store.rows_in(parent.scope, "comment"):
		if Merge.value(c, "parent_id") == parent_id and not Merge.value(c, "deleted"):
			out.append(c)
	out.sort_custom(func(a, b): return a.id < b.id)
	return out


## {"net": {cur: {member: int}}, "pairs": [...], "simplified": [...],
##  "simplify": bool, "suggested": simplified-or-pairs}
func balances(scope: String) -> Dictionary:
	var exps := expenses(scope)
	var sets := settlements(scope)
	var net := Balances.net_by_currency(exps, sets)
	var pairs := Balances.pairwise(exps, sets)
	var simplified := Simplify.all_currencies(net)
	var simplify: bool = Merge.value(group(scope), "simplify_debts") == true
	return {"net": net, "pairs": pairs, "simplified": simplified, "simplify": simplify,
		"suggested": simplified if simplify else pairs}


## Your net position in one group: {currency: int} (positive = you are owed).
func my_net(scope: String) -> Dictionary:
	var mine := my_member_id(scope)
	var out := {}
	var net: Dictionary = balances(scope).net
	for cur in net:
		var v := int(net[cur].get(mine, 0))
		if v != 0:
			out[cur] = v
	return out


## Your default currency (profile), used for one-currency estimates.
func home_currency() -> String:
	var p := profile()
	var cur: Variant = Merge.value(p, "default_currency") if not p.is_empty() else null
	return str(cur) if Currencies.is_valid(cur) else "USD"


## A per-currency position as one estimated amount in your currency:
## {"value": int, "currency", "missing": [currencies without a rate], "date"},
## or {} when that adds nothing (only your own currency) or there are no rates.
func approx_total(net: Dictionary) -> Dictionary:
	var to := home_currency()
	if net.is_empty() or fx.is_empty() or (net.size() == 1 and net.has(to)):
		return {}
	var t := Fx.total(net, to, fx)
	if t.missing.size() == net.size():
		return {}
	t["currency"] = to
	t["date"] = str(fx.get("date", ""))
	return t


## Your net position across all groups: {currency: int}.
func my_totals() -> Dictionary:
	var out := {}
	for g in groups():
		var n := my_net(g.scope)
		for cur in n:
			out[cur] = int(out.get(cur, 0)) + n[cur]
	return out


## Everyone you share a group with, by account, with what's between you:
## [{"user_id", "name", "net": {cur: int}, "groups": [{"scope", "name",
##   "net": {cur: int}, "payments": [{"from", "to", "amount", "currency"}]}]}]
## net > 0: they owe you. Built from each group's suggested payments
## (simplified when the group simplifies debts), so it matches the group
## screens. People who left a group still show while money is open with them.
## Sorted: open balances first (biggest first), then by name.
func people() -> Array:
	var by_user := {}
	for g in groups():
		var scope: String = g.scope
		var mine := my_member_id(scope)
		if mine == "":
			continue
		var user_of := {}  # member id -> account id (everyone but you)
		for m in store.rows_in(scope, "member"):
			var u: Variant = Merge.value(m, "user_id")
			if u is String and u != me.id:
				user_of[m.id] = u
		for m in members(scope):
			if user_of.has(m.id):
				_person_group(by_user, user_of[m.id], str(Merge.value(m, "display_name")), scope, g)
		for t in balances(scope).suggested:
			var other := ""
			var sign := 0
			if t.from == mine and user_of.has(t.to):
				other = user_of[t.to]
				sign = -1
			elif t.to == mine and user_of.has(t.from):
				other = user_of[t.from]
				sign = 1
			else:
				continue
			var name := str(Merge.value(store.get_row(t.to if sign < 0 else t.from), "display_name"))
			var entry: Dictionary = _person_group(by_user, other, name, scope, g)
			entry.net[t.currency] = int(entry.net.get(t.currency, 0)) + sign * int(t.amount)
			entry.payments.append(t)
	var out := []
	for uid in by_user:
		var p: Dictionary = by_user[uid]
		for ge in p.groups:
			for cur in ge.net:
				p.net[cur] = int(p.net.get(cur, 0)) + int(ge.net[cur])
		for cur in p.net.keys():
			if p.net[cur] == 0:
				p.net.erase(cur)
		out.append(p)
	out.sort_custom(func(a, b):
		var wa := _weight(a.net)
		var wb := _weight(b.net)
		if wa != wb:
			return wa > wb
		return str(a.name).naturalnocasecmp_to(str(b.name)) < 0)
	return out


## One person from people(), or {} if you no longer share a group.
func person(user_id: String) -> Dictionary:
	for p in people():
		if p.user_id == user_id:
			return p
	return {}


func _person_group(by_user: Dictionary, uid: String, name: String, scope: String, g: Dictionary) -> Dictionary:
	if not by_user.has(uid):
		by_user[uid] = {"user_id": uid, "name": name, "net": {}, "groups": []}
	var p: Dictionary = by_user[uid]
	for ge in p.groups:
		if ge.scope == scope:
			return ge
	var ge := {"scope": scope, "name": str(Merge.value(g, "name")), "net": {}, "payments": []}
	p.groups.append(ge)
	return ge


static func _weight(net: Dictionary) -> int:
	var w := 0
	for cur in net:
		w += absi(int(net[cur]))
	return w


## Whether you may edit, delete or restore this expense, payment or repeating
## expense: only whoever added it may, unless they've left the group (the
## server checks the same, Schema.may_change).
func can_change(row: Dictionary) -> bool:
	var author: Variant = Merge.value(row, "author")
	return Schema.may_change(row, my_member_id(row.scope), store.get_row(author) if author is String else {})


## The member who added an expense, payment or repeating expense ("" if not known).
func author_of(row: Dictionary) -> String:
	var author: Variant = Merge.value(row, "author")
	return author if author is String else ""


## "You" for yourself, otherwise the member's name.
func who(scope: String, member_id: String) -> String:
	if member_id == my_member_id(scope):
		return "You"
	var m := store.get_row(member_id)
	return str(Merge.value(m, "display_name")) if not m.is_empty() else "Someone"


## Name of whoever is linked to `user_id` in this group ("You" for yourself).
func who_user(scope: String, user_id: String) -> String:
	if user_id == me.id:
		return "You"
	for m in store.rows_in(scope, "member"):
		if Merge.value(m, "user_id") == user_id:
			return str(Merge.value(m, "display_name"))
	return "Someone"


## Your stake in one expense: paid minus owed (positive = you lent).
func my_share(expense: Dictionary) -> int:
	var mine := my_member_id(expense.scope)
	var fin: Dictionary = Merge.value(expense, "fin")
	var v := 0
	for p in fin.payers:
		if p.m == mine:
			v += p.a
	for o in fin.owed:
		if o.m == mine:
			v -= o.a
	return v


## Expenses and payments together, newest first: [{"kind": "expense"|"settlement", "row"}].
func feed(scope: String) -> Array:
	var out := []
	for e in expenses(scope):
		out.append({"kind": "expense", "row": e, "date": str(Merge.value(e, "date"))})
	for s in settlements(scope):
		out.append({"kind": "settlement", "row": s, "date": str(Merge.value(s, "date"))})
	out.sort_custom(func(a, b): return a.date > b.date if a.date != b.date else a.row.id > b.row.id)
	return out


## The feed, filtered. f = {"text": words to find (description, notes,
## category, amount, names), "member": a member id (paid, shared, or in a
## payment), "category": a category, or "payments" for payments only,
## "month": "YYYY-MM"}. Empty values match everything.
func filter_feed(scope: String, f: Dictionary) -> Array:
	var text := str(f.get("text", "")).strip_edges().to_lower()
	var member := str(f.get("member", ""))
	var category := str(f.get("category", ""))
	var month := str(f.get("month", ""))
	var out := []
	for item in feed(scope):
		var row: Dictionary = item.row
		if month != "" and not str(item.date).begins_with(month):
			continue
		var fin: Dictionary = Merge.value(row, "fin")
		var haystack := [Merge.value(row, "notes")]
		if item.kind == "expense":
			if category == "payments" or (category != "" and str(Merge.value(row, "category")) != category):
				continue
			var involved := Schema.member_refs("expense", "fin", fin)
			if member != "" and not involved.has(member):
				continue
			haystack.append_array([Merge.value(row, "description"), Merge.value(row, "category"), Money.format(fin.amount, fin.currency)])
			for m in involved:
				haystack.append(who(scope, m))
		else:
			if category != "" and category != "payments":
				continue
			if member != "" and fin.from != member and fin.to != member:
				continue
			haystack.append_array(["payment", who(scope, fin.from), who(scope, fin.to), Money.format(fin.amount, fin.currency)])
		if text != "" and not _contains_any(haystack, text):
			continue
		out.append(item)
	return out


## The group as a spreadsheet (CSV): one row per expense or payment, oldest
## first, and a column per person with how it changed their balance
## (positive = they are owed more). Amounts are plain numbers ("45.00").
func export_csv(scope: String) -> String:
	var people := members(scope, true)
	var header := ["Date", "Type", "Description", "Category", "Notes", "Currency", "Amount", "Paid by"]
	for m in people:
		header.append(str(Merge.value(m, "display_name")))
	var lines := [_csv_row(header)]
	var items := feed(scope)
	items.reverse()
	for item in items:
		var row: Dictionary = item.row
		var fin: Dictionary = Merge.value(row, "fin")
		var effect := {}
		var cells := [item.date]
		if item.kind == "expense":
			var payers := []
			for p in fin.payers:
				effect[p.m] = int(effect.get(p.m, 0)) + int(p.a)
				payers.append(_csv_name(scope, p.m) if fin.payers.size() == 1 else "%s (%s)" % [_csv_name(scope, p.m), Money.to_input_text(p.a, fin.currency)])
			for o in fin.owed:
				effect[o.m] = int(effect.get(o.m, 0)) - int(o.a)
			cells.append_array(["Expense", Merge.value(row, "description"), Merge.value(row, "category"), Merge.value(row, "notes"),
				fin.currency, Money.to_input_text(fin.amount, fin.currency), ", ".join(payers)])
		else:
			effect[fin.from] = int(fin.amount)
			effect[fin.to] = -int(fin.amount)
			cells.append_array(["Payment", "%s paid %s" % [_csv_name(scope, fin.from), _csv_name(scope, fin.to)], "", Merge.value(row, "notes"),
				fin.currency, Money.to_input_text(fin.amount, fin.currency), _csv_name(scope, fin.from)])
		for m in people:
			cells.append(Money.to_input_text(int(effect.get(m.id, 0)), fin.currency) if effect.has(m.id) else "")
		lines.append(_csv_row(cells))
	return "\n".join(lines) + "\n"


## "Lisbon trip" -> "Lisbon trip 2026-11-30.csv" (safe for every OS).
func export_file_name(scope: String) -> String:
	var name := str(Merge.value(group(scope), "name"))
	for c in "\\/:*?\"<>|":
		name = name.replace(c, " ")
	return "%s %s.csv" % [name.strip_edges().left(60), Schema.today()]


func _csv_name(scope: String, member_id: String) -> String:
	var m := store.get_row(member_id)
	return str(Merge.value(m, "display_name")) if not m.is_empty() else "?"


static func _csv_row(cells: Array) -> String:
	var out := []
	for c in cells:
		var s := str(c) if c != null else ""
		# Text someone typed that a spreadsheet would run as a formula: the
		# apostrophe makes it plain text. (Negative amounts stay numbers.)
		if s != "" and "=+-@\t\r".contains(s[0]) and not s.is_valid_float():
			s = "'" + s
		if s.contains(",") or s.contains("\"") or s.contains("\n") or s.contains("\r"):
			s = "\"" + s.replace("\"", "\"\"") + "\""
		out.append(s)
	return ",".join(out)


## Months ("YYYY-MM") that have expenses or payments, newest first.
func feed_months(scope: String) -> Array:
	var seen := {}
	for item in feed(scope):
		seen[str(item.date).left(7)] = true
	var out := seen.keys()
	out.sort()
	out.reverse()
	return out


static func _contains_any(fields: Array, needle: String) -> bool:
	for x in fields:
		if str(x).to_lower().contains(needle):
			return true
	return false


## Members referenced by an expense who are no longer active (still shown by name).
func members_for_edit(scope: String, fin: Variant) -> Array:
	var out := members(scope)
	if fin is Dictionary:
		var ids := {}
		for m in out:
			ids[m.id] = true
		for mid in Schema.member_refs("expense", "fin", fin):
			if not ids.has(mid):
				var row := store.get_row(mid)
				if not row.is_empty():
					out.append(row)
	return out


## Newest first.
func activity(scope: String) -> Array:
	var list: Array = store.activity.get(scope, []).duplicate()
	list.reverse()
	return list


# ================================================================ internals

## Fields of a new member for a search result, or {} when it isn't one.
static func _member_set(person: Variant) -> Dictionary:
	if not (person is Dictionary) or not Uuid7.is_valid(person.get("id")):
		return {}
	var username := Schema.normalize_username(person.get("username"))
	if username == "":
		return {}
	return {"display_name": username, "user_id": person.id, "role": "member", "removed": false}


func _op(scope: String, type: String, id: String, set: Dictionary) -> Dictionary:
	return {"scope": scope, "type": type, "id": id, "set": set}


## Validates every op first, then queues them all (all-or-nothing).
func _queue_all(specs: Array) -> String:
	var ops := []
	for s in specs:
		var op := Schema.make_op(s.scope, s.type, s.id, s.set, hlc.tick())
		var err := Schema.validate_op(op)
		if err != "":
			return err
		ops.append(op)
	for op in ops:
		store.add_op(op)
	op_queued.emit()
	return ""


func _set_flag(id: String, type: String, flag: String, value: bool) -> Dictionary:
	var row := store.get_row(id)
	if row.is_empty() or row.type != type:
		return _fail("unknown_" + type)
	if Schema.AUTHORED.has(type) and not can_change(row):
		return _fail("not_author")
	return _result(_queue_all([_op(row.scope, type, id, {flag: value})]))


func _check_members(scope: String, ids: Array) -> String:
	for m in ids:
		var row := store.get_row(m)
		if row.is_empty() or row.type != "member" or row.scope != scope:
			return "unknown_member"
	return ""


func _fin_error(amount: Variant, currency: Variant, payers: Variant, split: Variant) -> String:
	if not Currencies.is_valid(currency):
		return "bad_currency"
	var res := SplitCalc.compute(amount, split)
	if not res.ok:
		return res.error
	var perr := SplitCalc.validate_payers(amount, payers)
	return perr if perr != "" else "bad_expense"


static func _result(err: String) -> Dictionary:
	return {"ok": true} if err == "" else {"ok": false, "error": err}


static func _fail(code: String) -> Dictionary:
	return {"ok": false, "error": code}

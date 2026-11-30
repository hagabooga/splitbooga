class_name Balances
extends RefCounted
## Balances are ALWAYS derived from expenses + settlements (never stored), so
## concurrent offline edits can never corrupt a running total.
## Inputs are entity rows ({"f": {...}}) or plain field dictionaries.
## Deleted rows are skipped.


## Net position per currency: {currency: {member_id: int}}.
## Positive = the member is owed money, negative = the member owes.
static func net_by_currency(expenses: Array, settlements: Array) -> Dictionary:
	var net := {}
	for e in expenses:
		var f := _fields(e)
		if f.get("deleted", false):
			continue
		var fin: Dictionary = f.get("fin", {})
		if fin.is_empty():
			continue
		var cur: String = fin.currency
		if not net.has(cur):
			net[cur] = {}
		for p in fin.payers:
			net[cur][p.m] = int(net[cur].get(p.m, 0)) + p.a
		for o in fin.owed:
			net[cur][o.m] = int(net[cur].get(o.m, 0)) - o.a
	for s in settlements:
		var f := _fields(s)
		if f.get("deleted", false):
			continue
		var fin: Dictionary = f.get("fin", {})
		if fin.is_empty():
			continue
		var cur: String = fin.currency
		if not net.has(cur):
			net[cur] = {}
		# `from` paid `to`: from's debt shrinks, to's credit shrinks.
		net[cur][fin.from] = int(net[cur].get(fin.from, 0)) + fin.amount
		net[cur][fin.to] = int(net[cur].get(fin.to, 0)) - fin.amount
	return net


## Pairwise "who owes whom" without simplification:
## [{"from": debtor, "to": creditor, "amount": int, "currency": String}],
## sorted by currency, from, to.
## Per expense, each member's net (paid - owed) is computed; members who are
## net negative owe members who are net positive, matched in member-id order.
## This decomposition is exact (integers, no rounding), so pairwise debts
## always add up to the same numbers as net_by_currency(). With a single
## payer (the common case) it is simply "each participant owes the payer
## their share".
static func pairwise(expenses: Array, settlements: Array) -> Array:
	var debt := {}  # currency -> "debtor|creditor" -> int
	for e in expenses:
		var f := _fields(e)
		if f.get("deleted", false):
			continue
		var fin: Dictionary = f.get("fin", {})
		if fin.is_empty():
			continue
		var cur: String = fin.currency
		var net := {}
		for p in fin.payers:
			net[p.m] = int(net.get(p.m, 0)) + p.a
		for o in fin.owed:
			net[o.m] = int(net.get(o.m, 0)) - o.a
		var debtors := []
		var creditors := []
		for m in net:
			if net[m] < 0:
				debtors.append({"m": m, "v": -net[m]})
			elif net[m] > 0:
				creditors.append({"m": m, "v": net[m]})
		debtors.sort_custom(func(a, b): return a.m < b.m)
		creditors.sort_custom(func(a, b): return a.m < b.m)
		var i := 0
		var j := 0
		while i < debtors.size() and j < creditors.size():
			var x := mini(debtors[i].v, creditors[j].v)
			_add(debt, cur, debtors[i].m, creditors[j].m, x)
			debtors[i].v -= x
			creditors[j].v -= x
			if debtors[i].v == 0:
				i += 1
			if creditors[j].v == 0:
				j += 1
	for s in settlements:
		var f := _fields(s)
		if f.get("deleted", false):
			continue
		var fin: Dictionary = f.get("fin", {})
		if fin.is_empty():
			continue
		_add(debt, fin.currency, fin.to, fin.from, fin.amount)

	var out := []
	for cur in debt:
		var pairs: Dictionary = debt[cur]
		var done := {}
		for key in pairs:
			var ab: PackedStringArray = key.split("|")
			var a := ab[0]
			var b := ab[1]
			var canon := (a + "|" + b) if a < b else (b + "|" + a)
			if done.has(canon):
				continue
			done[canon] = true
			var ab_v: int = pairs.get(a + "|" + b, 0)
			var ba_v: int = pairs.get(b + "|" + a, 0)
			var v := ab_v - ba_v
			if v > 0:
				out.append({"from": a, "to": b, "amount": v, "currency": cur})
			elif v < 0:
				out.append({"from": b, "to": a, "amount": -v, "currency": cur})
	out.sort_custom(_cmp_transfer)
	return out


## One member's position against everyone else, per currency:
## {currency: {other_member_id: int}} (positive = other owes `member_id`).
static func for_member(member_id: String, pairs: Array) -> Dictionary:
	var out := {}
	for t in pairs:
		if t.from == member_id:
			if not out.has(t.currency):
				out[t.currency] = {}
			out[t.currency][t.to] = int(out[t.currency].get(t.to, 0)) - t.amount
		elif t.to == member_id:
			if not out.has(t.currency):
				out[t.currency] = {}
			out[t.currency][t.from] = int(out[t.currency].get(t.from, 0)) + t.amount
	return out


static func _add(debt: Dictionary, cur: String, debtor: String, creditor: String, amount: int) -> void:
	if not debt.has(cur):
		debt[cur] = {}
	var key := debtor + "|" + creditor
	debt[cur][key] = int(debt[cur].get(key, 0)) + amount


static func _fields(row: Variant) -> Dictionary:
	if row is Dictionary and row.has("f") and row.f is Dictionary:
		return row.f
	return row


static func _cmp_transfer(x: Dictionary, y: Dictionary) -> bool:
	if x.currency != y.currency:
		return x.currency < y.currency
	if x.from != y.from:
		return x.from < y.from
	return x.to < y.to

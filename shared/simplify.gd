class_name Simplify
extends RefCounted
## "Simplify debts": given net balances for one currency, produce a small set
## of payments that settles everyone. Greedy biggest-creditor/biggest-debtor
## matching: at most n-1 payments, and deterministic (ties by member id) so
## every device suggests the same payments.


## net: {member_id: int}. Returns [{"from", "to", "amount"}].
static func transfers(net: Dictionary) -> Array:
	var cred := []
	var debt := []
	for m in net:
		var v := int(net[m])
		if v > 0:
			cred.append({"m": m, "v": v})
		elif v < 0:
			debt.append({"m": m, "v": -v})
	var out := []
	while not cred.is_empty() and not debt.is_empty():
		cred.sort_custom(_cmp)
		debt.sort_custom(_cmp)
		var c: Dictionary = cred[0]
		var d: Dictionary = debt[0]
		var x := mini(c.v, d.v)
		out.append({"from": d.m, "to": c.m, "amount": x})
		c.v -= x
		d.v -= x
		if c.v == 0:
			cred.pop_front()
		if d.v == 0:
			debt.pop_front()
	return out


## Simplified transfers for every currency in a Balances.net_by_currency() result.
## Returns [{"from", "to", "amount", "currency"}] sorted by currency.
static func all_currencies(net_by_currency: Dictionary) -> Array:
	var out := []
	var curs := net_by_currency.keys()
	curs.sort()
	for cur in curs:
		for t in transfers(net_by_currency[cur]):
			t["currency"] = cur
			out.append(t)
	return out


static func _cmp(a: Dictionary, b: Dictionary) -> bool:
	if a.v != b.v:
		return a.v > b.v
	return a.m < b.m

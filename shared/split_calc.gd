class_name SplitCalc
extends RefCounted
## Turns an expense total + split description into exact per-member owed
## amounts. Deterministic: every device and the server get identical output,
## which the server verifies before accepting an expense.
##
## split = {"method": "equal"|"exact"|"percent"|"shares",
##          "parts": [{"m": member_id, "v": int}, ...]}
##   equal:   v must be 1 for each participant
##   exact:   v = owed minor units, must sum to the total
##   percent: v = basis points (1% = 100), must sum to 10000
##   shares:  v = integer share count (0..1_000_000), sum > 0
## owed / payers = [{"m": member_id, "a": int}, ...] sorted by member id.

const METHODS := ["equal", "exact", "percent", "shares"]
const MAX_PARTS := 200
const MAX_SHARES := 1_000_000


## Returns {"ok": true, "owed": [...]} or {"ok": false, "error": String}.
static func compute(amount: Variant, split: Variant) -> Dictionary:
	if not (amount is int) or amount <= 0 or amount > Money.MAX_AMOUNT:
		return _err("amount_out_of_range")
	if not (split is Dictionary):
		return _err("split_not_object")
	var method: Variant = split.get("method")
	if not (method is String) or not METHODS.has(method):
		return _err("bad_split_method")
	var parts: Variant = split.get("parts")
	if not (parts is Array) or parts.is_empty() or parts.size() > MAX_PARTS:
		return _err("bad_split_parts")
	var seen := {}
	var sorted_parts := []
	for p in parts:
		if not (p is Dictionary) or not (p.get("m") is String) or not (p.get("v") is int):
			return _err("bad_split_part")
		var m: String = p.m
		var v: int = p.v
		if m.is_empty() or seen.has(m) or v < 0:
			return _err("bad_split_part")
		seen[m] = true
		sorted_parts.append({"m": m, "v": v})
	sorted_parts.sort_custom(func(a, b): return a.m < b.m)

	var keys := []
	var weights := []
	var total_v := 0
	for p in sorted_parts:
		keys.append(p.m)
		weights.append(p.v)
		total_v += p.v

	var amounts := []
	match method:
		"equal":
			for p in sorted_parts:
				if p.v != 1:
					return _err("equal_requires_v1")
			amounts = Money.allocate(amount, weights, keys)
		"exact":
			if total_v != amount:
				return _err("exact_sum_mismatch")
			amounts = weights.duplicate()
		"percent":
			if total_v != 10000:
				return _err("percent_sum_not_100")
			amounts = Money.allocate(amount, weights, keys)
		"shares":
			if total_v <= 0:
				return _err("shares_sum_zero")
			for p in sorted_parts:
				if p.v > MAX_SHARES:
					return _err("shares_too_large")
			amounts = Money.allocate(amount, weights, keys)

	var owed := []
	for i in keys.size():
		if amounts[i] > 0:
			owed.append({"m": keys[i], "a": amounts[i]})
	return {"ok": true, "owed": owed}


## Validates payers for `amount`. Returns "" when valid, else an error code.
static func validate_payers(amount: Variant, payers: Variant) -> String:
	if not (payers is Array) or payers.is_empty() or payers.size() > 50:
		return "bad_payers"
	var seen := {}
	var total := 0
	for p in payers:
		if not (p is Dictionary) or not (p.get("m") is String) or not (p.get("a") is int):
			return "bad_payer"
		if p.m.is_empty() or seen.has(p.m) or p.a <= 0:
			return "bad_payer"
		seen[p.m] = true
		total += p.a
	if total != amount:
		return "payers_sum_mismatch"
	return ""


## Canonical payer list (sorted by member id).
static func sorted_payers(payers: Array) -> Array:
	var out := []
	for p in payers:
		out.append({"m": p.m, "a": p.a})
	out.sort_custom(func(a, b): return a.m < b.m)
	return out


## Convenience: equal split among the given member ids.
static func equal_split(member_ids: Array) -> Dictionary:
	var parts := []
	for m in member_ids:
		parts.append({"m": m, "v": 1})
	return {"method": "equal", "parts": parts}


## Builds a complete, canonical expense `fin` register value.
## Returns {} if the inputs are invalid.
static func build_fin(amount: int, currency: String, payers: Array, split: Dictionary) -> Dictionary:
	var res := compute(amount, split)
	if not res.ok:
		return {}
	if validate_payers(amount, payers) != "":
		return {}
	var parts := []
	for p in split.parts:
		parts.append({"m": p.m, "v": p.v})
	parts.sort_custom(func(a, b): return a.m < b.m)
	return {
		"amount": amount,
		"currency": currency,
		"payers": sorted_payers(payers),
		"split": {"method": split.method, "parts": parts},
		"owed": res.owed,
	}


static func _err(code: String) -> Dictionary:
	return {"ok": false, "error": code}

class_name Fx
extends RefCounted
## Currency conversion for showing totals in one currency ("≈ €123 in total").
## Display only: expenses, balances and payments stay in their own currency.
## Rates: {"date": "YYYY-MM-DD", "base": "EUR", "rates": {"USD": 1.05, ...}}
## (European Central Bank reference rates, fetched daily by the server).


## `minor` units of `from` in `to` (rounded), or null without a rate for either.
static func exchange(minor: int, from: String, to: String, fx: Dictionary) -> Variant:
	if from == to:
		return minor
	var f: Variant = _rate(from, fx)
	var t: Variant = _rate(to, fx)
	if f == null or t == null:
		return null
	var major := float(minor) / pow(10.0, Currencies.exponent(from))
	return roundi(major / float(f) * float(t) * pow(10.0, Currencies.exponent(to)))


## A per-currency position ({cur: int}) as one amount in `to`:
## {"value": int, "missing": [currencies without a rate]}.
static func total(net: Dictionary, to: String, fx: Dictionary) -> Dictionary:
	var value := 0
	var missing := []
	for cur in net:
		var v: Variant = exchange(int(net[cur]), cur, to, fx)
		if v == null:
			missing.append(cur)
		else:
			value += int(v)
	return {"value": value, "missing": missing}


static func _rate(cur: String, fx: Dictionary) -> Variant:
	if cur == str(fx.get("base", "")):
		return 1.0
	var rates: Variant = fx.get("rates")
	if rates is Dictionary and rates.has(cur) and float(rates[cur]) > 0.0:
		return float(rates[cur])
	return null

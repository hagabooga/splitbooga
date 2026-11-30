class_name Money
extends RefCounted
## Integer money helpers. Amounts are ints in minor units (cents, etc.).
## Floats are never used for money.

## Upper bound for a single expense/settlement, chosen so that
## total * weight in allocate() can never overflow a 64-bit int.
const MAX_AMOUNT := 999_999_999


## Parses user text like "12", "12.5", "1,234.56" or "12,50" into minor units.
## Returns -1 when the text is not a valid non-negative amount.
static func parse(text: String, currency: String) -> int:
	var dec := Currencies.exponent(currency)
	var s := text.strip_edges().replace(" ", "").replace("'", "")
	if s.is_empty():
		return -1
	# The last '.' or ',' is the decimal separator; any earlier ones are grouping.
	var sep := maxi(s.rfind("."), s.rfind(","))
	var int_part := s
	var frac_part := ""
	if sep >= 0:
		int_part = s.substr(0, sep).replace(",", "").replace(".", "")
		frac_part = s.substr(sep + 1)
		# "1,234" with a 3-digit tail and no other separator is grouping, not decimals,
		# unless the currency really has 3 decimals.
		if frac_part.length() == 3 and dec != 3:
			int_part += frac_part
			frac_part = ""
	if int_part.is_empty():
		int_part = "0"
	if not int_part.is_valid_int() or int_part.begins_with("-") or int_part.begins_with("+"):
		return -1
	if not frac_part.is_empty() and (not frac_part.is_valid_int() or frac_part.begins_with("-") or frac_part.begins_with("+")):
		return -1
	if frac_part.length() > dec:
		return -1
	if int_part.length() > 12:
		return -1
	var value := int_part.to_int()
	for i in dec:
		value *= 10
	if not frac_part.is_empty():
		value += frac_part.rpad(dec, "0").to_int()
	if value > MAX_AMOUNT:
		return -1
	return value


## Formats minor units for display, e.g. 123456 USD -> "$1,234.56".
static func format(minor: int, currency: String, with_symbol: bool = true) -> String:
	var dec := Currencies.exponent(currency)
	var neg := minor < 0
	var v := absi(minor)
	var div := 1
	for i in dec:
		div *= 10
	@warning_ignore("integer_division")
	var whole := v / div
	var frac := v % div
	var whole_s := _group_thousands(str(whole))
	var body := whole_s
	if dec > 0:
		body += "." + str(frac).lpad(dec, "0")
	if with_symbol:
		body = Currencies.symbol(currency) + body
	return ("-" if neg else "") + body


## Plain decimal string without symbol or grouping ("1234.56"), for edit fields.
static func to_input_text(minor: int, currency: String) -> String:
	var dec := Currencies.exponent(currency)
	var v := absi(minor)
	var div := 1
	for i in dec:
		div *= 10
	@warning_ignore("integer_division")
	var s := str(v / div)
	if dec > 0:
		s += "." + str(v % div).lpad(dec, "0")
	return ("-" if minor < 0 else "") + s


## Splits `total` (>= 0) proportionally to `weights` (ints >= 0, sum > 0) using
## the largest-remainder method. Leftover units go to the largest fractional
## remainders; ties are broken by ascending `keys`, so every device computes
## exactly the same result. The returned ints always sum to `total`.
static func allocate(total: int, weights: Array, keys: Array) -> Array:
	assert(weights.size() == keys.size())
	var n := weights.size()
	var w_sum := 0
	for w in weights:
		w_sum += int(w)
	var out := []
	out.resize(n)
	if n == 0 or w_sum <= 0:
		out.fill(0)
		return out
	var rems := []
	var allocated := 0
	for i in n:
		var p := total * int(weights[i])
		@warning_ignore("integer_division")
		var base := p / w_sum
		out[i] = base
		allocated += base
		rems.append({"i": i, "r": p % w_sum, "k": str(keys[i])})
	var leftover := total - allocated
	if leftover > 0:
		rems.sort_custom(func(a, b):
			if a.r != b.r:
				return a.r > b.r
			return a.k < b.k)
		for j in leftover:
			out[rems[j].i] += 1
	return out


static func _group_thousands(digits: String) -> String:
	var out := ""
	var count := 0
	for i in range(digits.length() - 1, -1, -1):
		out = digits[i] + out
		count += 1
		if count % 3 == 0 and i > 0:
			out = "," + out
	return out

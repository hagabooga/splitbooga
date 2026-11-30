extends TestCase


func test_parse() -> void:
	eq(Money.parse("12", "USD"), 1200, "12")
	eq(Money.parse("12.5", "USD"), 1250, "12.5")
	eq(Money.parse("12,50", "EUR"), 1250, "12,50")
	eq(Money.parse("1,234.56", "USD"), 123456, "1,234.56")
	eq(Money.parse("1.234,56", "EUR"), 123456, "1.234,56")
	eq(Money.parse("1,234", "USD"), 123400, "1,234 grouping")
	eq(Money.parse("1200", "JPY"), 1200, "JPY")
	eq(Money.parse("1.5", "JPY"), -1, "JPY no decimals")
	eq(Money.parse("1.234", "KWD"), 1234, "KWD 3 decimals")
	eq(Money.parse("", "USD"), -1, "empty")
	eq(Money.parse("abc", "USD"), -1, "letters")
	eq(Money.parse("-5", "USD"), -1, "negative")
	eq(Money.parse("1.999", "USD"), 199900, "3-digit tail treated as grouping")
	eq(Money.parse("99999999999", "USD"), -1, "too large")
	eq(Money.parse(".5", "USD"), 50, ".5")


func test_format() -> void:
	eq(Money.format(123456, "USD"), "$1,234.56")
	eq(Money.format(-5, "USD"), "-$0.05")
	eq(Money.format(1200, "JPY"), "¥1,200")
	eq(Money.format(1234, "KWD"), "KWD 1.234")
	eq(Money.to_input_text(1250, "USD"), "12.50")


func test_allocate_sums_and_is_deterministic() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 42
	for trial in 500:
		var n := rng.randi_range(1, 12)
		var weights := []
		var keys := []
		for i in n:
			weights.append(rng.randi_range(0, 10000))
			keys.append(Uuid7.generate())
		if weights.max() == 0:
			weights[0] = 1
		var total := rng.randi_range(0, Money.MAX_AMOUNT)
		var out := Money.allocate(total, weights, keys)
		var s := 0
		for i in n:
			s += out[i]
			if weights[i] == 0:
				check(out[i] == 0, "zero weight got money")
		check(s == total, "allocate sum %d != %d" % [s, total])
		# Same inputs in a different order give the same per-key result.
		var idx := range(n)
		idx.reverse()
		var w2 := []
		var k2 := []
		for i in idx:
			w2.append(weights[i])
			k2.append(keys[i])
		var out2 := Money.allocate(total, w2, k2)
		for j in n:
			check(out2[j] == out[idx[j]], "allocate depends on order")


func test_allocate_penny() -> void:
	# 100 split three ways: one member gets the extra cent, chosen by key order.
	eq(Money.allocate(100, [1, 1, 1], ["b", "a", "c"]), [33, 34, 33])

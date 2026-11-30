extends TestCase

var A := "00000000-0000-7000-8000-00000000000a"
var B := "00000000-0000-7000-8000-00000000000b"
var C := "00000000-0000-7000-8000-00000000000c"


func test_equal() -> void:
	var r := SplitCalc.compute(1000, SplitCalc.equal_split([C, A, B]))
	check(r.ok)
	eq(r.owed, [{"m": A, "a": 334}, {"m": B, "a": 333}, {"m": C, "a": 333}])


func test_exact() -> void:
	var split := {"method": "exact", "parts": [{"m": A, "v": 700}, {"m": B, "v": 300}]}
	eq(SplitCalc.compute(1000, split).owed, [{"m": A, "a": 700}, {"m": B, "a": 300}])
	split.parts[0].v = 600
	eq(SplitCalc.compute(1000, split).error, "exact_sum_mismatch")


func test_percent() -> void:
	var split := {"method": "percent", "parts": [{"m": A, "v": 3333}, {"m": B, "v": 3333}, {"m": C, "v": 3334}]}
	var r := SplitCalc.compute(100, split)
	check(r.ok)
	var s := 0
	for o in r.owed:
		s += o.a
	eq(s, 100, "percent sum")
	split.parts[2].v = 3000
	eq(SplitCalc.compute(100, split).error, "percent_sum_not_100")


func test_shares_and_zero_parts() -> void:
	var split := {"method": "shares", "parts": [{"m": A, "v": 2}, {"m": B, "v": 1}, {"m": C, "v": 0}]}
	var r := SplitCalc.compute(900, split)
	eq(r.owed, [{"m": A, "a": 600}, {"m": B, "a": 300}], "zero share excluded")


func test_rejects_bad_input() -> void:
	eq(SplitCalc.compute(0, SplitCalc.equal_split([A])).error, "amount_out_of_range")
	eq(SplitCalc.compute(10.5, SplitCalc.equal_split([A])).error, "amount_out_of_range")
	eq(SplitCalc.compute(100, {"method": "magic", "parts": []}).error, "bad_split_method")
	eq(SplitCalc.compute(100, {"method": "equal", "parts": [{"m": A, "v": 1}, {"m": A, "v": 1}]}).error, "bad_split_part")
	eq(SplitCalc.validate_payers(100, [{"m": A, "a": 60}, {"m": B, "a": 30}]), "payers_sum_mismatch")
	eq(SplitCalc.validate_payers(100, [{"m": A, "a": 60}, {"m": B, "a": 40}]), "")


func test_random_splits_always_sum() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 7
	var members := []
	for i in 10:
		members.append(Uuid7.generate())
	for trial in 300:
		var amount := rng.randi_range(1, Money.MAX_AMOUNT)
		var n := rng.randi_range(1, 10)
		var parts := []
		var method: String = ["equal", "percent", "shares"][trial % 3]
		var remaining := 10000
		for i in n:
			var v := 1
			if method == "shares":
				v = rng.randi_range(1, 50)
			elif method == "percent":
				v = remaining if i == n - 1 else rng.randi_range(0, remaining)
				remaining -= v
			parts.append({"m": members[i], "v": v})
		var r := SplitCalc.compute(amount, {"method": method, "parts": parts})
		if not r.ok:
			failures.append("unexpected error %s for %s" % [r.error, method])
			continue
		var s := 0
		for o in r.owed:
			s += o.a
		check(s == amount, "%s split sum %d != %d" % [method, s, amount])


func test_build_fin_is_canonical() -> void:
	var fin := SplitCalc.build_fin(1000, "USD", [{"m": B, "a": 400}, {"m": A, "a": 600}], SplitCalc.equal_split([B, A]))
	eq(fin.payers[0].m, A, "payers sorted")
	eq(fin.split.parts[0].m, A, "parts sorted")
	eq(Schema.validate_expense_fin(fin), "")
	var tampered := fin.duplicate(true)
	tampered.owed[0].a += 1
	tampered.owed[1].a -= 1
	eq(Schema.validate_expense_fin(tampered), "fin_not_canonical")

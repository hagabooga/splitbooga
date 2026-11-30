extends TestCase
## uuid7, hlc, merge, balances, simplify, schema, protocol.

var A := "00000000-0000-7000-8000-00000000000a"
var B := "00000000-0000-7000-8000-00000000000b"
var C := "00000000-0000-7000-8000-00000000000c"


func test_uuid7() -> void:
	var a := Uuid7.generate(1000)
	var b := Uuid7.generate(2000)
	check(Uuid7.is_valid(a), "valid uuid " + a)
	check(a < b, "time sortable")
	eq(a[14], "7", "version nibble")
	var seen := {}
	for i in 1000:
		var u := Uuid7.generate()
		check(not seen.has(u), "unique")
		seen[u] = true
	eq(Uuid7.from_name("x"), Uuid7.from_name("x"), "deterministic")
	check(Uuid7.is_valid(Uuid7.from_name("x")), "from_name valid")
	check(not Uuid7.is_valid("nope"), "invalid")


func test_hlc_monotonic_and_observe() -> void:
	var h := HLC.new("dev1")
	var last := ""
	for i in 2000:
		var s := h.tick()
		check(s > last, "monotonic")
		last = s
	# A stamp far in the future from another node: we must sort after it next.
	var future := HLC.make(HLC.wall_ms() + 3_600_000, 5, "dev2")
	h.observe(future)
	check(h.tick() > future, "after observe")
	eq(HLC.parse(future).c, 5, "parse counter")
	check(HLC.is_valid(last), "valid")
	check(not HLC.is_valid("garbage"), "invalid")
	# Fixed-width: string order == numeric order across digit-count changes.
	check(HLC.make(999, 0, "a") < HLC.make(1000, 0, "a"), "fixed width ms")
	check(HLC.make(5, 0x0f, "a") < HLC.make(5, 0x10, "a"), "fixed width counter")


func test_merge_converges_any_order() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 99
	var clocks := [HLC.new("a"), HLC.new("b"), HLC.new("c")]
	var ops := []
	for i in 60:
		var h: HLC = clocks[rng.randi_range(0, 2)]
		var field: String = ["description", "notes", "category", "deleted"][rng.randi_range(0, 3)]
		var v: Variant = rng.randi_range(0, 1) == 1 if field == "deleted" else "v%d" % i
		ops.append({"op_id": Uuid7.generate(), "scope": "g:x", "type": "expense", "id": "e1", "set": {field: v}, "hlc": h.tick()})
	var reference := ""
	for trial in 20:
		var shuffled := ops.duplicate()
		shuffled.shuffle()
		# Replay some ops twice to prove idempotency.
		shuffled.append_array(shuffled.slice(0, 10))
		var row := Merge.new_row("e1", "expense", "g:x")
		for op in shuffled:
			Merge.apply_op(row, op)
		var c := Protocol.canonical(row.f)
		if reference == "":
			reference = c
		check(c == reference, "order-independent result")
	# Row merge (state-based) agrees with op application.
	var r1 := Merge.new_row("e1", "expense", "g:x")
	var r2 := Merge.new_row("e1", "expense", "g:x")
	for i in ops.size():
		Merge.apply_op(r1 if i % 2 == 0 else r2, ops[i])
	Merge.merge_row(r1, r2)
	eq(Protocol.canonical(r1.f), reference, "row merge == op merge")


func test_balances_and_pairwise() -> void:
	# A pays 30 for A,B,C equally; B pays 60 for B,C; C pays A 5 back.
	var e1 := {"f": {"fin": SplitCalc.build_fin(3000, "USD", [{"m": A, "a": 3000}], SplitCalc.equal_split([A, B, C]))}}
	var e2 := {"f": {"fin": SplitCalc.build_fin(6000, "USD", [{"m": B, "a": 6000}], SplitCalc.equal_split([B, C]))}}
	var gone := {"f": {"deleted": true, "fin": SplitCalc.build_fin(999, "USD", [{"m": A, "a": 999}], SplitCalc.equal_split([B]))}}
	var s1 := {"f": {"fin": {"from": C, "to": A, "amount": 500, "currency": "USD"}}}
	var net := Balances.net_by_currency([e1, e2, gone], [s1])
	eq(net.USD[A], 2000 - 500, "A net")
	eq(net.USD[B], 6000 - 1000 - 3000, "B net")
	eq(net.USD[C], -1000 - 3000 + 500, "C net")
	var total := 0
	for m in net.USD:
		total += net.USD[m]
	eq(total, 0, "net sums to zero")
	var pairs := Balances.pairwise([e1, e2], [s1])
	eq(pairs, [
		{"from": B, "to": A, "amount": 1000, "currency": "USD"},
		{"from": C, "to": A, "amount": 500, "currency": "USD"},
		{"from": C, "to": B, "amount": 3000, "currency": "USD"},
	], "pairwise")
	var mine := Balances.for_member(A, pairs)
	eq(mine.USD[B], 1000, "B owes A")


func test_multi_payer_pairwise() -> void:
	# A paid 75, B paid 25 for a 100 dinner split equally among A, B, C.
	var fin := SplitCalc.build_fin(10000, "EUR", [{"m": A, "a": 7500}, {"m": B, "a": 2500}], SplitCalc.equal_split([A, B, C]))
	var pairs := Balances.pairwise([{"f": {"fin": fin}}], [])
	var net := Balances.net_by_currency([{"f": {"fin": fin}}], [])
	# Pairwise debts must agree with net positions.
	var from_pairs := {}
	for t in pairs:
		from_pairs[t.from] = int(from_pairs.get(t.from, 0)) - t.amount
		from_pairs[t.to] = int(from_pairs.get(t.to, 0)) + t.amount
	for m in net.EUR:
		eq(int(from_pairs.get(m, 0)), net.EUR[m], "pairwise consistent for " + m)
	# Randomized: many multi-payer expenses + settlements stay consistent.
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var ms := [A, B, C, Uuid7.generate(), Uuid7.generate()]
	var exps := []
	var sets := []
	for i in 150:
		var amount := rng.randi_range(1, 100000)
		var p1: String = ms[rng.randi_range(0, 4)]
		var p2: String = ms[rng.randi_range(0, 4)]
		var payers := [{"m": p1, "a": amount}]
		if p1 != p2 and amount > 1:
			var cut := rng.randi_range(1, amount - 1)
			payers = [{"m": p1, "a": cut}, {"m": p2, "a": amount - cut}]
		var parts := []
		for m in ms:
			if rng.randf() < 0.7:
				parts.append(m)
		if parts.is_empty():
			parts.append(ms[0])
		exps.append({"f": {"fin": SplitCalc.build_fin(amount, "USD", payers, SplitCalc.equal_split(parts))}})
		if i % 10 == 0:
			sets.append({"f": {"fin": {"from": ms[i % 5], "to": ms[(i + 1) % 5], "amount": rng.randi_range(1, 5000), "currency": "USD"}}})
	var net2 := Balances.net_by_currency(exps, sets)
	var acc := {}
	for t in Balances.pairwise(exps, sets):
		acc[t.from] = int(acc.get(t.from, 0)) - t.amount
		acc[t.to] = int(acc.get(t.to, 0)) + t.amount
	for m in ms:
		eq(int(acc.get(m, 0)), int(net2.USD.get(m, 0)), "random pairwise consistent")


func test_simplify() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 3
	for trial in 200:
		var n := rng.randi_range(2, 9)
		var net := {}
		var sum := 0
		for i in n - 1:
			var v := rng.randi_range(-100000, 100000)
			net["m%d" % i] = v
			sum += v
		net["m%d" % (n - 1)] = -sum
		var ts := Simplify.transfers(net)
		check(ts.size() <= n - 1, "at most n-1 transfers")
		var after := net.duplicate()
		for t in ts:
			check(t.amount > 0, "positive transfer")
			after[t.from] += t.amount
			after[t.to] -= t.amount
		for m in after:
			check(after[m] == 0, "settles everyone")
		eq(Simplify.transfers(net), ts, "deterministic")


func test_schema_validation() -> void:
	var h := HLC.new("d")
	var gid := Uuid7.generate()
	var scope := Schema.group_scope(gid)
	var op := Schema.make_op(scope, "group", gid, {"name": "Trip", "default_currency": "EUR"}, h.tick())
	eq(Schema.validate_op(op), "")
	op.set["name"] = ""
	eq(Schema.validate_op(op), "name:too_short")
	op.set["name"] = "Trip"
	op.set["bogus"] = 1
	eq(Schema.validate_op(op), "unknown_field:bogus")
	var wrong := Schema.make_op(scope, "group", Uuid7.generate(), {"name": "x"}, h.tick())
	eq(Schema.validate_op(wrong), "entity_id_must_match_scope")
	var prof := Schema.make_op(scope, "profile", gid, {"display_name": "x"}, h.tick())
	eq(Schema.validate_op(prof), "type_not_allowed_in_scope")
	check(Schema.is_valid_date("2024-02-29"), "leap day")
	check(not Schema.is_valid_date("2023-02-29"), "not leap")
	check(not Schema.is_valid_date("2023-13-01"), "bad month")
	eq(Schema.validate_receipt({"sha256": "a".repeat(64), "mime": "image/jpeg", "size": 1000, "w": 10, "h": 10}), "")
	eq(Schema.validate_receipt({"sha256": "A".repeat(64), "mime": "image/jpeg", "size": 1000, "w": 10, "h": 10}), "bad_sha256")
	eq(Schema.validate_settlement_fin({"from": A, "to": A, "amount": 5, "currency": "USD"}), "bad_members")


func test_usernames() -> void:
	eq(Schema.normalize_username("Alice"), "alice", "lower-cased")
	eq(Schema.normalize_username("  @Bob_99 "), "bob_99", "trimmed, @ dropped")
	eq(Schema.normalize_username("ann.lee"), "ann.lee")
	eq(Schema.normalize_username("abc"), "abc", "3 is enough")
	eq(Schema.normalize_username("a".repeat(20)), "a".repeat(20), "20 is the max")
	for bad in ["ab", "a".repeat(21), "has space", "_lead", ".lead", "trail.", "two..dots", "émile", "a-b", "", "@", null, 42]:
		eq(Schema.normalize_username(bad), "", "rejects %s" % str(bad))
	eq(Schema.username_query("@Al"), "al", "search prefix")
	eq(Schema.username_query("_"), "_", "a prefix may be any allowed character")
	eq(Schema.username_query("a b"), "", "not searchable")
	eq(Schema.suggest_username("Ann.Lee+work@gmail.com"), "ann.lee", "from email")
	eq(Schema.suggest_username("__Mr..Big__@x.com"), "mr.big__", "cleaned up")
	eq(Schema.suggest_username("x@y.z"), "", "too short to suggest")


func test_recurrence_dates() -> void:
	eq(Recurrence.occurrence("2026-01-31", "month", 0), "2026-01-31", "k = 0 is the start")
	eq(Recurrence.occurrence("2026-01-31", "month", 1), "2026-02-28", "31st -> end of February")
	eq(Recurrence.occurrence("2026-01-31", "month", 2), "2026-03-31", "and back to the 31st")
	eq(Recurrence.occurrence("2026-11-15", "month", 3), "2027-02-15", "over the year end")
	eq(Recurrence.occurrence("2024-02-29", "year", 1), "2025-02-28", "29 Feb in other years")
	eq(Recurrence.occurrence("2024-02-29", "year", 4), "2028-02-29", "and on leap years")
	eq(Recurrence.occurrence("2026-12-28", "week", 1), "2027-01-04", "weekly over the year end")
	eq(Recurrence.dates_until("2026-09-10", "month", "2026-11-30"), ["2026-09-10", "2026-10-10", "2026-11-10"], "due dates")
	eq(Recurrence.dates_until("2026-12-01", "month", "2026-11-30"), [], "starting in the future: nothing due")
	eq(Recurrence.dates_until("2020-01-01", "week", "2026-11-30").size(), Recurrence.MAX_PER_RUN, "catch-up is capped")
	eq(Recurrence.next_after("2026-09-10", "month", "2026-11-30"), "2026-12-10", "next one")
	var id := Recurrence.occurrence_id("01a00000-0000-7000-8000-000000000001", "2026-10-10")
	check(Uuid7.is_valid(id), "occurrence ids are valid ids")
	eq(id, Recurrence.occurrence_id("01a00000-0000-7000-8000-000000000001", "2026-10-10"), "and always the same")


func test_fx_conversion() -> void:
	var fx := {"date": "2026-11-27", "base": "EUR", "rates": {"USD": 1.1, "JPY": 160, "GBP": 0.8}}
	eq(Fx.exchange(1000, "EUR", "USD", fx), 1100, "€10 -> $11")
	eq(Fx.exchange(1100, "USD", "EUR", fx), 1000, "and back")
	eq(Fx.exchange(1000, "EUR", "JPY", fx), 1600, "no decimals in yen")
	eq(Fx.exchange(800, "GBP", "USD", fx), 1100, "between two non-base currencies")
	eq(Fx.exchange(500, "USD", "USD", fx), 500, "same currency")
	eq(Fx.exchange(100, "KWD", "EUR", fx), null, "no rate: null")
	eq(Fx.total({"EUR": 1000, "USD": -550, "KWD": 100}, "EUR", fx), {"value": 500, "missing": ["KWD"]}, "total, with what couldn't be counted")


func test_protocol_normalizes_numbers() -> void:
	var msg: Dictionary = Protocol.decode('{"a": 5, "b": [1, 2.5, {"c": 123456789012}], "d": "x"}')
	eq(typeof(msg.a), TYPE_INT, "int restored")
	eq(typeof(msg.b[1]), TYPE_FLOAT, "real float kept")
	eq(msg.b[2].c, 123456789012, "big int")
	check(Protocol.decode("{not json") == null, "malformed -> null")
	eq(Protocol.canonical({"b": 1, "a": 2}), Protocol.canonical({"a": 2, "b": 1}), "canonical sorts keys")

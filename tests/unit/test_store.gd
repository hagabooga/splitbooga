extends TestCase
## LocalStore persistence: snapshot + journal replay, torn writes, overlay.

var dir := ""


func _new_dir() -> String:
	dir = "user://test_runs/store_%d_%d" % [Time.get_ticks_usec(), randi() % 10000]
	return dir


func cleanup() -> void:
	if dir != "":
		IntegrationCase.rm_rf(dir)


func _group_ops(h: HLC) -> Array:
	var gid := Uuid7.generate()
	var scope := Schema.group_scope(gid)
	return [
		Schema.make_op(scope, "group", gid, {"name": "G", "default_currency": "USD"}, h.tick()),
		Schema.make_op(scope, "member", Uuid7.generate(), {"display_name": "Me", "email": "me@example.com"}, h.tick()),
	]


func test_reopen_restores_everything() -> void:
	var d := _new_dir()
	var h := HLC.new("dev")
	var s := LocalStore.new()
	s.open(d)
	var ops := _group_ops(h)
	for op in ops:
		s.add_op(op)
	# Server confirms the group with a newer name; the member stays pending.
	var row := Merge.new_row(ops[0].id, "group", ops[0].scope)
	Merge.apply_op(row, ops[0])
	Merge.apply_op(row, {"set": {"name": "G (server)"}, "hlc": h.tick()})
	row.seq = 7
	s.apply_pull(ops[0].scope, [row], [{"seq": 7, "kind": "create"}], 7)
	s.ack([ops[0].op_id])
	var before := Protocol.canonical(s.view)

	var s2 := LocalStore.new()
	s2.open(d)
	eq(Protocol.canonical(s2.view), before, "same view after reopen (journal replay)")
	eq(s2.cursors, {ops[0].scope: 7}, "cursor restored")
	eq(s2.pending_count(), 1, "one op still pending")
	eq(Merge.value(s2.get_row(ops[0].id), "name"), "G (server)", "confirmed value")
	check(s2.get_row(ops[1].id).pending, "member marked pending")

	s2.compact()
	var s3 := LocalStore.new()
	s3.open(d)
	eq(Protocol.canonical(s3.view), before, "same view after snapshot")
	check(s3.max_stamp() >= ops[1].hlc, "clock restorable from data")


func test_new_server_database_resets_confirmed_data() -> void:
	var d := _new_dir()
	var h := HLC.new("dev")
	var s := LocalStore.new()
	s.open(d)
	s.bind_server("server-A")
	var ops := _group_ops(h)
	var row := Merge.new_row(ops[0].id, "group", ops[0].scope)
	Merge.apply_op(row, ops[0])
	s.apply_pull(ops[0].scope, [row], [{"seq": 1}], 9)
	s.add_op(ops[1])
	s.bind_server("server-A")
	eq(s.cursors, {ops[0].scope: 9}, "same server: nothing changes")
	s.bind_server("server-B")
	eq(s.cursors, {}, "new server: cursors reset (download everything again)")
	check(s.confirmed.is_empty(), "old server's data dropped")
	eq(s.pending_count(), 1, "unsynced local changes kept")
	var s2 := LocalStore.new()
	s2.open(d)
	eq(s2.server_id, "server-B", "server id persisted")
	eq(s2.cursors, {}, "reset persisted")


func test_torn_journal_line_is_ignored() -> void:
	var d := _new_dir()
	var h := HLC.new("dev")
	var s := LocalStore.new()
	s.open(d)
	var ops := _group_ops(h)
	s.add_op(ops[0])
	var f := FileAccess.open(d.path_join("journal.log"), FileAccess.READ_WRITE)
	f.seek_end()
	f.store_string('{"k":"op","op":{"op_id":"trunc')  # crash mid-write
	f.close()
	var s2 := LocalStore.new()
	s2.open(d)
	eq(s2.pending_count(), 1, "good entries kept, torn line dropped")
	s2.add_op(ops[1])
	eq(s2.pending_count(), 2, "store still writable after a torn line")


func test_overlay_respects_newer_server_value() -> void:
	var d := _new_dir()
	var h := HLC.new("dev")
	var other := HLC.new("zzz")
	var s := LocalStore.new()
	s.open(d)
	var ops := _group_ops(h)
	var row := Merge.new_row(ops[0].id, "group", ops[0].scope)
	Merge.apply_op(row, ops[0])
	s.apply_pull(ops[0].scope, [row], [], 1)
	# Local pending rename, then the server reports a newer rename from another device.
	var mine := Schema.make_op(ops[0].scope, "group", ops[0].id, {"name": "Mine"}, h.tick())
	s.add_op(mine)
	eq(Merge.value(s.get_row(ops[0].id), "name"), "Mine", "pending rename shown")
	other.observe(mine.hlc)
	var newer := row.duplicate(true)
	Merge.apply_op(newer, {"set": {"name": "Theirs"}, "hlc": other.tick()})
	s.apply_pull(ops[0].scope, [newer], [], 2)
	eq(Merge.value(s.get_row(ops[0].id), "name"), "Theirs", "overlay predicts the server: newer remote wins")
	s.remove_scope(ops[0].scope)
	check(s.get_row(ops[0].id).is_empty(), "removed scope purged")
	eq(s.pending_count(), 0, "its pending ops dropped too")

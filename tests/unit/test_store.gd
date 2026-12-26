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


## Once the server has taken a change, it stays in view without waiting for
## the pull that brings the server's copy (offline, that pull may be far off).
func test_accepted_changes_stay_until_the_pull() -> void:
	var d := _new_dir()
	var h := HLC.new("dev")
	var s := LocalStore.new()
	s.open(d)
	var ops := _group_ops(h)
	for op in ops:
		s.add_op(op)
	var rename := Schema.make_op(ops[0].scope, "group", ops[0].id, {"name": "G2"}, h.tick())
	s.add_op(rename)
	var seen := []
	var watch := func(_scopes):
		var r := s.get_row(ops[0].id)
		seen.append("gone" if r.is_empty() else str(Merge.value(r, "name")))
	s.changed.connect(watch)
	s.ack([ops[0].op_id, rename.op_id])
	s.reject([ops[1].op_id])
	s.changed.disconnect(watch)  # (it holds the store: a cycle otherwise)
	eq(seen, ["G2", "G2"], "never gone or back to an old name")
	var g := s.get_row(ops[0].id)
	check(not g.is_empty() and not g.pending, "accepted: shown, not pending")
	eq(Merge.value(g, "name"), "G2")
	check(s.get_row(ops[1].id).is_empty(), "the refused one is gone")
	var again := LocalStore.new()
	again.open(d)
	eq(Protocol.canonical(again.view), Protocol.canonical(s.view), "the same after a restart (journal)")
	# The server's copy then merges in: the same stamps change nothing; newer ones win.
	var server_row := Merge.new_row(ops[0].id, "group", ops[0].scope)
	Merge.apply_op(server_row, ops[0])
	Merge.apply_op(server_row, rename)
	server_row.seq = 3
	s.apply_pull(ops[0].scope, [server_row], [], 3)
	eq(Merge.value(s.get_row(ops[0].id), "name"), "G2", "pull agrees")
	Merge.apply_op(server_row, {"set": {"name": "G3"}, "hlc": h.tick()})
	s.apply_pull(ops[0].scope, [server_row], [], 4)
	eq(Merge.value(s.get_row(ops[0].id), "name"), "G3", "someone's newer change wins")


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

## Signed in before the app was renamed (session saved with the old name in
## its key): still signed in, and saved again under the new key.
func test_session_from_before_the_rename() -> void:
	var d := _new_dir()
	var old := Session.new()
	old.load_or_init(d)
	var f := FileAccess.open_encrypted_with_pass(d.path_join(Session.OLD_FILE), FileAccess.WRITE, old._key(Session.OLD_APP_ID))
	f.store_var({"user": {"id": "u1", "username": "ann"}, "access": "a", "refresh": "r"}, false)
	f.close()
	var s := Session.new()
	s.load_or_init(d)
	check(s.signed_in(), "still signed in")
	eq(s.username(), "ann", "same account")
	check(not FileAccess.file_exists(d.path_join(Session.OLD_FILE)), "the old file is gone")
	var again := Session.new()
	again.load_or_init(d)
	eq(again.username(), "ann", "saved again under the new name and key")

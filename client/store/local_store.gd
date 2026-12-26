class_name LocalStore
extends RefCounted
## Offline-first client store, pure GDScript (works the same on Android, iOS
## and Web, where user:// is backed by IndexedDB).
##
##   confirmed  rows as last returned by the server (id -> row)
##   outbox     local ops not yet acknowledged, in order
##   view       confirmed + pending ops applied on top (what the UI shows)
##
## Persistence = snapshot.bin (store_var) + journal.log (JSON lines of events
## since that snapshot). Startup loads the snapshot and replays the journal.

signal changed(scopes: Array)

const SNAPSHOT_VERSION := 1
const COMPACT_AFTER := 300
const ACTIVITY_KEEP := 300

var dir := ""
var confirmed := {}      # id -> row
var outbox := []         # ops
var cursors := {}        # scope -> int
var activity := {}       # scope -> Array of activity rows (oldest first)
var view := {}           # id -> row (with "pending": bool)
var server_id := ""      # which server database the confirmed data came from

var _ops_by_entity := {} # id -> Array of ops (outbox order)
var _scope_ids := {}     # scope -> {id: true} for view rows
var _journal: Journal
var _gen := 0


func open(p_dir: String) -> void:
	dir = p_dir
	DirAccess.make_dir_recursive_absolute(dir)
	_journal = Journal.new(dir.path_join("journal.log"))
	var snap_path := dir.path_join("snapshot.bin")
	if FileAccess.file_exists(snap_path):
		var f := FileAccess.open(snap_path, FileAccess.READ)
		var data: Variant = f.get_var(false) if f else null
		if f:
			f.close()
		if data is Dictionary and data.get("version") == SNAPSHOT_VERSION:
			_gen = int(data.gen)
			confirmed = data.confirmed
			outbox = data.outbox
			cursors = data.cursors
			activity = data.activity
			server_id = str(data.get("server_id", ""))
	var entries := _journal.read_entries(_gen)
	if entries.is_empty() and not FileAccess.file_exists(_journal.path):
		_journal.reset(_gen)
	for e in entries:
		_apply(e)
	_rebuild_view()
	if _journal.count > COMPACT_AFTER:
		compact()


# ================================================================ writes

func add_op(op: Dictionary) -> void:
	_record({"k": "op", "op": op})
	_emit([op.scope])


func ack(op_ids: Array) -> void:
	if op_ids.is_empty():
		return
	_emit(_record({"k": "ack", "ids": op_ids}))


func reject(op_ids: Array) -> void:
	if op_ids.is_empty():
		return
	_emit(_record({"k": "rej", "ids": op_ids}))


func restamp(op_id: String, hlc: String) -> void:
	_emit(_record({"k": "restamp", "id": op_id, "hlc": hlc}))


func apply_pull(scope: String, rows: Array, act: Array, cursor: int) -> void:
	_record({"k": "pull", "scope": scope, "rows": rows, "act": act, "cursor": cursor})
	_emit([scope])


func remove_scope(scope: String) -> void:
	_record({"k": "rm", "scope": scope})
	_emit([scope])


## Called with the server's database id at every connect. If it differs from
## the one our data came from (server wiped or replaced), drop everything the
## old server confirmed and download again. Unsynced local changes are kept
## and pushed to the new server.
func bind_server(id: String) -> void:
	if id == "" or id == server_id:
		return
	_emit(_record({"k": "server", "id": id, "reset": server_id != ""}))


## Writes the whole state as a new snapshot generation and clears the journal.
func compact() -> void:
	_gen += 1
	var data := {
		"version": SNAPSHOT_VERSION, "gen": _gen, "confirmed": confirmed,
		"outbox": outbox, "cursors": cursors, "activity": activity, "server_id": server_id,
	}
	var tmp := dir.path_join("snapshot.tmp")
	var snap := dir.path_join("snapshot.bin")
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		push_error("store: cannot write snapshot in %s" % dir)
		_gen -= 1
		return
	f.store_var(data, false)
	f.close()
	if DirAccess.rename_absolute(tmp, snap) != OK:
		DirAccess.remove_absolute(snap)
		DirAccess.rename_absolute(tmp, snap)
	# A crash right here is safe: the old journal has a stale generation
	# header and is ignored on the next start.
	_journal.reset(_gen)


# ================================================================ reads

func get_row(id: String) -> Dictionary:
	return view.get(id, {})


func rows_in(scope: String, type: String) -> Array:
	var out := []
	for id in _scope_ids.get(scope, {}):
		var row: Dictionary = view[id]
		if row.type == type:
			out.append(row)
	return out


func group_scopes() -> Array:
	var out := []
	for scope in _scope_ids:
		if Schema.scope_kind(scope) == "g" and view.has(Schema.scope_id(scope)):
			out.append(scope)
	return out


func pending_count() -> int:
	return outbox.size()


func is_pending(id: String) -> bool:
	return _ops_by_entity.has(id)


## Highest HLC stamp anywhere in local data (to restore the clock on start).
func max_stamp() -> String:
	var best := ""
	for id in confirmed:
		var s := Merge.max_stamp(confirmed[id])
		if s > best:
			best = s
	for op in outbox:
		if op.hlc > best:
			best = op.hlc
	return best


# ================================================================ internals

## Appends to the journal, applies, and returns the affected scopes.
func _record(entry: Dictionary) -> Array:
	_journal.append(entry)
	var scopes := _apply(entry, true)
	if _journal.count > COMPACT_AFTER:
		compact()
	return scopes


## Applies one journal entry to memory. With `live`, also refreshes the view
## for the touched entities. Returns the affected scopes.
func _apply(e: Dictionary, live: bool = false) -> Array:
	var touched_ids := {}
	var scopes := {}
	match e.get("k"):
		"op":
			var op: Dictionary = e.op
			for o in outbox:
				if o.op_id == op.op_id:
					return []
			outbox.append(op)
			touched_ids[op.id] = true
			scopes[op.scope] = true
		"ack", "rej":
			var ids := {}
			for i in e.ids:
				ids[i] = true
			var keep := []
			for o in outbox:
				if ids.has(o.op_id):
					touched_ids[o.id] = true
					scopes[o.scope] = true
					if e.k == "ack":
						_fold(o)
				else:
					keep.append(o)
			outbox = keep
		"restamp":
			for o in outbox:
				if o.op_id == e.id:
					o.hlc = e.hlc
					touched_ids[o.id] = true
					scopes[o.scope] = true
		"pull":
			var scope: String = e.scope
			scopes[scope] = true
			for incoming in e.rows:
				var cur: Variant = confirmed.get(incoming.id)
				if cur == null:
					confirmed[incoming.id] = Merge.copy_row(incoming)
				else:
					Merge.merge_row(cur, incoming)
				touched_ids[incoming.id] = true
			if not e.act.is_empty():
				var list: Array = activity.get(scope, [])
				list.append_array(e.act)
				if list.size() > ACTIVITY_KEEP:
					list = list.slice(list.size() - ACTIVITY_KEEP)
				activity[scope] = list
			cursors[scope] = maxi(int(cursors.get(scope, 0)), int(e.cursor))
		"server":
			if e.get("reset", false):
				for id in confirmed:
					touched_ids[id] = true
					scopes[confirmed[id].scope] = true
				confirmed = {}
				cursors = {}
				activity = {}
			server_id = str(e.id)
		"rm":
			var scope: String = e.scope
			scopes[scope] = true
			cursors.erase(scope)
			activity.erase(scope)
			for id in confirmed.keys():
				if confirmed[id].scope == scope:
					confirmed.erase(id)
					touched_ids[id] = true
			var keep := []
			for o in outbox:
				if o.scope == scope:
					touched_ids[o.id] = true
				else:
					keep.append(o)
			outbox = keep
	if live:
		_reindex_ops()
		for id in touched_ids:
			_recompute(id)
	return scopes.keys()


## The server took this op: it's part of the confirmed state from now on, as
## the server merged it the same way. (Otherwise a new expense would vanish,
## and an edit would undo itself, until the next pull brings the server's
## copy, which merges in on top; offline, that could be a long while.)
func _fold(op: Dictionary) -> void:
	var row: Variant = confirmed.get(op.id)
	if row == null:
		row = Merge.new_row(op.id, op.type, op.scope)
		confirmed[op.id] = row
	Merge.apply_op(row, op)


func _rebuild_view() -> void:
	view.clear()
	_scope_ids.clear()
	_reindex_ops()
	var ids := {}
	for id in confirmed:
		ids[id] = true
	for id in _ops_by_entity:
		ids[id] = true
	for id in ids:
		_recompute(id)


func _reindex_ops() -> void:
	_ops_by_entity.clear()
	for op in outbox:
		if not _ops_by_entity.has(op.id):
			_ops_by_entity[op.id] = []
		_ops_by_entity[op.id].append(op)


func _recompute(id: String) -> void:
	var base: Variant = confirmed.get(id)
	var ops: Array = _ops_by_entity.get(id, [])
	var old: Variant = view.get(id)
	if old != null:
		_scope_ids.get(old.scope, {}).erase(id)
	if base == null and ops.is_empty():
		view.erase(id)
		return
	var row: Dictionary = Merge.copy_row(base) if base != null else Merge.new_row(id, ops[0].type, ops[0].scope)
	for op in ops:
		Merge.apply_op(row, op)
	row["pending"] = not ops.is_empty()
	view[id] = row
	if not _scope_ids.has(row.scope):
		_scope_ids[row.scope] = {}
	_scope_ids[row.scope][id] = true


func _emit(scopes: Array) -> void:
	if not scopes.is_empty():
		changed.emit(scopes)

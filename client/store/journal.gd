class_name Journal
extends RefCounted
## Append-only JSON-lines log of store events since the last snapshot.
## The first line is a header {"k":"gen","gen":N} that ties the journal to the
## snapshot generation it extends; a journal from another generation is
## ignored. A torn last line (crash mid-write) is ignored on replay.
## The file is opened and closed per append, which also flushes it to
## IndexedDB on web builds.

var path: String
var count := 0


func _init(p_path: String) -> void:
	path = p_path


## Returns the entries for generation `gen` ([] if the file belongs to another one).
func read_entries(gen: int) -> Array:
	var out := []
	if not FileAccess.file_exists(path):
		return out
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return out
	var first := true
	while not f.eof_reached():
		var line := f.get_line()
		if line.strip_edges().is_empty():
			continue
		var e: Variant = Protocol.decode(line)
		if not (e is Dictionary):
			break  # torn write: everything after it is unreliable
		if first:
			first = false
			if e.get("k") != "gen" or e.get("gen") != gen:
				f.close()
				return []
			continue
		out.append(e)
	f.close()
	count = out.size()
	return out


func append(entry: Dictionary) -> void:
	var f: FileAccess
	if FileAccess.file_exists(path):
		f = FileAccess.open(path, FileAccess.READ_WRITE)
	if f == null:
		reset(0)
		f = FileAccess.open(path, FileAccess.READ_WRITE)
	if f == null:
		push_error("journal: cannot open %s" % path)
		return
	f.seek_end()
	f.store_line(JSON.stringify(entry))
	f.close()
	count += 1


func reset(gen: int) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("journal: cannot create %s" % path)
		return
	f.store_line(JSON.stringify({"k": "gen", "gen": gen}))
	f.close()
	count = 0

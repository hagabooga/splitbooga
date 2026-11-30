class_name Merge
extends RefCounted
## Last-writer-wins merge, per field register, ordered by HLC stamp.
## Rows: {"id", "type", "scope", "f": {field: value}, "c": {field: hlc}, "seq": int}
## Both operations are idempotent and commutative, so replaying or reordering
## ops / pulled rows always converges to the same state.


static func new_row(id: String, type: String, scope: String) -> Dictionary:
	return {"id": id, "type": type, "scope": scope, "f": {}, "c": {}, "seq": 0}


## Applies an op's field writes where the op's stamp is newer. Returns changed fields.
static func apply_op(row: Dictionary, op: Dictionary) -> Array:
	var changed := []
	var stamp: String = op.hlc
	for field in op.set:
		var cur: String = row.c.get(field, "")
		if stamp > cur:
			row.f[field] = _copy(op.set[field])
			row.c[field] = stamp
			changed.append(field)
	return changed


## Merges another copy of the same entity field-by-field. Returns changed fields.
static func merge_row(into: Dictionary, incoming: Dictionary) -> Array:
	var changed := []
	for field in incoming.c:
		var theirs: String = incoming.c[field]
		var ours: String = into.c.get(field, "")
		if theirs > ours:
			into.f[field] = _copy(incoming.f.get(field))
			into.c[field] = theirs
			changed.append(field)
	into.seq = maxi(int(into.get("seq", 0)), int(incoming.get("seq", 0)))
	return changed


## Field value with schema default fallback.
static func value(row: Dictionary, field: String) -> Variant:
	if row.f.has(field):
		return row.f[field]
	return Schema.default_of(row.type, field)


## Highest HLC stamp in a row (to keep the local clock ahead of what we've seen).
static func max_stamp(row: Dictionary) -> String:
	var best := ""
	for field in row.c:
		if row.c[field] > best:
			best = row.c[field]
	return best


static func copy_row(row: Dictionary) -> Dictionary:
	return row.duplicate(true)


static func _copy(v: Variant) -> Variant:
	if v is Dictionary or v is Array:
		return v.duplicate(true)
	return v

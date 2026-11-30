class_name BlobQueue
extends Node
## Receipt photos on the device: a content-addressed cache (<dir>/<sha256>)
## plus an upload queue saved to disk, so photos attached offline upload
## later, even after an app restart. Uploads resume where they stopped.

signal queue_changed
signal uploaded(sha256: String)

const RETRY_MS := 10_000

var dir := ""
var sync: SyncEngine
var _pending: Array = []   # [{"sha256", "mime", "size"}]
var _busy := false
var _next_try_ms := 0


func setup(p_dir: String, p_sync: SyncEngine) -> void:
	dir = p_dir
	sync = p_sync
	DirAccess.make_dir_recursive_absolute(dir)
	_load()


func pending_count() -> int:
	return _pending.size()


func is_pending(sha: String) -> bool:
	for p in _pending:
		if p.sha256 == sha:
			return true
	return false


func has_local(sha: String) -> bool:
	return FileAccess.file_exists(path_for(sha))


func path_for(sha: String) -> String:
	return dir.path_join(sha)


func read_local(sha: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(path_for(sha)) if has_local(sha) else PackedByteArray()


## Stores prepared bytes locally and queues them for upload. Returns sha256.
func add_local(bytes: PackedByteArray, mime: String) -> String:
	var sha := Receipts.sha256_hex(bytes)
	if not has_local(sha):
		_write_atomic(path_for(sha), bytes)
	if not is_pending(sha):
		_pending.append({"sha256": sha, "mime": mime, "size": bytes.size()})
		_save()
		queue_changed.emit()
	_next_try_ms = 0
	return sha


## Local bytes, or downloads them (needs a signed-in connection).
## Returns an empty array when unavailable (offline, not uploaded yet, no access).
func fetch(sha: String) -> PackedByteArray:
	if has_local(sha):
		return read_local(sha)
	if sync == null or not _authed():
		return PackedByteArray()
	var got := PackedByteArray()
	while true:
		var r: Dictionary = await sync.rpc.request(Protocol.BLOB_GET, {"sha256": sha, "offset": got.size()})
		if not r.ok:
			return PackedByteArray()
		got.append_array(Marshalls.base64_to_raw(r.r.data))
		if r.r.eof:
			break
	if Receipts.sha256_hex(got) != sha:
		return PackedByteArray()
	_write_atomic(path_for(sha), got)
	return got


func _process(_delta: float) -> void:
	if _busy or _pending.is_empty() or sync == null or not _authed():
		return
	if Time.get_ticks_msec() < _next_try_ms:
		return
	_upload_next()


func _authed() -> bool:
	return sync.state == SyncEngine.State.LIVE or sync.state == SyncEngine.State.SYNCING


func _upload_next() -> void:
	_busy = true
	var item: Dictionary = _pending[0]
	var done: bool = await _upload(item)
	_busy = false
	if done:
		_pending.erase(item)
		_save()
		queue_changed.emit()
		uploaded.emit(item.sha256)
	else:
		_next_try_ms = Time.get_ticks_msec() + RETRY_MS


## true = finished (uploaded, or permanently impossible); false = retry later.
func _upload(item: Dictionary) -> bool:
	var sha: String = item.sha256
	var bytes := read_local(sha)
	if bytes.is_empty():
		return true
	var rpc: RpcClient = sync.rpc
	var b: Dictionary = await rpc.request(Protocol.BLOB_BEGIN, {"sha256": sha, "size": bytes.size(), "mime": item.mime})
	if not b.ok:
		return str(b.e.get("code", "")).begins_with("bad_")
	if b.r.get("complete", false):
		return true
	var offset := int(b.r.have)
	while offset < bytes.size():
		var piece := bytes.slice(offset, offset + Protocol.BLOB_CHUNK_BYTES)
		var c: Dictionary = await rpc.request(Protocol.BLOB_CHUNK, {"sha256": sha, "offset": offset, "data": Marshalls.raw_to_base64(piece)})
		if not c.ok:
			return false
		offset = int(c.r.have)
	var e: Dictionary = await rpc.request(Protocol.BLOB_END, {"sha256": sha})
	if not e.ok:
		return e.e.get("code") == "hash_mismatch"
	return true


func _load() -> void:
	_pending = []
	var path := dir.path_join("pending.json")
	if FileAccess.file_exists(path):
		var data: Variant = Protocol.decode(FileAccess.get_file_as_string(path))
		if data is Array:
			for p in data:
				if p is Dictionary and Schema.is_sha256_hex(p.get("sha256")):
					_pending.append(p)


func _save() -> void:
	_write_atomic(dir.path_join("pending.json"), JSON.stringify(_pending).to_utf8_buffer())


static func _write_atomic(path: String, bytes: PackedByteArray) -> void:
	var tmp := path + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		push_error("blob cache: cannot write %s" % tmp)
		return
	f.store_buffer(bytes)
	f.close()
	if DirAccess.rename_absolute(tmp, path) != OK:
		DirAccess.remove_absolute(path)
		DirAccess.rename_absolute(tmp, path)

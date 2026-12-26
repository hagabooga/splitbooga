class_name BlobStore
extends RefCounted
## Receipt images, content-addressed by SHA-256 and stored on disk:
##   <data>/blobs/<aa>/<sha256>      finished files
##   <data>/blobs/tmp/<sha256>.part  resumable uploads in progress
## Upload: begin -> chunk* -> end (server re-hashes before accepting).
## Download: only for users who are active members of a group with an
## expense that references the blob.

var db: ServerDB
var root: String
var quota_bytes := 200 * 1024 * 1024   # total photo bytes per uploader
var max_pending := 20                  # unfinished uploads per uploader

const STALE_UPLOAD_S := 24 * 3600      # unfinished uploads are dropped after this
const ORPHAN_GRACE_S := 7 * 86400      # finished photos no expense uses, after this


func _init(p_db: ServerDB, data_dir: String) -> void:
	db = p_db
	root = data_dir.path_join("blobs")
	DirAccess.make_dir_recursive_absolute(root.path_join("tmp"))


func begin(uid: String, p: Dictionary) -> Dictionary:
	var sha: Variant = p.get("sha256")
	var size: Variant = p.get("size")
	var mime: Variant = p.get("mime")
	if not Schema.is_sha256_hex(sha):
		return {"__err": "bad_sha256"}
	if not (size is int) or size <= 0 or size > Schema.MAX_RECEIPT_BYTES:
		return {"__err": "bad_size"}
	if not (mime is String) or not Schema.RECEIPT_MIMES.has(mime):
		return {"__err": "bad_mime"}
	var b := db.get_blob(sha)
	if not b.is_empty() and int(b["complete"]) == 1:
		return {"have": int(b["size"]), "complete": true}
	if not b.is_empty() and int(b["size"]) != size:
		# Declared size changed: restart the upload.
		db.delete_blob(sha)
		DirAccess.remove_absolute(_part(sha))
		b = {}
	if b.is_empty():
		if db.blob_bytes_for(uid) + size > quota_bytes:
			return {"__err": "quota_exceeded", "__msg": "photo storage limit reached"}
		if db.pending_blob_count(uid) >= max_pending:
			return {"__err": "too_many_uploads"}
	db.upsert_pending_blob(sha, size, mime, uid)
	return {"have": _file_len(_part(sha)), "complete": false}


func chunk(uid: String, p: Dictionary) -> Dictionary:
	var sha: Variant = p.get("sha256")
	var offset: Variant = p.get("offset")
	var data: Variant = p.get("data")
	if not Schema.is_sha256_hex(sha) or not (offset is int) or not (data is String):
		return {"__err": "bad_request"}
	var b := db.get_blob(sha)
	if b.is_empty() or int(b["complete"]) == 1:
		return {"__err": "no_upload"}
	var have := _file_len(_part(sha))
	if offset != have:
		return {"have": have}  # client resumes from the server's offset
	var bytes := Marshalls.base64_to_raw(data)
	if bytes.is_empty() or bytes.size() > Protocol.BLOB_CHUNK_BYTES or have + bytes.size() > int(b["size"]):
		return {"__err": "bad_chunk"}
	var f := FileAccess.open(_part(sha), FileAccess.READ_WRITE if FileAccess.file_exists(_part(sha)) else FileAccess.WRITE)
	if f == null:
		return {"__err": "io_error"}
	f.seek_end()
	f.store_buffer(bytes)
	f.close()
	return {"have": have + bytes.size()}


func finish(uid: String, p: Dictionary) -> Dictionary:
	var sha: Variant = p.get("sha256")
	if not Schema.is_sha256_hex(sha):
		return {"__err": "bad_sha256"}
	var b := db.get_blob(sha)
	if b.is_empty():
		return {"__err": "no_upload"}
	if int(b["complete"]) == 1:
		return {"complete": true}
	var part := _part(sha)
	if _file_len(part) != int(b["size"]):
		return {"__err": "incomplete", "have": _file_len(part)}
	if file_sha256(part) != sha:
		DirAccess.remove_absolute(part)
		db.delete_blob(sha)
		return {"__err": "hash_mismatch"}
	if not ImageInfo.is_acceptable(FileAccess.get_file_as_bytes(part), str(b["mime"])):
		DirAccess.remove_absolute(part)
		db.delete_blob(sha)
		return {"__err": "not_a_photo"}
	var final_path := _final(sha)
	DirAccess.make_dir_recursive_absolute(final_path.get_base_dir())
	if DirAccess.rename_absolute(part, final_path) != OK:
		return {"__err": "io_error"}
	db.complete_blob(sha)
	return {"complete": true}


func get_chunk(uid: String, p: Dictionary) -> Dictionary:
	var sha: Variant = p.get("sha256")
	var offset: Variant = p.get("offset", 0)
	if not Schema.is_sha256_hex(sha) or not (offset is int) or offset < 0:
		return {"__err": "bad_request"}
	var b := db.get_blob(sha)
	if b.is_empty() or int(b["complete"]) != 1:
		return {"__err": "not_found"}
	if not db.blob_visible_to(sha, uid):
		return {"__err": "forbidden"}
	var f := FileAccess.open(_final(sha), FileAccess.READ)
	if f == null:
		return {"__err": "not_found"}
	var size := f.get_length()
	f.seek(mini(offset, size))
	var bytes := f.get_buffer(Protocol.BLOB_CHUNK_BYTES)
	f.close()
	return {
		"data": Marshalls.raw_to_base64(bytes), "offset": offset, "size": size,
		"mime": str(b["mime"]), "eof": offset + bytes.size() >= size,
	}


## Deletes stale unfinished uploads and photos that no expense references.
func prune() -> void:
	var now := int(Time.get_unix_time_from_system())
	for sha in db.stale_blobs(now - STALE_UPLOAD_S, now - ORPHAN_GRACE_S):
		DirAccess.remove_absolute(_part(sha))
		DirAccess.remove_absolute(_final(sha))
		db.delete_blob(sha)


static func file_sha256(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	while f.get_position() < f.get_length():
		ctx.update(f.get_buffer(65536))
	f.close()
	return ctx.finish().hex_encode()


func _part(sha: String) -> String:
	return root.path_join("tmp").path_join(sha + ".part")


func _final(sha: String) -> String:
	return root.path_join(sha.substr(0, 2)).path_join(sha)


static func _file_len(path: String) -> int:
	if not FileAccess.file_exists(path):
		return 0
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return 0
	var n := f.get_length()
	f.close()
	return n

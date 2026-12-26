class_name Backup
extends RefCounted
## Daily encrypted backups of the server's data (database + receipt photos).
##
## create(): a consistent copy of the live database (SQLite online backup),
## plus every finished photo, zipped and then encrypted with a password
## (Godot's encrypted file format: AES-256). Keeps the newest KEEP files.
## restore(): the reverse, into an empty folder; the server is then started
## on it (see tools/restore_backup.gd / "run restore").
##
## Restoring needs the password: without it a backup is useless (that is the
## point when it sits in a cloud folder), so keep it somewhere safe.

const PREFIX := "boogawise-"
const EXTENSION := "bwb"   # boogawise backup
# Backups from before the app was renamed: still listed, restored and pruned.
const OLD_PREFIX := "splitbooga-"
const OLD_EXTENSION := "sbk"
const KEEP := 14
const CHUNK := 1024 * 1024


## Writes <dest_dir>/boogawise-<date>-<time>.bwb.
## Returns {"ok": true, "path", "bytes", "photos"} or {"ok": false, "error"}.
static func create(db: ServerDB, data_dir: String, dest_dir: String, password: String) -> Dictionary:
	if password.length() < 12:
		return {"ok": false, "error": "backup password missing or shorter than 12 characters"}
	if DirAccess.make_dir_recursive_absolute(dest_dir) != OK and not DirAccess.dir_exists_absolute(dest_dir):
		return {"ok": false, "error": "cannot create " + dest_dir}
	var tmp_db := data_dir.path_join("backup_tmp.db")
	var tmp_zip := data_dir.path_join("backup_tmp.zip")
	if not db.backup_to(ProjectSettings.globalize_path(tmp_db)):
		return {"ok": false, "error": "database copy failed"}

	var zip := ZIPPacker.new()
	if zip.open(tmp_zip) != OK:
		DirAccess.remove_absolute(tmp_db)
		return {"ok": false, "error": "cannot write " + tmp_zip}
	_zip_add(zip, ServerDB.FILE, tmp_db)
	var photos := 0
	var blobs := data_dir.path_join("blobs")
	for sub in DirAccess.get_directories_at(blobs):
		if sub == "tmp":
			continue  # unfinished uploads
		for f in DirAccess.get_files_at(blobs.path_join(sub)):
			_zip_add(zip, "blobs/%s/%s" % [sub, f], blobs.path_join(sub).path_join(f))
			photos += 1
	zip.close()
	DirAccess.remove_absolute(tmp_db)

	var stamp := Time.get_datetime_string_from_system(false).replace(":", "").replace("T", "-")
	var dest := dest_dir.path_join("%s%s.%s" % [PREFIX, stamp, EXTENSION])
	var err := _encrypt_file(tmp_zip, dest, password)
	DirAccess.remove_absolute(tmp_zip)
	if err != "":
		DirAccess.remove_absolute(dest)
		return {"ok": false, "error": err}
	_prune(dest_dir)
	return {"ok": true, "path": dest, "bytes": _size(dest), "photos": photos}


## Unpacks a backup into `target_dir` (must be empty or missing).
## Returns {"ok": true, "files"} or {"ok": false, "error"}.
static func restore(backup_path: String, password: String, target_dir: String) -> Dictionary:
	if DirAccess.dir_exists_absolute(target_dir) and \
			(DirAccess.get_files_at(target_dir).size() > 0 or DirAccess.get_directories_at(target_dir).size() > 0):
		return {"ok": false, "error": "target folder is not empty: " + target_dir}
	DirAccess.make_dir_recursive_absolute(target_dir)
	var src := FileAccess.open_encrypted_with_pass(backup_path, FileAccess.READ, password)
	if src == null:
		return {"ok": false, "error": "cannot open the backup (wrong password, or not a Boogawise backup)"}
	var tmp_zip := target_dir.path_join("restore_tmp.zip")
	var out := FileAccess.open(tmp_zip, FileAccess.WRITE)
	while src.get_position() < src.get_length():
		out.store_buffer(src.get_buffer(mini(CHUNK, src.get_length() - src.get_position())))
	out.close()
	src.close()
	var zip := ZIPReader.new()
	if zip.open(tmp_zip) != OK:
		return {"ok": false, "error": "backup is damaged"}
	var files := zip.get_files()
	for name in files:
		if name.contains("..") or name.begins_with("/"):
			continue
		var path := target_dir.path_join(name)
		DirAccess.make_dir_recursive_absolute(path.get_base_dir())
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_buffer(zip.read_file(name))
		f.close()
	zip.close()
	DirAccess.remove_absolute(tmp_zip)
	return {"ok": true, "files": files.size()}


## Backups in a folder, newest first (by the time in the name, whichever the prefix).
static func list(dest_dir: String) -> Array:
	var out := []
	for f in DirAccess.get_files_at(dest_dir):
		if _stamp(f) != "":
			out.append(f)
	out.sort_custom(func(a, b): return _stamp(a) > _stamp(b))
	return out


## "2026-12-21-041706" from a backup's file name, "" if it isn't one.
static func _stamp(file: String) -> String:
	if file.begins_with(PREFIX) and file.ends_with("." + EXTENSION):
		return file.trim_prefix(PREFIX).get_basename()
	if file.begins_with(OLD_PREFIX) and file.ends_with("." + OLD_EXTENSION):
		return file.trim_prefix(OLD_PREFIX).get_basename()
	return ""


static func _zip_add(zip: ZIPPacker, name: String, path: String) -> void:
	zip.start_file(name)
	var f := FileAccess.open(path, FileAccess.READ)
	if f:
		while f.get_position() < f.get_length():
			zip.write_file(f.get_buffer(mini(CHUNK, f.get_length() - f.get_position())))
		f.close()
	zip.close_file()


static func _encrypt_file(src_path: String, dest_path: String, password: String) -> String:
	var src := FileAccess.open(src_path, FileAccess.READ)
	if src == null:
		return "cannot read " + src_path
	var out := FileAccess.open_encrypted_with_pass(dest_path, FileAccess.WRITE, password)
	if out == null:
		return "cannot write " + dest_path
	while src.get_position() < src.get_length():
		out.store_buffer(src.get_buffer(mini(CHUNK, src.get_length() - src.get_position())))
	out.close()
	src.close()
	return ""


static func _prune(dest_dir: String) -> void:
	var files := list(dest_dir)
	for i in range(KEEP, files.size()):
		DirAccess.remove_absolute(dest_dir.path_join(files[i]))


static func _size(path: String) -> int:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_length() if f else 0

extends SceneTree
## Restores a backup made by the server (see server/backup.gd):
##   BACKUP_PASSWORD=... godot --headless --path . -s res://tools/restore_backup.gd -- --file=<backup.bwb> [--data=user://server]
## (Backups from before the rename, splitbooga-*.sbk, restore the same way.)
## ("run restore" does this for you.) The server must be stopped. The current
## data folder is kept as <data>.before-restore-<time>; the restored database
## gets a new server id, so every device downloads its data again.


func _initialize() -> void:
	var args := {}
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--") and a.contains("="):
			args[a.substr(2, a.find("=") - 2)] = a.substr(a.find("=") + 1)
	# The data folder of the app's old name first, so its data is what's set aside.
	if not preload("res://main.gd").move_old_data().is_empty():
		print("Couldn't move the old data folder's contents (is the old server still running?).")
		quit(1)
		return
	var file := str(args.get("file", ""))
	var data := ProjectSettings.globalize_path(str(args.get("data", "user://server")))
	var password := OS.get_environment("BACKUP_PASSWORD")
	if file == "" or not FileAccess.file_exists(file):
		print("Backup file not found: ", file)
		quit(1)
		return
	if password == "":
		print("Set BACKUP_PASSWORD (it is in settings.env).")
		quit(1)
		return
	var staging := data + ".restoring"
	if DirAccess.dir_exists_absolute(staging):
		print("A previous restore was interrupted: delete ", staging, " first.")
		quit(1)
		return
	var r := Backup.restore(file, password, staging)
	if not r.ok:
		print("Restore failed: ", r.error)
		quit(1)
		return
	# New server id: devices see a different database and download everything again.
	var db := ServerDB.new()
	if not db.open(staging):
		print("The restored database doesn't open: ", db.last_error)
		quit(1)
		return
	db.set_meta_value("server_id", Uuid7.generate())
	db.close()
	var kept := ""
	if DirAccess.dir_exists_absolute(data):
		kept = data + ".before-restore-" + Time.get_datetime_string_from_system().replace(":", "")
		if DirAccess.rename_absolute(data, kept) != OK:
			print("Couldn't move the current data aside (is the server still running?): ", data)
			quit(1)
			return
	if DirAccess.rename_absolute(staging, data) != OK:
		print("Couldn't put the restored data in place: ", staging)
		quit(1)
		return
	print("Restored %d files into %s" % [r.files, data])
	if kept != "":
		print("Your previous data is kept in ", kept)
	quit(0)

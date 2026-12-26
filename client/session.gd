class_name Session
extends RefCounted
## Who is signed in on this device, plus the device id. Tokens are saved with
## FileAccess.open_encrypted_with_pass keyed to the device; that keeps them
## out of plain sight but is not hardware-backed secure storage.

## The account's details changed (username picked or changed, here or on another device).
signal user_changed

const APP_ID := "boogawise"
const FILE := "signin.dat"
# Before the app was renamed, sessions were saved in session.dat with the old
# name in the key: read once, saved again as FILE, so nobody is signed out.
# (A separate file, so a file is never tried with the wrong key: that logs an error.)
const OLD_APP_ID := "splitbooga"
const OLD_FILE := "session.dat"

var base_dir := ""      # user://profiles/<profile>
var device_id := ""
var user := {}          # {"id", "email", "display_name", "username"} ("" until chosen)
var access := ""
var refresh := ""


func load_or_init(p_base_dir: String) -> void:
	base_dir = p_base_dir
	DirAccess.make_dir_recursive_absolute(base_dir)
	var dev_path := base_dir.path_join("device.txt")
	if FileAccess.file_exists(dev_path):
		device_id = FileAccess.get_file_as_string(dev_path).strip_edges()
	if device_id.length() < 8:
		device_id = Crypto.new().generate_random_bytes(8).hex_encode()
		var f := FileAccess.open(dev_path, FileAccess.WRITE)
		if f:
			f.store_string(device_id)
			f.close()
	var path := _session_path()
	var old_path := base_dir.path_join(OLD_FILE)
	var from_old := not FileAccess.file_exists(path) and FileAccess.file_exists(old_path)
	if FileAccess.file_exists(path) or from_old:
		var f := FileAccess.open_encrypted_with_pass(old_path if from_old else path, FileAccess.READ, _key(OLD_APP_ID if from_old else APP_ID))
		if f:
			var d: Variant = f.get_var(false)
			f.close()
			if d is Dictionary:
				user = d.get("user", {})
				access = d.get("access", "")
				refresh = d.get("refresh", "")
		if from_old:
			_save()
			DirAccess.remove_absolute(old_path)


func signed_in() -> bool:
	return not user.is_empty() and refresh != ""


func user_id() -> String:
	return str(user.get("id", ""))


func username() -> String:
	return str(user.get("username", ""))


func set_tokens(p_access: String, p_refresh: String, p_user: Dictionary) -> void:
	var changed := Protocol.canonical(p_user) != Protocol.canonical(user)
	access = p_access
	refresh = p_refresh
	user = p_user
	_save()
	if changed:
		user_changed.emit()


## Fresh account details from the server (same account).
func set_user(p_user: Dictionary) -> void:
	if str(p_user.get("id", "")) != user_id() or Protocol.canonical(p_user) == Protocol.canonical(user):
		return
	user = p_user
	_save()
	user_changed.emit()


## Full sign-out.
func clear() -> void:
	access = ""
	refresh = ""
	user = {}
	_save()


## Tokens no longer valid (expired, revoked): keep who it was, so signing in
## again with the same account reuses the local data.
func clear_tokens() -> void:
	access = ""
	refresh = ""
	_save()


## Local data directory for the signed-in account.
func data_dir() -> String:
	return base_dir.path_join("data_" + user_id())


func _save() -> void:
	var f := FileAccess.open_encrypted_with_pass(_session_path(), FileAccess.WRITE, _key())
	if f == null:
		push_error("session: cannot save to %s" % _session_path())
		return
	f.store_var({"user": user, "access": access, "refresh": refresh}, false)
	f.close()


func _session_path() -> String:
	return base_dir.path_join(FILE)


func _key(app_id: String = APP_ID) -> String:
	# The web has no device id (the call only logs an error there and returns "").
	return app_id + ":" + ("" if OS.has_feature("web") else OS.get_unique_id()) + ":" + device_id

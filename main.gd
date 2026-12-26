extends Node
## Boot switch. The same project runs as the backend or as the app.
##
##   Server:  godot --headless --path . -- --server [--port=8080] [--http-port=8081]
##                 [--data=user://server] [--public-url=https://your-domain] [--dev-auth]
##            Google OAuth credentials come from the environment:
##            GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET (and optionally PUBLIC_URL,
##            OLD_PUBLIC_URLS, RESEND_API_KEY, EMAIL_FROM).
##   Client:  godot --path . [-- --profile=alice] [--server-url=ws://127.0.0.1:8080]
##
## Server and client scripts are loaded by path, so a client export that
## excludes server/ (and the SQLite addon) still runs this file.


## The app was called this before. Godot names a desktop's data folder
## (user://) after the project, so that folder moved: see move_old_data().
const OLD_NAME := "splitbooga"
const OLD_DATA := ["server", "dev_server", "profiles", "settings.cfg", "server_url.txt"]


func _ready() -> void:
	var args := _parse_args()
	var stuck := move_old_data()
	if OS.has_feature("dedicated_server") or args.has("server"):
		var data := str(args.get("data", "user://server"))
		if data.begins_with("user://") and stuck.has(data.trim_prefix("user://").get_slice("/", 0)):
			# Starting on an empty database instead would hide everyone's data.
			printerr("FATAL: couldn't move %s from the old data folder (%s): is the old server still running?" % [data, OLD_NAME])
			get_tree().quit(1)
			return
		_start_server(args)
	else:
		_start_client(args)


## Desktop only: moves what's in the data folder of the app's old name into
## this one, once (a server's database, the app's profiles and settings).
## Something that already exists here is left alone. Returns the names that
## couldn't be moved (e.g. a server from before still has them open).
## (Web storage doesn't depend on the name; Android keeps each app's own.)
## (`here` and `old` are for tests: by default this app's data folder and
## the one of its old name beside it.)
static func move_old_data(here: String = "", old: String = "") -> Array:
	var out := []
	if OS.has_feature("web") or OS.has_feature("android") or OS.has_feature("ios"):
		return out
	if here == "":
		here = OS.get_user_data_dir()
		old = here.get_base_dir().path_join(OLD_NAME)
	if old.to_lower() == here.to_lower() or not DirAccess.dir_exists_absolute(old):
		return out
	for item in OLD_DATA:
		var from := old.path_join(item)
		var to := here.path_join(item)
		if not (DirAccess.dir_exists_absolute(from) or FileAccess.file_exists(from)):
			continue
		if DirAccess.dir_exists_absolute(to) or FileAccess.file_exists(to):
			continue
		if DirAccess.rename_absolute(from, to) == OK:
			print("Moved %s to %s" % [from, to])
		else:
			out.append(item)
	return out


func _start_server(args: Dictionary) -> void:
	Engine.max_fps = 100  # poll sockets ~every 10 ms instead of spinning a core
	var cfg := {
		"port": int(args.get("port", "8080")),
		"http_port": int(args.get("http-port", "8081")),
		"bind": str(args.get("bind", "*")),
		"data_dir": str(args.get("data", "user://server")),
		"public_url": str(args.get("public-url", OS.get_environment("PUBLIC_URL"))),
		"old_public_urls": OS.get_environment("OLD_PUBLIC_URLS"),
		"google_client_id": OS.get_environment("GOOGLE_CLIENT_ID"),
		"google_client_secret": OS.get_environment("GOOGLE_CLIENT_SECRET"),
		"dev_auth": args.has("dev-auth"),
		# Daily encrypted backups: set both (run.ps1 host does, from settings.env).
		"backup_dir": OS.get_environment("BACKUP_DIR"),
		"backup_password": OS.get_environment("BACKUP_PASSWORD"),
		# Web push notifications: P-256 key, PEM base64-encoded (run.ps1 host creates it).
		"push_key": OS.get_environment("PUSH_KEY"),
		# Inviting people by email: a Resend API key that may only send, and the sender.
		"resend_api_key": OS.get_environment("RESEND_API_KEY"),
		"email_from": OS.get_environment("EMAIL_FROM"),
	}
	var server: Node = load("res://server/server_root.gd").new(cfg)
	add_child(server)
	if server.start() != OK:
		get_tree().quit(1)


func _start_client(args: Dictionary) -> void:
	# Empty = let the app decide (see ClientApp.resolve_server_url).
	var url := str(args.get("server-url", ""))
	var app: Node = load("res://client/client_app.gd").new(str(args.get("profile", "default")), url)
	add_child(app)
	var ui: Control = load("res://client/ui/app_ui.gd").new()
	ui.set("app", app)
	add_child(ui)


## "--key=value" -> {key: value}; "--flag" -> {flag: ""}
static func _parse_args() -> Dictionary:
	var out := {}
	for a in OS.get_cmdline_user_args():
		if not a.begins_with("--"):
			continue
		var s := a.substr(2)
		var eq := s.find("=")
		if eq >= 0:
			out[s.substr(0, eq)] = s.substr(eq + 1)
		else:
			out[s] = ""
	return out

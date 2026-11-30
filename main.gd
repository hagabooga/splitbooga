extends Node
## Boot switch. The same project runs as the backend or as the app.
##
##   Server:  godot --headless --path . -- --server [--port=8080] [--http-port=8081]
##                 [--data=user://server] [--public-url=https://your-domain] [--dev-auth]
##            Google OAuth credentials come from the environment:
##            GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET (and optionally PUBLIC_URL).
##   Client:  godot --path . [-- --profile=alice] [--server-url=ws://127.0.0.1:8080]
##
## Server and client scripts are loaded by path, so a client export that
## excludes server/ (and the SQLite addon) still runs this file.


func _ready() -> void:
	var args := _parse_args()
	if OS.has_feature("dedicated_server") or args.has("server"):
		_start_server(args)
	else:
		_start_client(args)


func _start_server(args: Dictionary) -> void:
	Engine.max_fps = 100  # poll sockets ~every 10 ms instead of spinning a core
	var cfg := {
		"port": int(args.get("port", "8080")),
		"http_port": int(args.get("http-port", "8081")),
		"bind": str(args.get("bind", "*")),
		"data_dir": str(args.get("data", "user://server")),
		"public_url": str(args.get("public-url", OS.get_environment("PUBLIC_URL"))),
		"google_client_id": OS.get_environment("GOOGLE_CLIENT_ID"),
		"google_client_secret": OS.get_environment("GOOGLE_CLIENT_SECRET"),
		"dev_auth": args.has("dev-auth"),
		# Daily encrypted backups: set both (run.ps1 host does, from settings.env).
		"backup_dir": OS.get_environment("BACKUP_DIR"),
		"backup_password": OS.get_environment("BACKUP_PASSWORD"),
		# Web push notifications: P-256 key, PEM base64-encoded (run.ps1 host creates it).
		"push_key": OS.get_environment("PUSH_KEY"),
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

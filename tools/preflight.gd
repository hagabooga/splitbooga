extends SceneTree
## Pre-export checklist. Run:
##   godot --headless --path . -s res://tools/preflight.gd
## Prints OK / TODO for everything an export (and a real deployment) needs.
## Exit code 0 = nothing left for the platforms that are ready.

var todo := 0


func _initialize() -> void:
	print("\nsplitbooga pre-export check\n")
	_project()
	_templates()
	_presets()
	_android()
	_web()
	_deploy()
	print("\n%s\n" % ("All set." if todo == 0 else "%d item(s) to do (see TODO lines)." % todo))
	quit(0 if todo == 0 else 1)


func _ok(msg: String) -> void:
	print("  OK    " + msg)


func _todo(msg: String) -> void:
	todo += 1
	print("  TODO  " + msg)


func _note(msg: String) -> void:
	print("  note  " + msg)


func _project() -> void:
	print("Project")
	var url := _setting_override("splitbooga", "server_url.template")
	if url == "" or not url.begins_with("wss://"):
		_todo("project.godot [splitbooga] server_url.template must be wss://YOUR-DOMAIN/ws (exported builds use it)")
	elif url.contains("example.com"):
		_todo("server_url.template is still the placeholder (%s): set your real domain" % url)
	else:
		_ok("exported builds connect to " + url)
	_ok("app version " + str(ProjectSettings.get_setting("application/config/version", "?")))
	if ProjectSettings.get_setting("rendering/textures/vram_compression/import_etc2_astc", false):
		_ok("ETC2/ASTC texture compression on (required for Android and iOS)")
	else:
		_todo("enable Project Settings > Rendering > Textures > VRAM Compression > Import ETC2 ASTC")
	var v := Engine.get_version_info()
	if str(v.status) != "stable":
		_note("Godot %s is a pre-release (%s); use the stable release for store builds" % [v.string, v.status])


func _templates() -> void:
	print("Export templates")
	var v := Engine.get_version_info()
	var dir := _godot_dir().path_join("export_templates/%d.%d%s.%s" % [
		v.major, v.minor, (".%d" % v.patch) if v.patch > 0 else "", v.status])
	if DirAccess.dir_exists_absolute(dir) and FileAccess.file_exists(dir.path_join("android_release.apk")) and FileAccess.file_exists(dir.path_join("ios.zip")):
		_ok("installed (%s)" % dir)
	else:
		_todo("install export templates for %s (Editor > Manage Export Templates)" % v.string)


func _presets() -> void:
	print("Export presets")
	var cfg := ConfigFile.new()
	if cfg.load("res://export_presets.cfg") != OK:
		_todo("export_presets.cfg missing")
		return
	for section in cfg.get_sections():
		if section.ends_with(".options"):
			continue
		var name: String = cfg.get_value(section, "name", "")
		var excl: String = cfg.get_value(section, "exclude_filter", "")
		var server: bool = cfg.get_value(section, "dedicated_server", false)
		if server:
			if excl.contains("addons/godot-sqlite"):
				_todo("%s must NOT exclude addons/godot-sqlite" % name)
			else:
				_ok("%s: server build includes SQLite, excludes client/" % name)
		elif not (excl.contains("server/*") and excl.contains("addons/godot-sqlite/*")):
			_todo("%s should exclude server/* and addons/godot-sqlite/*" % name)
		else:
			_ok("%s: app build excludes server code and SQLite" % name)


func _android() -> void:
	print("Android")
	var cfg := ConfigFile.new()
	cfg.load("res://export_presets.cfg")
	var pkg := str(cfg.get_value("preset.0.options", "package/unique_name", ""))
	_note("package name is '%s': make it yours before publishing (it can never change afterwards)" % pkg)
	var settings := _editor_settings()
	var sdk := str(settings.get("export/android/android_sdk_path", ""))
	var jdk := str(settings.get("export/android/java_sdk_path", ""))
	if sdk == "" or not DirAccess.dir_exists_absolute(sdk.path_join("platform-tools")):
		_todo("install the Android SDK (Android Studio or command-line tools; accept its licenses) and set Editor Settings > Export > Android > Android SDK Path")
	else:
		_ok("Android SDK at " + sdk)
	if jdk == "" or not FileAccess.file_exists(jdk.path_join("bin/java.exe")) and not FileAccess.file_exists(jdk.path_join("bin/java")):
		_todo("install JDK 17 (e.g. Eclipse Temurin 17) and set Editor Settings > Export > Android > Java SDK Path")
	else:
		_ok("JDK at " + jdk)
	_note("debug builds use Godot's debug keystore; a release (Play Store) build needs your own keystore")


func _web() -> void:
	print("Web")
	var cfg := ConfigFile.new()
	cfg.load("res://export_presets.cfg")
	var web := ""
	for s in cfg.get_sections():
		if not s.ends_with(".options") and cfg.get_value(s, "platform", "") == "Web":
			web = s
	if web == "":
		_todo("add the Web export preset")
		return
	var opts := web + ".options"
	if cfg.get_value(opts, "variant/thread_support", true):
		_todo("Web: turn off thread support (otherwise hosting needs COOP/COEP headers)")
	else:
		_ok("no threads: plain static hosting works")
	if cfg.get_value(opts, "progressive_web_app/enabled", false):
		_ok("installable web app (PWA): the app shell loads offline after the first visit")
	else:
		_note("enable Progressive Web App so the page itself opens offline")
	_note("the web app must be served over HTTPS from YOUR-DOMAIN (Caddy); it then connects to wss://YOUR-DOMAIN/ws by itself")
	_note("local test: export Web, then godot --headless --path . -s res://tools/serve_web.gd and open http://localhost:8060")


func _deploy() -> void:
	print("Google sign-in + hosting (settings.env)")
	var env := {}
	if FileAccess.file_exists("res://settings.env"):
		for line in FileAccess.get_file_as_string("res://settings.env").split("\n"):
			var eq := line.find("=")
			if eq > 0 and not line.strip_edges().begins_with("#"):
				env[line.substr(0, eq).strip_edges()] = line.substr(eq + 1).strip_edges()
	var domain := str(env.get("DOMAIN", ""))
	if domain == "" or domain.begins_with("yourname"):
		_todo("settings.env: set DOMAIN (your domain or DuckDNS name) for run host")
	else:
		_ok("domain " + domain)
	if str(env.get("GOOGLE_CLIENT_ID", "xxxx")).contains("xxxx") or str(env.get("GOOGLE_CLIENT_SECRET", "xxxx")).contains("xxxx"):
		_todo("settings.env: GOOGLE_CLIENT_ID and GOOGLE_CLIENT_SECRET (run google shows how)")
	else:
		_ok("Google OAuth client set")
	_note("Google OAuth redirect URIs: http://localhost:8081/auth/google/callback (this PC) and https://%s/auth/google/callback (hosting)" % (domain if domain != "" and not domain.begins_with("yourname") else "YOUR-DOMAIN"))
	_note("router: forward TCP 80 + 443 to this PC (not 8080/8081)")
	_note("Linux VPS instead? use deploy/Caddyfile + deploy/splitbooga.service")


## Raw value of a feature-override key (ProjectSettings resolves overrides
## for the running build, so read project.godot directly).
func _setting_override(section: String, key: String) -> String:
	var cfg := ConfigFile.new()
	if cfg.load("res://project.godot") != OK:
		return ""
	return str(cfg.get_value(section, key, ""))


func _editor_settings() -> Dictionary:
	var v := Engine.get_version_info()
	var path := _godot_dir().path_join("editor_settings-%d.%d.tres" % [v.major, v.minor])
	var out := {}
	if not FileAccess.file_exists(path):
		return out
	for line in FileAccess.get_file_as_string(path).split("\n"):
		var eq := line.find(" = ")
		if eq > 0:
			out[line.substr(0, eq).strip_edges()] = line.substr(eq + 3).strip_edges().trim_prefix("\"").trim_suffix("\"").replace("\\\\", "\\")
	return out


## Godot's own settings folder (%APPDATA%/Godot, ~/.local/share/godot, ...).
func _godot_dir() -> String:
	for name in ["Godot", "godot"]:
		var d := OS.get_data_dir().path_join(name)
		if DirAccess.dir_exists_absolute(d):
			return d
	return OS.get_data_dir().path_join("Godot")

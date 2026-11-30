extends SceneTree
## Serves the Web export (build/web) on http://localhost:8060 for testing,
## no Caddy needed:
##   godot --headless --path . -s res://tools/serve_web.gd [-- --port=8060]
## Run the dev server too (godot --headless --path . -- --server --dev-auth);
## a web build opened from http://<this machine> connects to ws://<this machine>:8080/ws.
## Phones on the same Wi-Fi can open http://<this PC's LAN IP>:8060 (the PC's
## firewall must allow ports 8060 and 8080). For real use, Caddy serves it over HTTPS.

const ROOT := "res://build/web"
const TYPES := {
	"html": "text/html", "js": "application/javascript", "wasm": "application/wasm",
	"pck": "application/octet-stream", "png": "image/png", "svg": "image/svg+xml",
	"json": "application/json", "webmanifest": "application/manifest+json", "ico": "image/x-icon",
}

var http := HttpServer.new()


func _initialize() -> void:
	var port := 8060
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--port="):
			port = a.substr(7).to_int()
	if not FileAccess.file_exists(ROOT.path_join("index.html")):
		print("No web build yet. Export it first:\n  godot --headless --path . --export-release \"Web\" build/web/index.html")
		quit(1)
		return
	http.handler = _serve
	var err := http.listen(port, "*")
	if err != OK:
		print("Cannot listen on port %d (error %d)" % [port, err])
		quit(1)
		return
	print("Serving %s at http://localhost:%d  (Ctrl+C to stop)" % [ProjectSettings.globalize_path(ROOT), port])


func _process(_delta: float) -> bool:
	http.poll()
	return false


func _serve(method: String, path: String, _query: Dictionary) -> Dictionary:
	if method != "GET":
		return {"status": 405, "type": "text/plain", "body": "method not allowed"}
	var rel := path.uri_decode().trim_prefix("/")
	if rel == "":
		rel = "index.html"
	if rel.contains("..") or rel.contains("\\"):
		return {"status": 400, "type": "text/plain", "body": "bad path"}
	var file := ROOT.path_join(rel)
	if not FileAccess.file_exists(file):
		return {"status": 404, "type": "text/plain", "body": "not found"}
	return {"status": 200, "type": TYPES.get(rel.get_extension().to_lower(), "application/octet-stream"),
		"body": FileAccess.get_file_as_bytes(file)}

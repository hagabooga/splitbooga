class_name IntegrationCase
extends TestCase
## Helpers for end-to-end tests: a real ServerRoot on loopback ports and real
## ClientApp instances (each with its own data folder) in one SceneTree.

var run_dir := ""
var server: ServerRoot
var apps: Array = []


func start_server(extra: Dictionary = {}) -> ServerRoot:
	run_dir = "user://test_runs/%d_%d" % [Time.get_unix_time_from_system(), randi() % 100000]
	var cfg := {"port": 0, "http_port": 0, "bind": "127.0.0.1", "data_dir": run_dir.path_join("server"), "dev_auth": true, "log": false, "fx_rates": false}
	cfg.merge(extra, true)
	server = ServerRoot.new(cfg)
	tree.root.add_child(server)
	var err := server.start()
	check(err == OK, "server start error %d" % err)
	return server


func url() -> String:
	return "ws://127.0.0.1:%d/ws" % server.port()


func make_client(label: String) -> ClientApp:
	var app := ClientApp.new(label, url())
	app.base_dir = run_dir.path_join("client_" + label)
	app.open_url = func(_u): pass
	tree.root.add_child(app)
	apps.append(app)
	return app


## Dev sign-in, then (like the app's first screen) picks a username: the
## email's local part unless one is given; "-" skips it.
func sign_in(app: ClientApp, email: String, display_name: String, username: String = "") -> void:
	var r: Dictionary = await app.sign_in_dev(email, display_name)
	check(r.ok, "dev sign-in %s: %s" % [email, str(r)])
	check(await wait_until(func(): return app.sync.state == SyncEngine.State.LIVE, 10.0), "%s reaches LIVE" % email)
	if username == "-" or app.username() != "":
		return
	var u: Dictionary = await app.set_username(username if username != "" else Schema.suggest_username(email))
	check(u.ok, "username for %s: %s" % [email, str(u)])


func http_get(path: String, headers: PackedStringArray = [], method: int = HTTPClient.METHOD_GET) -> Dictionary:
	var req := HTTPRequest.new()
	tree.root.add_child(req)
	req.request("http://127.0.0.1:%d%s" % [server.http_port(), path], headers, method)
	var res: Array = await req.request_completed
	req.queue_free()
	return {"code": res[1], "headers": "\n".join(res[2]).to_lower(), "body": (res[3] as PackedByteArray).get_string_from_utf8()}


## What the browser does after Google: opens the callback, and its page
## confirms with the poll token (as the web app's own browser can).
func google_returns(login_id: String, poll_token: String, code: String) -> Dictionary:
	var page := await http_get("/auth/google/callback?state=%s&code=%s" % [login_id.uri_encode(), code])
	if page_token_in(page.body) == "":
		return page
	return await http_get("/auth/google/confirm?state=%s&page=%s" % [login_id.uri_encode(), page_token_in(page.body).uri_encode()],
		["X-Login-Proof: " + poll_token])


static func page_token_in(html: String) -> String:
	var m := RegEx.create_from_string("name=\"page\" value=\"([^\"]+)\"").search(html)
	return m.get_string(1) if m else ""


## A server that can email: what it would send lands in `mails` (as decoded
## JSON bodies, with "_headers").
var mails: Array = []
var mail_answer := {"status": 200, "body": "{}"}


func start_mail_server(extra: Dictionary = {}) -> void:
	var cfg := {"public_url": "https://boogawise.test", "resend_api_key": "re_test", "dev_auth": true}
	cfg.merge(extra, true)
	# (The developer sign-in refuses to run on an https address: set that after starting.)
	var site := str(cfg.public_url)
	cfg.public_url = ""
	start_server(cfg)
	server.mailer.site = site
	server.mailer.from = "Boogawise <invites@mail.boogawise.test>"
	server.mailer.retry_wait_s = 0.01
	server.mailer.sender = func(headers: PackedStringArray, body: String) -> Dictionary:
		var m: Dictionary = JSON.parse_string(body)
		m["_headers"] = Array(headers)
		mails.append(m)
		return mail_answer


## The secret in the newest email's link: "join" or "stop".
func mailed(what: String, i: int = -1) -> String:
	var m := RegEx.create_from_string("#join=([A-Za-z0-9_-]+)" if what == "join" else "/auth/email/stop\\?t=([A-Za-z0-9_.-]+)").search(str(mails[i].text))
	return m.get_string(1) if m else ""


## How other people's apps refer to this account (a users.search result).
func person(app: ClientApp) -> Dictionary:
	return {"id": app.session.user_id(), "username": app.username()}


## An account that exists only on the server (nobody runs an app for it).
func make_user(username: String) -> Dictionary:
	var uid := Uuid7.generate()
	check(server.db.create_user(uid, "test:" + username, username + "@example.com", username), "create user " + username)
	check(server.db.set_username(uid, username), "set username " + username)
	return {"id": uid, "username": username}


## Waits until every app is online with an empty outbox and nothing left to
## pull, stable across a few frames (server "changed" events included).
func settle(list: Array = apps, timeout_s: float = 15.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	var stable := 0
	while stable < 3:
		if Time.get_ticks_msec() > deadline:
			return false
		var quiet := true
		for app in list:
			var s: SyncEngine = app.sync
			if s.state != SyncEngine.State.LIVE or s._busy or s._dirty or (app.store and not app.store.outbox.is_empty()):
				quiet = false
		stable = stable + 1 if quiet else 0
		await frames(5)
	return true


func cleanup() -> void:
	for app in apps:
		app.queue_free()
	apps.clear()
	if server:
		server.stop()
		server.queue_free()
		server = null
	await frames(2)
	if run_dir != "":
		rm_rf(run_dir)


static func rm_rf(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for d in DirAccess.get_directories_at(path):
		rm_rf(path.path_join(d))
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)

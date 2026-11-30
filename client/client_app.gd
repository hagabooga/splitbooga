class_name ClientApp
extends Node
## Client composition root (no UI): session, local store, ledger, sync.
## The UI talks to `ledger` for data and to this node for sign-in/out.

signal signed_in
signal signed_out
signal sign_in_progress(state: String)  # "starting", "browser", "failed:<reason>"
signal data_changed(scopes: Array)
signal profile_changed  # username picked/changed (here or on another device)

const POLL_INTERVAL_MS := 2000
const LOGIN_TIMEOUT_S := 10 * 60
## A browser sign-in in progress survives an app restart (Android may close the
## app while you're in the browser; a web page may reload).
const PENDING_LOGIN_FILE := "pending_login.json"

var profile := "default"
var server_url := "ws://127.0.0.1:8080"
## Where this profile's files live (default user://profiles/<profile>).
var base_dir := ""
## Opens the Google sign-in page; tests replace it.
var open_url: Callable = func(url: String): ClientApp.open_external(url)
var session := Session.new()
var store: LocalStore
var ledger: Ledger
var hlc: HLC
var sync: SyncEngine
var blobs: BlobQueue    # receipt photos (null while signed out)

var _login := {}  # pending browser sign-in: {"login_id", "poll_token", "started_unix", "next_poll_ms"}
var _polling := false

## Errors and key steps, sent to the server's log (a phone's browser has no
## console anyone can read).
var reporter := ErrorReporter.new()
var _next_report_ms := 0


func _enter_tree() -> void:
	OS.add_logger(reporter)


func _exit_tree() -> void:
	OS.remove_logger(reporter)


## Notes a step in the server's log (with any errors around it). On the web
## the page also keeps the latest step, so its watchdog (index.html, added by
## run.ps1) can report where the app was if the engine stops.
func trace(text: String) -> void:
	reporter.add(text)
	if OS.has_feature("web"):
		JavaScriptBridge.eval("window.__sbStep = %s;" % JSON.stringify(text), true)


var _next_tick_ms := 0


## Web: tells the page's watchdog the engine is still running.
func _web_heartbeat() -> void:
	if OS.has_feature("web") and Time.get_ticks_msec() >= _next_tick_ms:
		_next_tick_ms = Time.get_ticks_msec() + 1000
		JavaScriptBridge.eval("window.__sbTick = Date.now();", true)


func _send_reports() -> void:
	if Time.get_ticks_msec() < _next_report_ms or sync == null or not sync.rpc.is_open():
		return
	_next_report_ms = Time.get_ticks_msec() + 2000
	var lines := reporter.take()
	if not lines.is_empty():
		sync.rpc.request(Protocol.CLIENT_REPORT, {"lines": lines,
			"build": "%s %s" % [OS.get_name(), ProjectSettings.get_setting("application/config/version", "")]})


## Debug builds only: server address chosen on the sign-in screen.
const SERVER_OVERRIDE_FILE := "user://server_url.txt"


func _init(p_profile: String = "default", p_server_url: String = "") -> void:
	name = "ClientApp"
	profile = p_profile
	server_url = p_server_url if p_server_url != "" else resolve_server_url()


## Where the app connects:
##   1. debug builds: an address saved from the sign-in screen (testing on a
##      phone against a LAN machine or a tunnel)
##   2. web builds: served over https -> the same site, wss://<host>/ws;
##      served over plain http (local testing) -> ws://<host>:8080/ws
##   3. project setting splitbooga/server_url (its ".template" override is
##      what exported builds use; the plain value is for running in the editor)
static func resolve_server_url() -> String:
	if OS.is_debug_build() and FileAccess.file_exists(SERVER_OVERRIDE_FILE):
		var s := FileAccess.get_file_as_string(SERVER_OVERRIDE_FILE).strip_edges()
		if is_valid_server_url(s):
			return s
	if OS.has_feature("web"):
		var origin: Variant = JavaScriptBridge.eval("window.location.protocol + '//' + window.location.host", true)
		if origin is String and origin.begins_with("https://"):
			return "wss://" + origin.substr(8) + "/ws"
		# Plain http = testing on your own network: the dev server on port 8080
		# of the machine that served the page.
		var host: Variant = JavaScriptBridge.eval("window.location.hostname", true)
		if origin is String and origin.begins_with("http://") and host is String and host != "":
			return "ws://%s:8080/ws" % host
	return str(ProjectSettings.get_setting("splitbooga/server_url", "ws://127.0.0.1:8080"))


## A page on the splitbooga website (e.g. "privacy.html"): the site this web
## app came from, or the server's site for an installed app.
func site_url(page: String) -> String:
	if OS.has_feature("web"):
		var origin: Variant = JavaScriptBridge.eval("window.location.origin", true)
		if origin is String:
			return origin + "/" + page
	var base := server_url.replace("wss://", "https://").replace("ws://", "http://").trim_suffix("/ws")
	return base + "/" + page


static func is_valid_server_url(s: String) -> bool:
	return (s.begins_with("ws://") or s.begins_with("wss://")) and s.length() > 8 and not s.contains(" ")


## Debug builds: point the app at another server (saved for next launch).
func set_server_url(url: String) -> bool:
	url = url.strip_edges()
	if not is_valid_server_url(url):
		return false
	if OS.is_debug_build():
		var f := FileAccess.open(SERVER_OVERRIDE_FILE, FileAccess.WRITE)
		if f:
			f.store_string(url)
			f.close()
	server_url = url
	sync.url = url
	sync.reconnect()
	return true


func _ready() -> void:
	session.load_or_init(base_dir if base_dir != "" else "user://profiles".path_join(profile))
	session.user_changed.connect(_on_user_changed)
	_load_fx()
	sync = SyncEngine.new()
	sync.name = "Sync"
	sync.url = server_url
	sync.session = session
	add_child(sync)
	sync.auth_lost.connect(_on_auth_lost)
	sync.server_event.connect(_on_server_event)
	sync.status_changed.connect(func(s: String):
		_update_fx()
		if s == "online" and not _push_checked and OS.has_feature("web"):
			_push_checked = true
			notifications_state())  # keeps the server's copy of this device current
	if session.signed_in():
		_open_user_data()
	_load_pending_login()
	if OS.has_feature("web"):
		# Offline use depends on the browser keeping our storage: ask it not to
		# clear it when space runs low (granted for installed / often-used apps).
		JavaScriptBridge.eval("if (navigator.storage && navigator.storage.persist) { navigator.storage.persist().catch(function () {}); }", true)
	trace("app started: signed in %s, username %s, sign-in waiting %s" % [is_signed_in(), "set" if session.username() != "" else "none", sign_in_pending()])


## Opens a URL outside the app. On the web: a new tab, or this tab if the
## browser blocks pop-ups (the pending sign-in is saved, so the app picks it
## up again when you come back).
static func open_external(url: String) -> void:
	if OS.has_feature("web"):
		JavaScriptBridge.eval("(function (u) { var w = window.open(u, '_blank'); if (!w) { window.location.href = u; } })(%s);" % JSON.stringify(url), true)
	else:
		OS.shell_open(url)


func signed_in_user() -> Dictionary:
	return session.user


func is_signed_in() -> bool:
	return ledger != null


# ================================================================ profile

func username() -> String:
	return session.username()


## New accounts pick a username before anything else.
func needs_username() -> bool:
	return is_signed_in() and session.username() == ""


## Picks or changes your username. Needs a connection: the server checks
## that nobody else has it. Returns {"ok": true} or {"ok": false, "error"}.
func set_username(raw: String) -> Dictionary:
	var wanted := Schema.normalize_username(raw)
	if wanted == "":
		return {"ok": false, "error": "bad_username"}
	if not await _wait_authed(10.0):
		return {"ok": false, "error": "offline"}
	var r := await sync.rpc.request(Protocol.PROFILE_SET_USERNAME, {"username": wanted})
	if not r.ok:
		return {"ok": false, "error": str(r.e.code)}
	session.set_user(r.r.user)
	return {"ok": true}


## Finds people by the start of their username (needs a connection).
## Returns {"ok": true, "users": [{"id", "username"}]} or {"ok": false, "error"}.
func search_users(query: String) -> Dictionary:
	if not sync.is_authed():
		return {"ok": false, "error": "offline"}
	var r := await sync.rpc.request(Protocol.USERS_SEARCH, {"q": query}, 10.0)
	if not r.ok:
		return {"ok": false, "error": str(r.e.code)}
	return {"ok": true, "users": r.r.users}


# ================================================================ notifications (web)

signal _push_answer(text: String)
var _push_cb = null        # the JS callback (must stay referenced)
var _push_checked := false  # re-registered this device after connecting


## This device's notification state: "on", "off", "denied" (blocked in the
## browser's settings), "unsupported", "needs_install" (iPhone/iPad: add to
## Home Screen first), "error:…". "On" is also re-sent to the server.
func notifications_state() -> String:
	var r := await _push_call("state")
	if r.begins_with("on:"):
		await _register_push(r.substr(3))
		return "on"
	return r


## Asks the browser for permission (call right after a tap) and registers
## this device with the server. Returns a state as above, or "not_configured"/"offline".
func enable_notifications() -> String:
	var key := str(sync.server_info.get("push_key", ""))
	if key == "":
		return "not_configured" if sync.is_online() else "offline"
	var r := await _push_call("enable", [key])
	if not r.begins_with("on:"):
		return r
	return "on" if await _register_push(r.substr(3)) else "error:the server didn't take it"


func disable_notifications() -> String:
	var r := await _push_call("disable")
	if not r.begins_with("off:"):
		return r
	if r.length() > 4 and sync.is_authed():
		await sync.rpc.request(Protocol.PUSH_UNSUBSCRIBE, {"endpoint": r.substr(4)}, 10.0)
	return "off"


func _push_call(method: String, args: Array = []) -> String:
	if not OS.has_feature("web"):
		return "unsupported"
	var helper: Variant = JavaScriptBridge.get_interface("__sbPush")
	if helper == null:
		return "unsupported"  # a page without the helpers (built without run.ps1)
	if _push_cb == null:
		_push_cb = JavaScriptBridge.create_callback(func(a: Array): _push_answer.emit(str(a[0]) if a.size() > 0 else ""))
	match method:
		"state":
			helper.state(_push_cb)
		"enable":
			helper.enable(args[0], _push_cb)
		"disable":
			helper.disable(_push_cb)
	return await _push_answer


func _register_push(subscription_json: String) -> bool:
	var s: Variant = Protocol.decode(subscription_json)
	if not (s is Dictionary) or not (s.get("keys") is Dictionary) or not sync.is_authed():
		return false
	var r := await sync.rpc.request(Protocol.PUSH_SUBSCRIBE,
		{"endpoint": s.get("endpoint"), "p256dh": s.keys.get("p256dh"), "auth": s.keys.get("auth")}, 10.0)
	return r.ok


# ================================================================ exchange rates

## The latest rates (from the server, kept for offline use): see Fx.
var fx := {}


func _fx_path() -> String:
	return session.base_dir.path_join("fx.json")


func _load_fx() -> void:
	var v: Variant = Protocol.decode(FileAccess.get_file_as_string(_fx_path())) if FileAccess.file_exists(_fx_path()) else null
	fx = v if v is Dictionary else {}


## Newer rates arrived with a hello: keep them.
func _update_fx() -> void:
	var v: Variant = sync.server_info.get("fx")
	if not (v is Dictionary) or v.is_empty() or str(v.get("date", "")) <= str(fx.get("date", "")):
		if ledger:
			ledger.fx = fx
		return
	fx = v
	var f := FileAccess.open(_fx_path(), FileAccess.WRITE)
	if f:
		f.store_string(JSON.stringify(fx))
		f.close()
	if ledger:
		ledger.fx = fx
	data_changed.emit([])


func _on_user_changed() -> void:
	if ledger:
		ledger.me = session.user
	profile_changed.emit()


# ================================================================ sign-in

## Starts "Sign in with Google": opens the system browser, then polls the
## server until the browser flow completes. Needs a connection.
func sign_in_with_google() -> Dictionary:
	if not await _wait_connected(10.0):
		return {"ok": false, "error": "offline"}
	if not sync.server_info.get("google", false):
		return {"ok": false, "error": "google_not_configured"}
	sign_in_progress.emit("starting")
	var params := {"device_id": session.device_id}
	if OS.has_feature("web"):
		# Lets the "you're signed in" page link back to this web app.
		var here: Variant = JavaScriptBridge.eval("window.location.origin + window.location.pathname", true)
		if here is String:
			params["return_url"] = here
	var r := await sync.rpc.request(Protocol.AUTH_GOOGLE_START, params)
	if not r.ok:
		sign_in_progress.emit("failed:" + str(r.e.code))
		return {"ok": false, "error": str(r.e.code)}
	_set_login({"login_id": r.r.login_id, "poll_token": r.r.poll_token,
		"started_unix": int(Time.get_unix_time_from_system()), "next_poll_ms": Time.get_ticks_msec() + POLL_INTERVAL_MS})
	open_url.call(r.r.url)
	sign_in_progress.emit("browser")
	return {"ok": true, "url": r.r.url}


func cancel_sign_in() -> void:
	_set_login({})


func _set_login(d: Dictionary) -> void:
	_login = d
	_write_pending_login("" if d.is_empty() else JSON.stringify({"login_id": d.login_id, "poll_token": d.poll_token, "started_unix": d.started_unix}))


func _load_pending_login() -> void:
	if session.signed_in():
		return  # a finished sign-in stays saved a while for other copies of the app
	var d := _parse_pending(_read_pending_login())
	if not d.is_empty():
		_login = d


## {"login_id", "poll_token", "started_unix", "next_poll_ms"} from saved text,
## or {} when there's none (or it is too old).
func _parse_pending(text: String) -> Dictionary:
	if text == "":
		return {}
	var d: Variant = Protocol.decode(text)
	if d is Dictionary and d.get("login_id") is String and d.get("poll_token") is String \
			and int(Time.get_unix_time_from_system()) - int(d.get("started_unix", 0)) < LOGIN_TIMEOUT_S:
		return {"login_id": d.login_id, "poll_token": d.poll_token, "started_unix": int(d.started_unix), "next_poll_ms": 0}
	return {}


var _next_shared_check_ms := 0


## Several copies of the app can share one storage (web: browser tabs; the
## "Back to splitbooga" link opens a new one). A sign-in started in any of
## them is the one to finish: a waiting copy follows the newest, and a copy
## sitting on the sign-in screen picks it up.
func _follow_shared_login() -> void:
	if is_signed_in() or Time.get_ticks_msec() < _next_shared_check_ms:
		return
	_next_shared_check_ms = Time.get_ticks_msec() + POLL_INTERVAL_MS
	var d := _parse_pending(_read_pending_login())
	if d.is_empty() or (not _login.is_empty() and (d.login_id == _login.login_id or d.started_unix < int(_login.started_unix))):
		return
	_login = d
	sign_in_progress.emit("browser")


## The pending sign-in ("" = none). On the web it goes to localStorage, which
## is written at once: user:// (IndexedDB) is saved a moment later, too late
## when the browser opens Google in this same tab and the page goes away.
func _write_pending_login(text: String) -> void:
	if OS.has_feature("web"):
		var key := JSON.stringify(_pending_login_key())
		var js: String = ("localStorage.removeItem(%s);" % key) if text == "" else ("localStorage.setItem(%s, %s);" % [key, JSON.stringify(text)])
		JavaScriptBridge.eval("try { %s } catch (e) {}" % js, true)
		return
	var path := session.base_dir.path_join(PENDING_LOGIN_FILE)
	if text == "":
		if FileAccess.file_exists(path):
			DirAccess.remove_absolute(path)
		return
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(text)
		f.close()


func _read_pending_login() -> String:
	if OS.has_feature("web"):
		var v: Variant = JavaScriptBridge.eval("(function () { try { return localStorage.getItem(%s); } catch (e) { return null; } })()" % JSON.stringify(_pending_login_key()), true)
		return v if v is String else ""
	var path := session.base_dir.path_join(PENDING_LOGIN_FILE)
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""


func _pending_login_key() -> String:
	return "splitbooga." + session.base_dir + "." + PENDING_LOGIN_FILE


func sign_in_pending() -> bool:
	return not _login.is_empty()


## Development sign-in (server must run with --dev-auth).
func sign_in_dev(email: String, display_name: String = "") -> Dictionary:
	if not await _wait_connected(10.0):
		return {"ok": false, "error": "offline"}
	var r := await sync.rpc.request(Protocol.AUTH_DEV, {"email": email, "name": display_name, "device_id": session.device_id})
	if not r.ok:
		return {"ok": false, "error": str(r.e.code)}
	_complete_sign_in(r.r)
	return {"ok": true}


## Signs out and deletes this account's local data from the device.
## Unsynced changes are lost, so the UI should warn when pending_count() > 0.
func sign_out() -> void:
	if sync.rpc.is_open() and sync.state != SyncEngine.State.ANON:
		await sync.rpc.request(Protocol.AUTH_LOGOUT, {}, 5.0)
	if OS.has_feature("web"):
		await disable_notifications()  # the next person on this device mustn't get them
	_push_checked = false
	var data_dir := session.data_dir() if session.user_id() != "" else ""
	_set_login({})  # don't sign straight back in from a recent sign-in
	_close_user_data()
	session.clear()
	if data_dir != "":
		_delete_dir(data_dir)
	signed_out.emit()


## Hands a file to the person: a download in the web app, otherwise saved
## to the Downloads folder. Returns {"ok": true, "where": String} or {"ok": false, "error"}.
func save_file(file_name: String, bytes: PackedByteArray, mime: String) -> Dictionary:
	if OS.has_feature("web"):
		JavaScriptBridge.download_buffer(bytes, file_name, mime)
		return {"ok": true, "where": "your downloads"}
	var dir := OS.get_system_dir(OS.SYSTEM_DIR_DOWNLOADS)
	if dir == "":
		dir = OS.get_user_data_dir()
	var path := dir.path_join(file_name)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return {"ok": false, "error": "cannot_save"}
	f.store_buffer(bytes)
	f.close()
	return {"ok": true, "where": path}


## Reminds someone in a group to pay you back (a notification + a line in the
## group's activity; the server works out the amount). Needs a connection.
## Returns {"ok": true, "owed": "€40.00"} or {"ok": false, "error"}.
func remind(scope: String, member_id: String) -> Dictionary:
	if not sync.is_authed():
		return {"ok": false, "error": "offline"}
	var r := await sync.rpc.request(Protocol.REMIND, {"scope": scope, "member_id": member_id}, 10.0)
	if not r.ok:
		return {"ok": false, "error": str(r.e.code)}
	return {"ok": true, "owed": str(r.r.get("owed", ""))}


## Deletes your account on the server (needs a connection), then everything
## of it on this device. Returns {"ok": true} or {"ok": false, "error"}.
func delete_account() -> Dictionary:
	if not await _wait_authed(10.0):
		return {"ok": false, "error": "offline"}
	var r := await sync.rpc.request(Protocol.ACCOUNT_DELETE, {})
	if not r.ok:
		return {"ok": false, "error": str(r.e.code)}
	if OS.has_feature("web"):
		await _push_call("disable")  # the server already forgot this device
	var data_dir := session.data_dir()
	_set_login({})
	_close_user_data()
	session.clear()
	_delete_dir(data_dir)
	signed_out.emit()
	return {"ok": true}


func pending_count() -> int:
	return store.pending_count() if store else 0


# ================================================================ internals

func _process(_delta: float) -> void:
	_web_heartbeat()
	_send_reports()
	if _polling:
		return
	_follow_shared_login()
	if _login.is_empty():
		return
	if int(Time.get_unix_time_from_system()) - int(_login.started_unix) > LOGIN_TIMEOUT_S:
		_set_login({})
		sign_in_progress.emit("failed:timeout")
		return
	if Time.get_ticks_msec() >= int(_login.next_poll_ms) and sync.rpc.is_open():
		_poll_login()


func _notification(what: int) -> void:
	# Coming back from the browser: check right away.
	if what == NOTIFICATION_APPLICATION_RESUMED or what == NOTIFICATION_APPLICATION_FOCUS_IN:
		if not _login.is_empty():
			_login.next_poll_ms = 0
		if sync:
			sync.sync_now()
		_check_web_update()


var _next_web_update_check_ms := 0


## Web app: asks the browser whether a newer version was deployed (it only
## checks by itself when the page is opened, and phones keep apps open for
## days). If there is one, the service worker installs it and reloads the page.
func _check_web_update() -> void:
	if not OS.has_feature("web") or Time.get_ticks_msec() < _next_web_update_check_ms:
		return
	_next_web_update_check_ms = Time.get_ticks_msec() + 60_000
	JavaScriptBridge.eval("if (navigator.serviceWorker) { navigator.serviceWorker.getRegistration().then(function (r) { if (r) { return r.update(); } }).catch(function () {}); }", true)


## What the last check of a pending browser sign-in found (for the waiting screen).
var login_check := {"at_ms": 0, "result": ""}


func _poll_login() -> void:
	_polling = true
	var login := _login
	var r := await sync.rpc.request(Protocol.AUTH_GOOGLE_POLL, {"login_id": login.login_id, "poll_token": login.poll_token}, 10.0)
	_polling = false
	login_check = {"at_ms": Time.get_ticks_msec(), "result": str(r.r.get("status", "")) if r.ok else "error: " + str(r.e.get("code", ""))}
	if _login != login:
		return  # cancelled or restarted meanwhile
	_login.next_poll_ms = Time.get_ticks_msec() + POLL_INTERVAL_MS
	if not r.ok:
		if r.e.get("code") == "timeout":
			# No answer: the connection died while the app was in the
			# background (phones do that). Connect again right away.
			sync.rpc.close_now()
			sync.sync_now()
		return
	match r.r.get("status"):
		"done":
			# Leave the saved sign-in in place: other copies of the app may
			# still collect it (the server allows a few; it expires by itself).
			_login = {}
			trace("sign-in: collected the session")
			_complete_sign_in(r.r)
		"failed", "unknown":
			_set_login({})
			sign_in_progress.emit("failed:" + str(r.r.get("reason", r.r.status)))


func _complete_sign_in(r: Dictionary) -> void:
	if session.user_id() != "" and session.user_id() != str(r.user.id):
		_close_user_data()
	session.set_tokens(r.access, r.refresh, r.user)
	trace("sign-in: session saved")
	if ledger == null:
		_open_user_data()
	trace("sign-in: local data open")
	if hlc and r.has("server_time"):
		hlc.offset_ms = int(r.server_time) - HLC.wall_ms()
	sync.begin_authed()
	signed_in.emit()
	trace("sign-in: finished (needs username: %s)" % needs_username())


func _open_user_data() -> void:
	trace("open data: store")
	store = LocalStore.new()
	store.open(session.data_dir())
	trace("open data: store open (%d rows, %d pending)" % [store.confirmed.size(), store.outbox.size()])
	store.changed.connect(func(scopes): data_changed.emit(scopes))
	if sync.server_info.has("server_id"):
		store.bind_server(str(sync.server_info.server_id))
	hlc = HLC.new(session.device_id)
	var stamp := store.max_stamp()
	if stamp != "":
		hlc.observe(stamp)
	ledger = Ledger.new(store, hlc, session.user)
	ledger.fx = fx
	ledger.op_queued.connect(sync.sync_now)
	sync.store = store
	sync.hlc = hlc
	trace("open data: photos")
	blobs = BlobQueue.new()
	blobs.name = "Blobs"
	add_child(blobs)
	blobs.setup(session.data_dir().path_join("blobs"), sync)
	blobs.queue_changed.connect(func(): data_changed.emit([]))
	sync.sync_now()


## Prepares a picked photo (shrink + JPEG), caches it and queues the upload.
## Returns {"ok": true, "receipt": <expense.receipt value>} or {"ok": false, "error"}.
func add_receipt_photo(raw: PackedByteArray) -> Dictionary:
	if blobs == null:
		return {"ok": false, "error": "signed_out"}
	var p := Receipts.prepare(raw)
	if not p.ok:
		return p
	blobs.add_local(p.bytes, p.mime)
	return {"ok": true, "receipt": Receipts.meta(p)}


func _close_user_data() -> void:
	sync.end_authed()
	if store:
		store.compact()
	if blobs:
		blobs.queue_free()
	blobs = null
	store = null
	ledger = null
	hlc = null


func _on_auth_lost() -> void:
	# Keep local data and the user's identity on disk: signing in again with
	# the same account picks up where it left off (unsynced changes included).
	_close_user_data()
	signed_out.emit()


func _on_server_event(method: String, params: Dictionary) -> void:
	if method == Protocol.EVT_AUTH_DONE and not _login.is_empty() and params.get("login_id") == _login.login_id:
		_login.next_poll_ms = 0


func _wait_connected(timeout_s: float) -> bool:
	sync.sync_now()
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while not sync.is_online():
		if Time.get_ticks_msec() > deadline:
			return false
		await get_tree().process_frame
	return true


func _wait_authed(timeout_s: float) -> bool:
	sync.sync_now()
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while not sync.is_authed():
		if Time.get_ticks_msec() > deadline or not is_signed_in() or not sync.enabled:
			return false
		await get_tree().process_frame
	return true


static func _delete_dir(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	for d in DirAccess.get_directories_at(path):
		_delete_dir(path.path_join(d))
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	DirAccess.remove_absolute(path)

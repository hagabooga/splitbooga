class_name ServerRoot
extends Node
## The backend: a headless Godot node serving JSON-RPC over WebSocket, plus a
## tiny HTTP endpoint for Google's OAuth redirect. Started by main.gd with
## `-- --server`, or created directly by tests with a custom config.

const Conn := WsServer.Conn

var config := {
	"port": 8080,               # WebSocket (app traffic)
	"http_port": 8081,          # HTTP (Google OAuth callback, /healthz)
	"bind": "*",
	"data_dir": "user://server",
	# Public base URL of the HTTP port as Google sees it, e.g.
	# "https://api.example.com" behind Caddy. Default: http://localhost:<http_port>
	"public_url": "",
	"google_client_id": "",
	"google_client_secret": "",
	# DEV ONLY: allows auth.dev (sign in as any email, no Google). Never enable in production.
	"dev_auth": false,
	"log": true,
	# ---- abuse limits
	"max_connections": 5000,
	"unauthed_timeout_s": 900,          # close sockets that never sign in
	"rate_per_s": 30.0,                 # requests per connection (token bucket)
	"rate_burst": 120.0,
	"blob_quota_bytes": 200 * 1024 * 1024,  # receipt photos per user
	"max_pending_uploads": 20,
	"max_group_members": 200,
	# Daily exchange rates from the internet (for "≈ total in one currency").
	"fx_rates": true,
	# Web push: the server's P-256 private key (PEM, base64-encoded; settings.env
	# PUSH_KEY, created by "run host"). "" = notifications off.
	"push_key": "",
	# ---- daily encrypted backups (off while backup_dir is "")
	"backup_dir": "",
	"backup_password": "",
	"backup_every_h": 24,
}

var db: ServerDB
var auth: AuthService
var google: GoogleAuth
var sync: SyncService
var blobs: BlobStore
var fx: FxRates
var push: PushService
var ws: WsServer
var http: HttpServer

var _handlers := {}    # method -> {"fn": Callable, "auth": bool}
var _user_conns := {}  # user_id -> {conn_id: Conn}
var _started := false


func _init(cfg: Dictionary = {}) -> void:
	name = "ServerRoot"
	config.merge(cfg, true)


func start() -> Error:
	db = ServerDB.new()
	if not db.open(config.data_dir):
		_log("FATAL: cannot open database in %s: %s" % [config.data_dir, db.last_error])
		return ERR_CANT_OPEN
	sync = SyncService.new(db)
	sync.max_group_members = int(config.max_group_members)
	auth = AuthService.new(db, sync)
	blobs = BlobStore.new(db, config.data_dir)
	blobs.quota_bytes = int(config.blob_quota_bytes)
	blobs.max_pending = int(config.max_pending_uploads)
	fx = FxRates.new(db, self)

	ws = WsServer.new()
	ws.max_connections = int(config.max_connections)
	ws.on_open = _on_open
	ws.on_message = _on_message
	ws.on_close = _on_close
	var err := ws.listen(int(config.port), str(config.bind))
	if err != OK:
		_log("FATAL: cannot listen on ws port %s (error %d)" % [config.port, err])
		return err

	http = HttpServer.new()
	http.handler = _on_http
	err = http.listen(int(config.http_port), str(config.bind))
	if err != OK:
		_log("FATAL: cannot listen on http port %s (error %d)" % [config.http_port, err])
		ws.stop()
		return err

	var public_url: String = config.public_url if config.public_url != "" else "http://localhost:%d" % http.port()
	google = GoogleAuth.new(config.google_client_id, config.google_client_secret,
		public_url.trim_suffix("/") + "/auth/google/callback", self)
	push = PushService.new(db, self, str(config.push_key), public_url.trim_suffix("/"))
	push.logger = _log

	_register_handlers()
	_maintenance()
	var maintenance := Timer.new()
	maintenance.wait_time = 6 * 3600
	maintenance.autostart = true
	maintenance.timeout.connect(_maintenance)
	add_child(maintenance)
	var hourly := Timer.new()
	hourly.wait_time = 3600
	hourly.autostart = true
	hourly.timeout.connect(func():
		add_due_recurring()
		backup_if_due()
		if config.fx_rates:
			fx.refresh_if_old())
	add_child(hourly)
	add_due_recurring()
	if config.fx_rates:
		fx.refresh_if_old.call_deferred()  # HTTPRequest needs the node in a running tree
	_started = true
	_log("splitbooga server: ws port %d, http port %d, data %s" % [ws.port(), http.port(), ProjectSettings.globalize_path(config.data_dir)])
	_log("google sign-in: %s (redirect %s)" % ["configured" if google.configured() else "NOT configured", google.redirect_uri])
	if config.dev_auth:
		_log("WARNING: --dev-auth is ON. Anyone can sign in as any email. Development only.")
	if str(config.backup_dir) != "":
		_log("backups: daily to %s" % config.backup_dir)
		backup_if_due()
	else:
		_log("backups: OFF (no backup folder set)")
	return OK


## Adds the repeating expenses that are due (and tells the groups' members).
func add_due_recurring() -> int:
	var n := sync.add_due_recurring(Time.get_date_string_from_system())
	if n > 0:
		_log("repeating expenses: added %d" % n)
	_notify(sync.take_touched(), null)
	return n


## Writes an encrypted backup when the last one is older than backup_every_h
## (or now, with `force`). Returns Backup.create()'s result, or {} if not due.
func backup_if_due(force: bool = false) -> Dictionary:
	if str(config.backup_dir) == "":
		return {}
	var now := int(Time.get_unix_time_from_system())
	var last := int(db.get_meta_value("last_backup_unix", "0"))
	if not force and now - last < int(config.backup_every_h) * 3600:
		return {}
	var r := Backup.create(db, str(config.data_dir), str(config.backup_dir), str(config.backup_password))
	if r.ok:
		db.set_meta_value("last_backup_unix", str(now))
		_log("backup: %s (%d KB, %d photos)" % [r.path, r.bytes / 1024, r.photos])
	else:
		_log("backup FAILED: %s" % r.error)
	return r


func port() -> int:
	return ws.port() if ws else 0


func http_port() -> int:
	return http.port() if http else 0


func stop() -> void:
	if not _started:
		return
	_started = false
	ws.stop()
	http.stop()
	db.close()


func _process(_delta: float) -> void:
	if _started:
		ws.poll()
		http.poll()
		push.poll()
		_close_idle_unauthed()


var _next_idle_check_ms := 0


func _close_idle_unauthed() -> void:
	var now := Time.get_ticks_msec()
	if now < _next_idle_check_ms:
		return
	_next_idle_check_ms = now + 1000
	var limit := int(float(config.unauthed_timeout_s) * 1000.0)
	for c in ws.connections():
		if c.open and c.user_id == "" and now - c.opened_ms > limit:
			ws.close(c, 1008, "sign-in timeout")


func _maintenance() -> void:
	db.prune()
	blobs.prune()
	var abandoned := sync.delete_abandoned_groups()
	if abandoned > 0:
		_log("deleted %d group(s) everyone had left" % abandoned)
	sync.take_touched()  # nobody is left in those groups to tell


func _exit_tree() -> void:
	stop()


# =============================================================== plumbing

func _register_handlers() -> void:
	_on(Protocol.HELLO, _h_hello, false)
	_on(Protocol.AUTH_GOOGLE_START, _h_google_start, false)
	_on(Protocol.AUTH_GOOGLE_POLL, _h_google_poll, false)
	if config.dev_auth:
		_on(Protocol.AUTH_DEV, _h_dev_auth, false)
	_on(Protocol.AUTH_REFRESH, _h_refresh, false)
	_on(Protocol.AUTH_LOGOUT, _h_logout, true)
	_on(Protocol.CLIENT_REPORT, _h_client_report, false)
	_on(Protocol.PROFILE_SET_USERNAME, _h_set_username, true)
	_on(Protocol.ACCOUNT_DELETE, _h_delete_account, true)
	_on(Protocol.PUSH_SUBSCRIBE, _h_push_subscribe, true)
	_on(Protocol.PUSH_UNSUBSCRIBE, _h_push_unsubscribe, true)
	_on(Protocol.REMIND, _h_remind, true)
	_on(Protocol.USERS_SEARCH, _h_search_users, true)
	_on(Protocol.SYNC_PUSH, _h_push, true)
	_on(Protocol.SYNC_PULL, _h_pull, true)
	_on(Protocol.BLOB_BEGIN, func(c, p): return blobs.begin(c.user_id, p), true)
	_on(Protocol.BLOB_CHUNK, func(c, p): return blobs.chunk(c.user_id, p), true)
	_on(Protocol.BLOB_END, func(c, p): return blobs.finish(c.user_id, p), true)
	_on(Protocol.BLOB_GET, func(c, p): return blobs.get_chunk(c.user_id, p), true)


func _on(method: String, fn: Callable, needs_auth: bool) -> void:
	_handlers[method] = {"fn": fn, "auth": needs_auth}


func _on_open(c: Conn) -> void:
	_log("conn %d open from %s" % [c.id, c.ip])


func _on_close(c: Conn) -> void:
	_unbind(c)
	_report_lines.erase(c.id)
	_log("conn %d closed" % c.id)


func _on_message(c: Conn, text: String) -> void:
	var msg: Variant = Protocol.decode(text)
	if not (msg is Dictionary) or msg.get("t") != "req" or not (msg.get("id") is int) or not (msg.get("m") is String):
		ws.send(c, Protocol.encode(Protocol.err(-1, "bad_message")))
		return
	if not c.take_token(float(config.rate_per_s), float(config.rate_burst)):
		ws.send(c, Protocol.encode(Protocol.err(msg.id, "rate_limited", "too many requests, slow down")))
		return
	var p: Variant = msg.get("p", {})
	_dispatch(c, msg.id, msg.m, p if p is Dictionary else {})


func _dispatch(c: Conn, id: int, method: String, p: Dictionary) -> void:
	var h: Variant = _handlers.get(method)
	if h == null:
		ws.send(c, Protocol.encode(Protocol.err(id, "unknown_method", method)))
		return
	if h.auth and c.user_id == "":
		ws.send(c, Protocol.encode(Protocol.err(id, "unauthorized")))
		return
	var res: Variant = await h.fn.call(c, p)
	if c.closed:
		return
	if not (res is Dictionary):
		_log("handler %s crashed" % method)
		ws.send(c, Protocol.encode(Protocol.err(id, "server_error")))
	elif res.has("__err"):
		ws.send(c, Protocol.encode(Protocol.err(id, str(res["__err"]), str(res.get("__msg", "")))))
	else:
		ws.send(c, Protocol.encode(Protocol.ok(id, res)))


func _bind(c: Conn, uid: String, sid: String) -> void:
	_unbind(c)
	c.user_id = uid
	c.session_id = sid
	if not _user_conns.has(uid):
		_user_conns[uid] = {}
	_user_conns[uid][c.id] = c


func _unbind(c: Conn) -> void:
	if c.user_id != "" and _user_conns.has(c.user_id):
		_user_conns[c.user_id].erase(c.id)
		if _user_conns[c.user_id].is_empty():
			_user_conns.erase(c.user_id)
	c.user_id = ""
	c.session_id = ""


## Tells every connected member of each changed scope to pull (and sends
## push notifications for what's new).
func _notify(touched: Dictionary, origin: Conn) -> void:
	_push_notifications(sync.take_notifications())
	for scope in touched:
		var evt := Protocol.encode(Protocol.evt(Protocol.EVT_CHANGED, {"scope": scope, "seq": touched[scope]}))
		for uid in db.scope_user_ids(scope):
			for cid in _user_conns.get(uid, {}):
				var c: Conn = _user_conns[uid][cid]
				if c != origin:
					ws.send(c, evt)


## Turns new activity into notification messages for the people it concerns:
## an expense -> those sharing it; a payment -> the two people in it; a
## comment -> the group; being added -> the person added. Never the one who did it.
func _push_notifications(list: Array) -> void:
	if list.is_empty() or not push.configured():
		return
	for n in list:
		var scope: String = n.scope
		var actor: String = str(n.actor)
		var s: Dictionary = n.summary
		var g := db.get_entity(Schema.scope_id(scope))
		var group_name := str(Merge.value(g, "name")) if not g.is_empty() else "splitbooga"
		var who := _name_in(scope, actor)
		var to: Array = []
		var body := ""
		match n.type:
			"expense":
				var e := db.get_entity(n.id)
				var amount := Money.format(int(s.get("amount", 0)), str(s.get("currency", "USD")))
				to = _users_of(Schema.member_refs("expense", "fin", Merge.value(e, "fin")))
				if Merge.value(e, "recurring") != null:
					body = "%s was added (repeating) · %s" % [s.get("title", ""), amount]
				else:
					body = "%s added %s · %s" % [who, s.get("title", ""), amount]
			"settlement":
				to = _users_of([s.get("from", ""), s.get("to", "")])
				body = "%s paid %s %s" % [_member_name(str(s.get("from", ""))), _member_name(str(s.get("to", ""))),
					Money.format(int(s.get("amount", 0)), str(s.get("currency", "USD")))]
			"comment":
				var parent := db.get_entity(str(s.get("parent_id", "")))
				to = db.active_user_ids(scope)
				body = "%s on %s: %s" % [who, str(Merge.value(parent, "description")) if not parent.is_empty() else "a payment", s.get("title", "")]
			"member":
				var added: Variant = Merge.value(db.get_entity(n.id), "user_id")
				if added is String:
					to = [added]
				body = "%s added you to %s" % [who, group_name]
		to.erase(actor)
		if not to.is_empty() and body != "":
			push.notify(to, group_name, body, scope)


## Accounts behind these member ids.
func _users_of(member_ids: Array) -> Array:
	var out := []
	for mid in member_ids:
		var u: Variant = Merge.value(db.get_entity(str(mid)), "user_id")
		if u is String and not out.has(u):
			out.append(u)
	return out


func _member_name(member_id: String) -> String:
	var m := db.get_entity(member_id)
	return str(Merge.value(m, "display_name")) if not m.is_empty() else "Someone"


## How `user_id` is named in this group ("Someone" for the server itself).
func _name_in(scope: String, user_id: String) -> String:
	var mid := db.member_id_for(scope, user_id)
	return _member_name(mid) if mid != "" else "Someone"


static func _err(code: String, msg: String = "") -> Dictionary:
	return {"__err": code, "__msg": msg}


var _log_file: FileAccess
const LOG_MAX_BYTES := 5 * 1024 * 1024


## Prints a line and appends it to <data_dir>/server.log (the previous file is
## kept as server.log.1 once it passes LOG_MAX_BYTES).
func _log(line: String) -> void:
	if not config.log:
		return
	var text := "[%s] %s" % [Time.get_datetime_string_from_system(true), line]
	print(text)
	if _log_file == null:
		var path: String = str(config.data_dir).path_join("server.log")
		if FileAccess.file_exists(path) and FileAccess.open(path, FileAccess.READ).get_length() > LOG_MAX_BYTES:
			DirAccess.rename_absolute(path, path + ".1")
		_log_file = FileAccess.open(path, FileAccess.READ_WRITE) if FileAccess.file_exists(path) else FileAccess.open(path, FileAccess.WRITE)
		if _log_file == null:
			return
		_log_file.seek_end()
	_log_file.store_line(text)
	_log_file.flush()


static func _short(id: Variant) -> String:
	return str(id).left(8)


# =============================================================== RPC handlers

func _h_hello(c: Conn, p: Dictionary) -> Dictionary:
	if p.get("proto") != Protocol.VERSION:
		return _err("proto_mismatch", "server speaks protocol %d" % Protocol.VERSION)
	c.device_id = str(p.get("device_id", "")).left(64)
	var res := {
		"server_time": HLC.wall_ms(), "proto": Protocol.VERSION, "authed": false, "server_id": db.server_id(),
		"google": google.configured(), "dev_auth": bool(config.dev_auth),
		"fx": fx.current(),
		"push_key": push.public_key(),
	}
	if p.has("access"):
		var a := auth.verify_access(p.access)
		if a.is_empty():
			res["reason"] = "invalid_or_expired"
		else:
			_bind(c, a.uid, a.sid)
			res.authed = true
			res["user"] = auth.public_user(db.user_by_id(a.uid))
	_log("conn %d hello: device %s, %s" % [c.id, _short(c.device_id), "signed in as user %s" % _short(c.user_id) if res.authed else "not signed in"])
	return res


func _session_result(c: Conn, r: Dictionary) -> Dictionary:
	if not r.ok:
		return _err(r.code)
	_bind(c, r.user.id, r.session_id)
	return {"user": r.user, "access": r.access, "refresh": r.refresh, "server_time": HLC.wall_ms()}


func _h_google_start(c: Conn, p: Dictionary) -> Dictionary:
	if not google.configured():
		return _err("google_not_configured", "server has no Google OAuth client configured")
	var r := google.start(c.device_id if c.device_id != "" else str(p.get("device_id", "")), c.id, _safe_return_url(p.get("return_url", "")))
	if r.has("error"):
		_log("google: start refused (%s), conn %d" % [r.error, c.id])
		return _err(r.error)
	_log("google: start %s, conn %d" % [_short(r.login_id), c.id])
	return r


var _polls_seen := {}  # login ids already logged as pending (log those once)


func _h_google_poll(c: Conn, p: Dictionary) -> Dictionary:
	var login := _short(p.get("login_id", ""))
	var r := google.poll(p.get("login_id"), p.get("poll_token"))
	if r.status != "done":
		if r.status != "pending" or not _polls_seen.has(login):
			_log("google: poll %s from conn %d -> %s%s" % [login, c.id, r.status, (" (%s)" % r.reason) if r.has("reason") else ""])
		_polls_seen[login] = true
		return r
	_polls_seen.erase(login)
	var session: Dictionary = r.get("session", {})
	var first := not session.is_empty()
	if not first:
		# Another copy of the app collected this sign-in first; this one gets its own session.
		session = auth.open_session(r.user_id, c.device_id if c.device_id != "" else r.device_id)
	var res := _session_result(c, session)
	_log("google: poll %s from conn %d -> %s" % [login, c.id, ("error " + str(res["__err"])) if res.has("__err") else ("signed in" if first else "signed in (another copy, new session)")])
	if not res.has("__err"):
		res["status"] = "done"
	return res


func _h_dev_auth(c: Conn, p: Dictionary) -> Dictionary:
	var email := Schema.normalize_email(p.get("email"))
	if email == "":
		return _err("bad_email")
	var r := auth.sign_in({"sub": "dev:" + email, "email": email, "name": str(p.get("name", ""))}, p.get("device_id", c.device_id))
	_notify(sync.take_touched(), null)
	return _session_result(c, r)


func _h_refresh(c: Conn, p: Dictionary) -> Dictionary:
	return _session_result(c, auth.refresh(p.get("refresh")))


func _h_logout(c: Conn, _p: Dictionary) -> Dictionary:
	auth.logout(c.session_id)
	_unbind(c)
	return {}


func _h_set_username(c: Conn, p: Dictionary) -> Dictionary:
	var r := auth.set_username(c.user_id, p.get("username"))
	if not r.ok:
		return _err(r.code)
	_notify(sync.take_touched(), null)
	# The account's other devices learn the new name right away.
	var evt := Protocol.encode(Protocol.evt(Protocol.EVT_PROFILE, {"user": r.user}))
	for cid in _user_conns.get(c.user_id, {}):
		if cid != c.id:
			ws.send(_user_conns[c.user_id][cid], evt)
	return {"user": r.user}


func _h_delete_account(c: Conn, _p: Dictionary) -> Dictionary:
	var uid := c.user_id
	var r := auth.delete_account(uid)
	if not r.ok:
		return _err(r.code)
	_notify(sync.take_touched(), c)
	# The account's other devices: their sign-in no longer exists.
	for cid in _user_conns.get(uid, {}).keys():
		if cid != c.id:
			ws.close(_user_conns[uid][cid], 1000, "account deleted")
	_unbind(c)
	_log("account %s deleted" % _short(uid))
	return {}


func _h_push_subscribe(c: Conn, p: Dictionary) -> Dictionary:
	if not push.configured():
		return _err("push_not_configured")
	var endpoint: Variant = p.get("endpoint")
	var p256dh: Variant = p.get("p256dh")
	var auth_key: Variant = p.get("auth")
	if not (endpoint is String) or not endpoint.begins_with("https://") or endpoint.length() > 1000 \
			or not (p256dh is String) or p256dh.length() > 200 or not (auth_key is String) or auth_key.length() < 16 or auth_key.length() > 64:
		return _err("bad_request")
	db.upsert_push_sub(endpoint, c.user_id, auth_key, p256dh)
	_log("push: device subscribed for user %s (%s)" % [_short(c.user_id), endpoint.get_slice("/", 2)])
	return {}


func _h_push_unsubscribe(c: Conn, p: Dictionary) -> Dictionary:
	var sub := db.push_sub(str(p.get("endpoint", "")))
	if not sub.is_empty() and str(sub["user_id"]) == c.user_id:
		db.delete_push_sub(str(sub["endpoint"]))
	return {}


const REMIND_EVERY_S := 24 * 3600


## "Please pay me back": tells someone in a group what they owe you (worked
## out here from the group's balances, never taken from the app), as a
## notification and in the group's activity. Once a day per person per group.
func _h_remind(c: Conn, p: Dictionary) -> Dictionary:
	var scope := str(p.get("scope", ""))
	var target := str(p.get("member_id", ""))
	if not Schema.is_valid_scope(scope) or Schema.scope_kind(scope) != "g" or not db.is_active_member(scope, c.user_id):
		return _err("forbidden")
	var mine := db.member_id_for(scope, c.user_id)
	var m := db.get_entity(target)
	var target_user: Variant = Merge.value(m, "user_id") if not m.is_empty() else null
	if m.is_empty() or m.scope != scope or Merge.value(m, "removed") or not (target_user is String) or target == mine:
		return _err("unknown_member")
	var owed := sync.owed_between(scope, target, mine)
	if owed.is_empty():
		return _err("nothing_owed")
	var now := int(Time.get_unix_time_from_system())
	var key := "remind:%s:%s:%s" % [scope, mine, target]
	if now - int(db.get_meta_value(key, "0")) < REMIND_EVERY_S:
		return _err("reminded_recently")
	var curs := owed.keys()
	curs.sort()
	var amounts := []
	for cur in curs:
		amounts.append(Money.format(int(owed[cur]), cur))
	db.begin()
	db.set_meta_value(key, str(now))
	var seq := db.next_seq()
	db.add_activity(seq, scope, c.user_id, "reminder", target, "remind",
		{"title": str(Merge.value(m, "display_name")), "member": target, "owed": ", ".join(amounts)})
	if not db.commit():
		db.rollback()
		return _err("server_error")
	sync.touched[scope] = seq
	_notify(sync.take_touched(), null)
	var g := db.get_entity(Schema.scope_id(scope))
	push.notify([target_user], str(Merge.value(g, "name")), "%s reminds you: you owe them %s" % [_name_in(scope, c.user_id), ", ".join(amounts)], scope)
	return {"owed": ", ".join(amounts)}


## GET /auth/push/pending?endpoint=…&auth=…: a device's service worker,
## woken by an (empty) push, fetches the messages waiting for it. The `auth`
## secret of its subscription proves it's that device.
func _push_pending(query: Dictionary) -> Dictionary:
	var sub := db.push_sub(str(query.get("endpoint", "")))
	var given := str(query.get("auth", "")).to_utf8_buffer()
	var items := []
	if not sub.is_empty() and Tokens.constant_time_equal(given, str(sub["auth"]).to_utf8_buffer()):
		for r in db.take_pushes(str(sub["endpoint"])):
			items.append({"title": str(r["title"]), "body": str(r["body"]), "tag": str(r["tag"])})
	return {"status": 200, "type": "application/json", "body": JSON.stringify(items)}


const REPORT_LINES_PER_CONN := 50
var _report_lines := {}  # conn id -> lines logged so far


## Errors and steps from an app (phones have no readable console) -> server.log.
func _h_client_report(c: Conn, p: Dictionary) -> Dictionary:
	var lines: Variant = p.get("lines")
	if not (lines is Array):
		return _err("bad_request")
	for l in lines:
		var n: int = _report_lines.get(c.id, 0)
		if n >= REPORT_LINES_PER_CONN:
			break
		_report_lines[c.id] = n + 1
		_log("app conn %d (device %s, %s): %s" % [c.id, _short(c.device_id), str(p.get("build", "?")).left(40),
			str(l).left(800).replace("\n", " | ")])
	return {}


const SEARCH_MIN_CHARS := 2
const SEARCH_LIMIT := 20


## People whose username starts with `q` (yourself excluded): {"users": [{"id", "username"}]}.
func _h_search_users(c: Conn, p: Dictionary) -> Dictionary:
	var q := Schema.username_query(p.get("q"))
	if q.length() < SEARCH_MIN_CHARS:
		return {"users": []}
	return {"users": db.search_usernames(q, SEARCH_LIMIT, c.user_id)}


func _h_push(c: Conn, p: Dictionary) -> Dictionary:
	var ops: Variant = p.get("ops")
	if not (ops is Array) or ops.size() > Protocol.PUSH_BATCH:
		return _err("bad_request", "ops must be an array of at most %d" % Protocol.PUSH_BATCH)
	var r := sync.push(c.user_id, ops)
	if r.has("error"):
		return _err(r.error)
	_notify(sync.take_touched(), c)
	for op in ops:
		if op is Dictionary and op.get("type") == "recurring":
			add_due_recurring()  # a new rule may start in the past: catch up now
			break
	return r


func _h_pull(c: Conn, p: Dictionary) -> Dictionary:
	var cursors: Variant = p.get("cursors", {})
	if not (cursors is Dictionary):
		return _err("bad_request")
	for k in cursors:
		if not (cursors[k] is int):
			return _err("bad_request", "cursor values must be ints")
	return sync.pull(c.user_id, cursors)


# =============================================================== HTTP

func _on_http(method: String, path: String, query: Dictionary) -> Dictionary:
	if path == "/healthz":
		return {"status": 200, "type": "text/plain", "body": "ok"}
	if path == "/auth/report":
		_page_report(query)
		return {"status": 200, "type": "text/plain", "body": ""}
	if path == "/auth/push/pending":
		return _push_pending(query)
	if path != "/auth/google/callback":
		return {"status": 404, "type": "text/plain", "body": "not found"}
	if method != "GET":
		return {"status": 405, "type": "text/plain", "body": "method not allowed"}
	var back := google.return_url_for(str(query.get("state", "")))
	var cb: Dictionary = await google.handle_callback(query)
	if not cb.ok:
		_log("google: callback %s failed: %s" % [_short(query.get("state", "")), cb.message])
		return _page("Sign-in failed", cb.message, back)
	var r := auth.sign_in(cb.identity, cb.attempt.device_id)
	if not r.ok:
		google._fail(cb.state, r.code)
		_log("google: callback %s: account error %s" % [_short(cb.state), r.code])
		return _page("Sign-in failed", "Your Google account could not be signed in (%s)." % r.code, back)
	google.complete(cb.state, r)
	_log("google: callback %s ok, user %s; app conn %d %s" % [_short(cb.state), _short(r.user.id), int(cb.attempt.conn_id),
		"still open" if ws.get_conn(int(cb.attempt.conn_id)) != null else "gone"])
	_notify(sync.take_touched(), null)
	# Wake the app that started this sign-in, if its socket is still open.
	var conn: Variant = ws.get_conn(int(cb.attempt.conn_id))
	if conn != null:
		ws.send(conn, Protocol.encode(Protocol.evt(Protocol.EVT_AUTH_DONE, {"login_id": cb.state})))
	var msg := "Signed in as %s. " % r.user.email
	msg += "Go back to splitbooga to continue." if back != "" else "You can close this tab and return to splitbooga."
	return _page("You're signed in", msg, back, true)


const PAGE_REPORTS_PER_10_MIN := 200
var _page_reports := 0
var _page_reports_reset_ms := 0


## Errors from the web page itself (index.html's reporter: browser errors,
## engine crashes, "the app stopped running"), which can't use the WebSocket.
func _page_report(query: Dictionary) -> void:
	var now := Time.get_ticks_msec()
	if now >= _page_reports_reset_ms:
		_page_reports = 0
		_page_reports_reset_ms = now + 600_000
	if _page_reports >= PAGE_REPORTS_PER_10_MIN:
		return
	_page_reports += 1
	_log("web page %s: %s" % [str(query.get("k", "?")).left(20), str(query.get("m", "")).left(1500).replace("\n", " | ")])


## A web app address the result page may link back to: this machine
## (local testing) or the public site. Anything else is dropped.
func _safe_return_url(u: Variant) -> String:
	if not (u is String) or u.length() > 300 or u.contains("\"") or u.contains("<"):
		return ""
	for prefix in ["http://localhost:", "http://localhost/", "http://127.0.0.1:"]:
		if u.begins_with(prefix):
			return u
	var site := google.redirect_uri.get_slice("/auth/", 0)  # e.g. https://splitbooga.example.com
	if site.begins_with("https://") and (u == site or u.begins_with(site + "/")):
		return u
	return ""


## `close_tab`: when the app opened this sign-in in a tab of its own, close it
## so the person lands back in the app (browsers ignore this otherwise, and
## the link stays for that case).
func _page(title: String, message: String, back_url: String = "", close_tab: bool = false) -> Dictionary:
	var link := ""
	if back_url != "":
		link = "<p><a href=\"%s\" style=\"display:inline-block;margin-top:1rem;padding:.8rem 1.6rem;background:#c4456a;color:#fff;border-radius:12px;text-decoration:none\">Back to splitbooga</a></p>" % back_url.xml_escape()
	if close_tab:
		link += "<script>setTimeout(function () { window.close(); }, 800);</script>"
	var body := """<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>%s</title><style>body{font-family:system-ui,sans-serif;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0;background:#fff8f8;color:#2a2433}
main{max-width:28rem;padding:2rem;text-align:center}h1{font-size:1.4rem}</style></head>
<body><main><h1>%s</h1><p>%s</p>%s</main></body></html>""" % [title.xml_escape(), title.xml_escape(), message.xml_escape(), link]
	return {"status": 200, "type": "text/html", "body": body}

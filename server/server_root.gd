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
	# Addresses the site was reached at before (comma-separated https URLs),
	# still served by Caddy: the sign-in page may link back to them too.
	"old_public_urls": "",
	"google_client_id": "",
	"google_client_secret": "",
	# DEV ONLY: allows auth.dev (sign in as any email, no Google). Never enable in production.
	"dev_auth": false,
	"log": true,
	# ---- abuse limits
	"max_connections": 500,             # each can hold a few MB of buffers
	"max_conns_per_user": 20,
	"unauthed_timeout_s": 900,          # close sockets that never sign in
	"rate_per_s": 30.0,                 # requests per connection (token bucket)
	"rate_burst": 120.0,
	"blob_quota_bytes": 200 * 1024 * 1024,  # receipt photos per user
	"max_pending_uploads": 20,
	"ops_per_hour": 6000,               # changes saved, per account
	"searches_per_minute": 120,         # people searches, per account
	"reports_per_10_min": 1000,         # app log lines, everyone together
	"max_group_members": 200,
	# Daily exchange rates from the internet (for "≈ total in one currency").
	"fx_rates": true,
	# Web push: the server's P-256 private key (PEM, base64-encoded; settings.env
	# PUSH_KEY, created by "run host"). "" = notifications off.
	"push_key": "",
	"push_hosts": [],                    # more push services to accept (tests)
	# Inviting people by email (Mailer): a Resend API key ("" = off) and the
	# sender (default: invites@mail.<the public address>).
	"resend_api_key": "",
	"email_from": "",
	"emails_per_day": 90,                # everyone together (Resend's free plan: 100)
	"invites_per_day": 10,               # per account
	"all_invites_per_day": 60,           # everyone together (leaves some for sign-in codes)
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
var mailer: Mailer
var invites: Invites
var passwords: PasswordAuth
var ws: WsServer
var http: HttpServer
var security: SecurityLog

var _handlers := {}    # method -> {"fn": Callable, "auth": bool}
var _user_conns := {}  # user_id -> {conn_id: Conn}
var _started := false


func _init(cfg: Dictionary = {}) -> void:
	name = "ServerRoot"
	config.merge(cfg, true)
	_log_file = LogFile.new(str(config.data_dir).path_join("server.log"))
	security = SecurityLog.new(LogFile.new(str(config.data_dir).path_join("security.log")) if config.log else null)


func start() -> Error:
	if config.dev_auth and str(config.public_url).begins_with("https://"):
		_log("FATAL: --dev-auth lets anyone sign in as anyone; refusing to use it on a public address (%s)" % config.public_url)
		return ERR_UNAUTHORIZED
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
	http.on_refused = func(place: String, what: String): security.add(place, "bad web request", what)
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
	push.extra_hosts = config.push_hosts
	var sender := str(config.email_from).strip_edges()
	if sender == "":
		sender = "Boogawise <invites@mail.%s>" % public_url.get_slice("/", 2)
	mailer = Mailer.new(db, self, str(config.resend_api_key), sender, public_url)
	mailer.logger = _log
	invites = Invites.new(db, sync, mailer)
	invites.per_day = int(config.all_invites_per_day)
	invites.emails_per_day = int(config.emails_per_day)
	passwords = PasswordAuth.new(db, auth, mailer, self)
	passwords.emails_per_day = int(config.emails_per_day)
	invites.per_user_per_day = int(config.invites_per_day)
	http.post_paths = [Mailer.STOP_PATH]  # mail apps' own "unsubscribe" button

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
	_log("boogawise server: ws port %d, http port %d, data %s" % [ws.port(), http.port(), ProjectSettings.globalize_path(config.data_dir)])
	_log("google sign-in: %s (redirect %s)" % ["configured" if google.configured() else "NOT configured", google.redirect_uri])
	_log("email invites and password sign-in: %s" % ("on" if mailer.configured() else "off (no RESEND_API_KEY)" if str(config.resend_api_key) == "" else "off (needs a public https address)"))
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
	security.tick(true)
	db.close()


func _process(_delta: float) -> void:
	if _started:
		ws.poll()
		http.poll()
		push.poll()
		security.tick()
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
	var authors := sync.backfill_authors()
	if authors > 0:
		_log("recorded who added %d older expense(s) and payment(s)" % authors)
	var emails := sync.hide_member_emails()
	if emails > 0:
		_log("took %d email address(es) out of group member records" % emails)
	_notify(sync.take_touched(), null)
	_age_logs()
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
	_on(Protocol.PASSWORD_BEGIN, _h_password_begin, false)
	_on(Protocol.PASSWORD_SIGN_IN, _h_password_sign_in, false)
	_on(Protocol.PASSWORD_CODE, _h_password_code, false)
	_on(Protocol.PASSWORD_SET, _h_password_set, false)
	_on(Protocol.AUTH_REFRESH, _h_refresh, false)
	_on(Protocol.AUTH_LOGOUT, _h_logout, true)
	_on(Protocol.CLIENT_REPORT, _h_client_report, false)
	_on(Protocol.PROFILE_SET_USERNAME, _h_set_username, true)
	_on(Protocol.ACCOUNT_DELETE, _h_delete_account, true)
	_on(Protocol.PUSH_SUBSCRIBE, _h_push_subscribe, true)
	_on(Protocol.PUSH_UNSUBSCRIBE, _h_push_unsubscribe, true)
	_on(Protocol.REMIND, _h_remind, true)
	_on(Protocol.USERS_SEARCH, _h_search_users, true)
	_on(Protocol.INVITE, _h_invite, true)
	_on(Protocol.INVITE_LIST, func(c, p): return invites.list_for(c.user_id, p.get("token")), true)
	_on(Protocol.INVITE_INFO, _h_invite_info, false)
	_on(Protocol.INVITE_ACCEPT, _h_invite_accept, true)
	_on(Protocol.INVITE_DECLINE, _h_invite_decline, true)
	_on(Protocol.SYNC_PUSH, _h_push, true)
	_on(Protocol.SYNC_PULL, _h_pull, true)
	_on(Protocol.BLOB_BEGIN, func(c, p): return blobs.begin(c.user_id, p), true)
	_on(Protocol.BLOB_CHUNK, func(c, p): return blobs.chunk(c.user_id, p), true)
	_on(Protocol.BLOB_END, func(c, p): return blobs.finish(c.user_id, p), true)
	_on(Protocol.BLOB_GET, func(c, p): return blobs.get_chunk(c.user_id, p), true)


func _on(method: String, fn: Callable, needs_auth: bool) -> void:
	_handlers[method] = {"fn": fn, "auth": needs_auth}


func _on_open(c: Conn) -> void:
	_log("conn %d open" % c.id)


func _on_close(c: Conn) -> void:
	_unbind(c)
	_report_lines.erase(c.id)
	passwords.forget_connection(c.id)
	_log("conn %d closed" % c.id)


func _on_message(c: Conn, text: String) -> void:
	var msg: Variant = Protocol.decode(text)
	if not (msg is Dictionary) or msg.get("t") != "req" or not (msg.get("id") is int) or not (msg.get("m") is String):
		_log_security(c, "message that isn't the app's")
		ws.send(c, Protocol.encode(Protocol.err(-1, "bad_message")))
		return
	if not c.take_token(float(config.rate_per_s), float(config.rate_burst)):
		_log_security(c, "too many requests")
		ws.send(c, Protocol.encode(Protocol.err(msg.id, "rate_limited", "too many requests, slow down")))
		return
	var p: Variant = msg.get("p", {})
	_dispatch(c, msg.id, msg.m, p if p is Dictionary else {})


func _dispatch(c: Conn, id: int, method: String, p: Dictionary) -> void:
	var h: Variant = _handlers.get(method)
	if h == null:
		_log_security(c, "asked for something that doesn't exist", method.left(40))
		ws.send(c, Protocol.encode(Protocol.err(id, "unknown_method", method)))
		return
	if h.auth and c.user_id == "":
		_log_security(c, "not signed in", method)
		ws.send(c, Protocol.encode(Protocol.err(id, "unauthorized")))
		return
	var res: Variant = await h.fn.call(c, p)
	if c.closed:
		return
	if not (res is Dictionary):
		_log("handler %s crashed" % method)
		ws.send(c, Protocol.encode(Protocol.err(id, "server_error")))
	elif res.has("__err"):
		if SUSPECT.has(res["__err"]):
			_log_security(c, SUSPECT[res["__err"]], str(res.get("__note", method)))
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
	if _user_conns[uid].size() > int(config.max_conns_per_user):
		ws.close(_user_conns[uid][_user_conns[uid].keys().min()], 1008, "too many connections")  # the oldest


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
		var group_name := str(Merge.value(g, "name")) if not g.is_empty() else "Boogawise"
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


var _budgets := {}  # what -> {"used", "reset_ms"}


## Whether `n` more of `what` fit in its limit per `window_ms` (and counts them).
func _within(what: String, n: int, limit: int, window_ms: int) -> bool:
	var now := Time.get_ticks_msec()
	if _budgets.size() > 5000:
		for k in _budgets.keys():
			if now >= _budgets[k].reset_ms:
				_budgets.erase(k)
	var b: Dictionary = _budgets.get(what, {})
	if b.is_empty() or now >= b.reset_ms:
		b = {"used": 0, "reset_ms": now + window_ms}
		_budgets[what] = b
	if b.used + n > limit:
		return false
	b.used += n
	return true


static func _err(code: String, msg: String = "") -> Dictionary:
	return {"__err": code, "__msg": msg}


var _log_file: LogFile


## Prints a line and appends it to <data_dir>/server.log.
func _log(line: String) -> void:
	if config.log:
		print(_log_file.add(line))


func _age_logs() -> void:
	if config.log:
		_log_file.age()
		security.file.age()


## Answers that go into the security log, and as what.
const SUSPECT := {
	"wrong_login": "wrong password", "wrong_code": "wrong emailed code", "too_many_tries": "too many wrong passwords",
	"too_many_codes": "too many emailed codes", "try_again": "sealed password that doesn't open",
	"bad_refresh": "old or unknown sign-in", "forbidden": "asked for something that isn't theirs",
	"rate_limited": "over a limit", "not_a_photo": "upload that isn't a photo", "bad_mime": "upload that isn't a photo",
}


func _log_security(c: Conn, kind: String, what: String = "") -> void:
	security.add(c.place, kind, ("%s (conn %d%s)" % [what, c.id, ", user " + _short(c.user_id) if c.user_id != "" else ""]).strip_edges())


static func _short(id: Variant) -> String:
	return LogFile.one_line(str(id).left(8))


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
		"email_invites": mailer.configured(), "passwords": passwords.configured(),
	}
	if p.has("access"):
		var a := auth.verify_access(p.access)
		if a.is_empty():
			res["reason"] = "invalid_or_expired"
			if not auth.made_here(p.access):  # (an old one is nothing special)
				_log_security(c, "forged sign-in")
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
	var back := _safe_return_url(p.get("return_url", ""))
	var redirect := ""
	if back.begins_with("https://"):  # one of our sites: come back to the same one
		redirect = "https://" + back.get_slice("/", 2) + "/auth/google/callback"
	var r := google.start(c.device_id if c.device_id != "" else str(p.get("device_id", "")), c.id, back, redirect)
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
		_log_security(c, "signed in", "with Google")
	return res


func _h_dev_auth(c: Conn, p: Dictionary) -> Dictionary:
	var email := Schema.normalize_email(p.get("email"))
	if email == "":
		return _err("bad_email")
	var r := auth.sign_in({"sub": "dev:" + email, "email": email, "name": str(p.get("name", "")), "sure": true}, p.get("device_id", c.device_id))
	_notify(sync.take_touched(), null)
	return _session_result(c, r)


# ---- email + password (see PasswordAuth)

func _h_password_begin(c: Conn, p: Dictionary) -> Dictionary:
	var r := await passwords.begin(c.id, p.get("email"))
	return _err(r.error) if r.has("error") else r


func _h_password_sign_in(c: Conn, p: Dictionary) -> Dictionary:
	var r := passwords.sign_in(c.id, c.place, _device_of(c, p), p)
	_log("password: sign-in on conn %d: %s" % [c.id, "ok, user " + _short(r.user.id) if r.ok else r.code])
	var res := _session_result(c, r)
	if r.ok:
		_log_security(c, "signed in", "with a password")
	else:
		res["__note"] = "account %s" % (_short(r.about) if r.get("about", "") != "" else "that doesn't exist") if r.has("about") else "sign-in"
	return res


func _h_password_code(c: Conn, p: Dictionary) -> Dictionary:
	var r := await passwords.send_code(c.place, p.get("email"))
	_log("password: code for conn %d: %s" % [c.id, r.get("error", "sent")])
	return _err(r.error) if r.has("error") else r


func _h_password_set(c: Conn, p: Dictionary) -> Dictionary:
	var r := passwords.set_password(c.id, c.place, _device_of(c, p), p)
	_log("password: set on conn %d: %s" % [c.id, ("ok, user " + _short(r.user.id)) if r.ok else r.code])
	if not r.ok:
		return _err(r.code)
	if r.existed:
		# Whoever else was signed in to it isn't any more.
		for other in _user_conns.get(r.user.id, {}).values():
			if other != c:
				ws.close(other, 1000, "password changed")
		_tell_password_changed(r.user.email)
	_notify(sync.take_touched(), null)
	var res := _session_result(c, r)
	_log_security(c, "signed in", "with a new password" if r.existed else "new account with a password")
	return res


func _tell_password_changed(email: String) -> void:
	db.log_email("notice", "", mailer.address_id(email))
	await mailer.send_password_changed(email, "changed/" + Tokens.random_token(16))


func _device_of(c: Conn, p: Dictionary) -> String:
	return c.device_id if c.device_id != "" else str(p.get("device_id", "")).left(64)


func _h_refresh(c: Conn, p: Dictionary) -> Dictionary:
	return _session_result(c, auth.refresh(p.get("refresh")))


func _h_logout(c: Conn, _p: Dictionary) -> Dictionary:
	auth.logout(c.session_id)
	for other in _user_conns.get(c.user_id, {}).values():
		if other != c and other.session_id == c.session_id:
			ws.close(other, 1000, "signed out")  # the same sign-in, open twice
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
	if not push.is_push_endpoint(endpoint) \
			or not (p256dh is String) or p256dh.length() > 200 or not (auth_key is String) or auth_key.length() < 16 or auth_key.length() > 64:
		return _err("bad_request")
	var known := db.push_sub(endpoint)
	if not known.is_empty() and str(known["user_id"]) != c.user_id \
			and not Tokens.constant_time_equal(auth_key.to_utf8_buffer(), str(known["auth"]).to_utf8_buffer()):
		return _err("forbidden")  # someone else's device
	db.upsert_push_sub(endpoint, c.user_id, auth_key, p256dh)
	_log("push: device subscribed for user %s (%s)" % [_short(c.user_id), endpoint.get_slice("/", 2)])
	return {}


func _h_push_unsubscribe(c: Conn, p: Dictionary) -> Dictionary:
	var sub := db.push_sub(str(p.get("endpoint", "")))
	if not sub.is_empty() and str(sub["user_id"]) == c.user_id:
		db.delete_push_sub(str(sub["endpoint"]))
	return {}


const INVITE_TRIES_PER_HOUR := 40


## Emails someone an invite to a group (see Invites). They're in the group
## right away as someone who hasn't joined, also when the email can't be sent
## ("sent": false): then it can be tried again.
func _h_invite(c: Conn, p: Dictionary) -> Dictionary:
	if not _within("invite:" + c.user_id, 1, INVITE_TRIES_PER_HOUR, 3_600_000):
		return _err("rate_limited")
	var r := invites.create(c.user_id, p)
	if r.has("error"):
		return _err(r.error)
	_notify(sync.take_touched(), null)
	# (Whether there is such an account is not for the inviter to know.)
	var known := db.user_by_email(r.invite.email)
	if not known.is_empty():
		for cid in _user_conns.get(str(known["id"]), {}):
			ws.send(_user_conns[str(known["id"])][cid], Protocol.encode(Protocol.evt(Protocol.EVT_INVITES, {})))
	var problem: String = await mailer.send_invite(r.invite, "invite/" + str(r.invite.token).sha256_text().left(32))
	if problem != "":
		db.unlog_email(r.log_id)
	_log("email invite by user %s: %s" % [_short(c.user_id), "sent" if problem == "" else problem])
	return {"member_id": r.member_id, "sent": problem == "", "problem": problem}


func _h_invite_info(_c: Conn, p: Dictionary) -> Dictionary:
	var r := invites.info(p.get("token"))
	return _err("invite_gone") if r.is_empty() else r


func _h_invite_accept(c: Conn, p: Dictionary) -> Dictionary:
	var r := invites.accept(c.user_id, p.get("member_id"), p.get("token"))
	if r.has("error"):
		return _err(r.error)
	_notify(sync.take_touched(), null)
	push.notify([r.invited_by], str(Merge.value(db.get_entity(Schema.scope_id(r.scope)), "name")), "%s joined" % _name_in(r.scope, c.user_id), r.scope)
	return {"scope": r.scope}


func _h_invite_decline(c: Conn, p: Dictionary) -> Dictionary:
	invites.decline(c.user_id, p.get("member_id"), p.get("token"))
	return {}


## "Don't email me again" (the link in every invite). Opening it only asks:
## mail scanners open links too. The button, or a mail app's own unsubscribe
## (RFC 8058), sends a POST, and that does it.
func _email_stop(method: String, query: Dictionary) -> Dictionary:
	var address := mailer.stop_token_address(query.get("t"))
	if address == "":
		return _page("That link doesn't work", "Please use the link from the email as it is.")
	if method == "POST":
		db.stop_email(address)
		return _page("Done", "Nobody can invite this address any more.")
	return _html("Don't email me again", """<h1>Don't email me again?</h1><p>After this, nobody can invite this address to a group any more. (You still get the codes you ask for yourself when you make an account or choose a new password.)</p>
<form action="%s?t=%s" method="post"><button>Don't email me again</button></form>""" % [Mailer.STOP_PATH, str(query.t).uri_encode()], "")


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


## GET /auth/push/pending: a device's service worker, woken by an (empty)
## push, fetches the messages waiting for it. The `auth` secret of its
## subscription proves it's that device. Both come in headers (X-Push-Endpoint,
## X-Push-Auth), as addresses end up in logs. (Service workers from before that
## still use ?endpoint=…&auth=… until they update.)
func _push_pending(query: Dictionary, headers: Dictionary) -> Dictionary:
	var sub := db.push_sub(str(headers.get("x-push-endpoint", query.get("endpoint", ""))))
	var given := str(headers.get("x-push-auth", query.get("auth", ""))).to_utf8_buffer()
	var items := []
	if not sub.is_empty() and not Tokens.constant_time_equal(given, str(sub["auth"]).to_utf8_buffer()):
		security.add(headers["x-visitor"], "someone else's notifications")
	elif not sub.is_empty():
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
		if n >= REPORT_LINES_PER_CONN or not _within("reports", 1, int(config.reports_per_10_min), 600_000):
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
	if not _within("search:" + c.user_id, 1, int(config.searches_per_minute), 60_000):
		return _err("rate_limited")
	return {"users": db.search_usernames(q, SEARCH_LIMIT, c.user_id)}


func _h_push(c: Conn, p: Dictionary) -> Dictionary:
	var ops: Variant = p.get("ops")
	if not (ops is Array) or ops.size() > Protocol.PUSH_BATCH:
		return _err("bad_request", "ops must be an array of at most %d" % Protocol.PUSH_BATCH)
	if not _within("ops:" + c.user_id, ops.size(), int(config.ops_per_hour), 3_600_000):
		return _err("rate_limited", "too many changes in an hour; they stay on your device and are sent later")
	var r := sync.push(c.user_id, ops)
	if r.has("error"):
		return _err(r.error)
	_notify(sync.take_touched(), c)
	var refused := {}
	for x in r.results:
		if x.status == Protocol.OP_REJECTED and not x.get("dup", false):
			refused[x.reason] = refused.get(x.reason, 0) + 1
	for why in refused:
		_log_security(c, "change refused", "%s, %d times" % [why, refused[why]])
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

func _on_http(method: String, path: String, query: Dictionary, headers: Dictionary) -> Dictionary:
	if path == "/healthz":
		return {"status": 200, "type": "text/plain", "body": "ok"}
	if path == "/auth/report":
		_page_report(query)
		return {"status": 200, "type": "text/plain", "body": ""}
	if path == "/auth/push/pending":
		return _push_pending(query, headers)
	if path == "/auth/google/confirm":
		return _google_confirm(query, headers)
	if path == Mailer.STOP_PATH:
		return _email_stop(method, query)
	if path != "/auth/google/callback":
		if path == SecurityLog.WEB_PATH:
			security.add_web(headers["x-visitor"], str(headers.get("x-asked", "?")), query.has("direct"))
		else:
			security.add_web(headers["x-visitor"], "%s %s" % [method, path], false)
		return {"status": 404, "type": "text/plain", "body": "not found"}
	var back := google.return_url_for(str(query.get("state", "")))
	var cb: Dictionary = await google.handle_callback(query)
	if not cb.ok:
		_log("google: callback %s failed: %s" % [_short(query.get("state", "")), cb.message])
		security.add(headers["x-visitor"], "Google sign-in refused", "nobody started it, or too long ago" if back == "" else "failed")
		return _page("Sign-in failed", cb.message, back)
	_log("google: callback %s ok, waiting for the browser to confirm" % _short(cb.state))
	return _confirm_page(cb.state, cb.page_token, cb.email, back)


## GET /auth/google/confirm: the result page proves it's in the browser of
## whoever started the sign-in (GoogleAuth.confirm): by itself with the poll
## token in the X-Login-Proof header, or with the code typed in its form. Only
## now is the account signed in, and can the app collect it.
func _google_confirm(query: Dictionary, headers: Dictionary) -> Dictionary:
	var state := str(query.get("state", ""))
	var back := google.return_url_for(state)
	var ok := google.confirm(state, query.get("page"), str(headers.get("x-login-proof", "")), str(query.get("code", "")))
	if not ok.ok:
		_log("google: confirm %s: %s" % [_short(state), ok.error])
		security.add(headers["x-visitor"], "Google sign-in refused", "wrong code typed" if ok.error == "wrong_code" else "not the browser it was started in, or too long ago")
		if ok.error == "wrong_code":
			return _confirm_page(state, str(query.get("page", "")), "", back, "That's not the code. Check it in Boogawise and try again.")
		return _page("Sign-in failed", "This sign-in link has expired. Go back to Boogawise and try again.", back)
	var r := auth.sign_in(ok.identity, ok.attempt.device_id)
	if not r.ok:
		google._fail(state, r.code)
		_log("google: confirm %s: account error %s" % [_short(state), r.code])
		if r.code == "use_password":
			return _page("Sign in with your password", "There's already a Boogawise account with a password for this address. Go back and sign in with your email and password.", back)
		return _page("Sign-in failed", "Your Google account could not be signed in (%s)." % r.code, back)
	google.complete(state, r)
	_log("google: confirm %s ok, user %s; app conn %d %s" % [_short(state), _short(r.user.id), int(ok.attempt.conn_id),
		"still open" if ws.get_conn(int(ok.attempt.conn_id)) != null else "gone"])
	_notify(sync.take_touched(), null)
	# Wake the app that started this sign-in, if its socket is still open.
	var conn: Variant = ws.get_conn(int(ok.attempt.conn_id))
	if conn != null:
		ws.send(conn, Protocol.encode(Protocol.evt(Protocol.EVT_AUTH_DONE, {"login_id": state})))
	var msg := "Signed in as %s. " % r.user.email
	msg += "Go back to Boogawise to continue." if back != "" else "You can close this tab and return to Boogawise."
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
	if not (u is String) or u.length() > 300:
		return ""
	# Scheme, name, port and a plain path. Nothing else: "http://localhost:x@evil.example"
	# starts like this machine but goes to evil.example.
	var m := RegEx.create_from_string("^(https?)://([a-z0-9.-]+)(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$").search(u)
	if m == null or m.get_end() != u.length():
		return ""
	if m.get_string(1) == "http":
		var local := not google.redirect_uri.begins_with("https://")  # (a public site never links to this machine)
		return u if local and m.get_string(2) in ["localhost", "127.0.0.1"] else ""
	var sites := Array(str(config.old_public_urls).split(",", false))
	sites.append(google.redirect_uri.get_slice("/auth/", 0))  # e.g. https://boogawise.example.com
	for site: String in sites:
		site = site.strip_edges().trim_suffix("/")
		if site.begins_with("https://") and site.length() > 8 and (u == site or u.begins_with(site + "/")):
			return u
	return ""


## `close_tab`: when the app opened this sign-in in a tab of its own, close it
## so the person lands back in the app (browsers ignore this otherwise, and
## the link stays for that case).
func _page(title: String, message: String, back_url: String = "", close_tab: bool = false) -> Dictionary:
	return _html(title, "<h1>%s</h1><p>%s</p>%s" % [title.xml_escape(), message.xml_escape(), _back_link(back_url)],
		"setTimeout(function () { window.close(); }, 800);" if close_tab else "")


## After Google: confirms by itself when this browser started the sign-in
## (the web app left its poll token in this site's storage), else asks for the
## code the app shows.
func _confirm_page(state: String, page_token: String, email: String, back_url: String, problem: String = "") -> Dictionary:
	var who := "<p>You picked <b>%s</b>.</p>" % email.xml_escape() if email != "" else ""
	var main := """<div id="ask"><h1>Enter the code from Boogawise</h1>%s<p class="bad">%s</p>
<p>The app you're signing in to shows a 4-digit code.</p>
<form action="/auth/google/confirm" method="get" autocomplete="off"><input type="hidden" name="state" value="%s"><input type="hidden" name="page" value="%s">
<input name="code" inputmode="numeric" pattern="[0-9 ]*" maxlength="6" required aria-label="Code"><button>Continue</button></form>
<p class="bad"><b>Didn't start this yourself?</b> Close this page. Never type in a code someone sent you: they would get into your account.</p></div>
<div id="done" hidden><h1>You're signed in</h1><p>Go back to Boogawise to continue.</p>%s</div>""" % [
		who, problem.xml_escape(), state.xml_escape(true), page_token.xml_escape(true), _back_link(back_url)]
	var script := """(function () {
	var state = %s, page = %s, proof = '';
	try {
		for (var i = 0; i < localStorage.length; i++) {
			var v = localStorage.getItem(localStorage.key(i));
			if (!v || v.indexOf(state) < 0) { continue; }
			var d = JSON.parse(v);
			if (d && d.login_id === state && typeof d.poll_token === 'string') { proof = d.poll_token; }
		}
	} catch (e) {}
	if (!proof) { return; }
	var ask = document.getElementById('ask');
	ask.hidden = true;
	fetch('/auth/google/confirm?state=' + encodeURIComponent(state) + '&page=' + encodeURIComponent(page), { headers: { 'X-Login-Proof': proof }, cache: 'no-store' })
		.then(function (r) { return r.text(); })
		.then(function (t) {
			if (t.indexOf('data-signed' + '-in') < 0) { ask.hidden = false; return; }
			document.getElementById('done').hidden = false;
			setTimeout(function () { window.close(); }, 800);
		}).catch(function () { ask.hidden = false; });
})();""" % [_js(state), _js(page_token)]
	return _html("Signing in", main, script)


## A string for use inside a <script>.
static func _js(s: String) -> String:
	return JSON.stringify(s).replace("<", "\\u003c")


static func _back_link(back_url: String) -> String:
	return "<p><a href=\"%s\">Back to Boogawise</a></p>" % back_url.xml_escape(true) if back_url != "" else ""


## A page of ours. Only its own script (by nonce) runs, and no other site can
## show it in a frame.
func _html(title: String, main: String, script: String) -> Dictionary:
	var nonce := Tokens.random_token(16)
	var body := """<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>%s</title><style nonce="%s">body{font-family:system-ui,sans-serif;display:flex;min-height:100vh;align-items:center;justify-content:center;margin:0;background:#fff8f8;color:#2a2433}
main{max-width:28rem;padding:2rem;text-align:center}h1{font-size:1.4rem}.bad{color:#b83a2e}
a,button{display:inline-block;margin-top:1rem;padding:.8rem 1.6rem;background:#c4456a;color:#fff;border:0;border-radius:12px;text-decoration:none;font-size:1rem}
input{font-size:1.6rem;width:8rem;text-align:center;padding:.5rem;margin-right:.5rem;border:1px solid #c4456a;border-radius:12px}</style></head>
<body><main%s>%s</main>%s</body></html>""" % [title.xml_escape(), nonce, " data-signed-in" if title == "You're signed in" else "", main,
		"<script nonce=\"%s\">%s</script>" % [nonce, script] if script != "" else ""]
	return {"status": 200, "type": "text/html", "body": body,
		"csp": "default-src 'none'; script-src 'nonce-%s'; style-src 'nonce-%s'; connect-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'" % [nonce, nonce]}

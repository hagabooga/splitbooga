extends IntegrationCase
## Attacks on a running server: other people's data and accounts, injected
## input, and using it up. Each one is something a stranger (or a member of a
## group) could try with their own copy of the app.


func _call(app: ClientApp, method: String, p: Dictionary) -> Dictionary:
	return await app.sync.rpc.request(method, p)


func _code(r: Dictionary) -> String:
	return "" if r.ok else str(r.e.get("code"))


## Sends one change as `app`; returns "" when accepted, else the reason.
func _push(app: ClientApp, scope: String, type: String, id: String, set: Dictionary) -> String:
	var r := await _call(app, Protocol.SYNC_PUSH, {"ops": [Schema.make_op(scope, type, id, set, app.sync.hlc.tick())]})
	if not r.ok:
		return _code(r)
	var res: Dictionary = r.r.results[0]
	return "" if res.status == Protocol.OP_OK else str(res.get("reason", res.status))


func _google_server(extra: Dictionary = {}) -> void:
	var cfg := {"google_client_id": "test-client.apps.googleusercontent.com"}
	cfg.merge(extra)
	start_server(cfg)
	server.google.exchange = func(code: String, _v: String, _n: String, _r: String) -> Dictionary:
		return {"sub": "google:sub-" + code, "email": code + "@example.com", "name": code}


## Someone starts a sign-in and sends the Google link to another person, who
## picks their own account: that must not sign the sender in as them.
func test_sign_in_link_sent_to_someone_else() -> void:
	_google_server()
	var mallory := make_client("mallory")
	await frames(2)
	check(await wait_until(func(): return mallory.sync.state == SyncEngine.State.ANON), "connected")
	var start := await _call(mallory, Protocol.AUTH_GOOGLE_START, {"device_id": "m"})
	var login: String = start.r.login_id
	var poll := {"login_id": login, "poll_token": start.r.poll_token}
	# The victim's browser comes back from Google.
	var page := await http_get("/auth/google/callback?state=%s&code=victim" % login.uri_encode())
	check(page.body.contains("Enter the code"), "it asks for the code the app shows")
	check(page.body.contains("Didn't start this yourself?"), "and warns")
	eq((await _call(mallory, Protocol.AUTH_GOOGLE_POLL, poll)).r.status, "pending", "nobody is signed in by that")
	check(server.db.user_by_sub("google:sub-victim").is_empty(), "no account touched yet")
	# The sender knows the code and the poll token, but not the page's token.
	var base := "/auth/google/confirm?state=" + login.uri_encode()
	for page_token in ["", "guess", start.r.poll_token]:
		await http_get("%s&page=%s&code=%s" % [base, page_token.uri_encode(), start.r.code], ["X-Login-Proof: " + str(start.r.poll_token)])
	eq((await _call(mallory, Protocol.AUTH_GOOGLE_POLL, poll)).r.status, "pending", "the sender can't confirm it themselves")
	# Guessing the code from the page ends after a few tries.
	var token := page_token_in(page.body)
	var wrong := "0000" if start.r.code != "0000" else "1111"
	for i in GoogleAuth.MAX_CODE_TRIES:
		var again := await http_get("%s&page=%s&code=%s" % [base, token.uri_encode(), wrong])
		check(not again.body.contains("data-signed-in"), "a wrong code never looks like success to the page's script")
	await http_get("%s&page=%s&code=%s" % [base, token.uri_encode(), start.r.code])
	eq((await _call(mallory, Protocol.AUTH_GOOGLE_POLL, poll)).r.status, "failed", "too many wrong codes: over")
	check(server.db.user_by_sub("google:sub-victim").is_empty(), "still no account touched")

	# Typing the right code works (an installed app whose sign-in opens elsewhere).
	start = await _call(mallory, Protocol.AUTH_GOOGLE_START, {"device_id": "m"})
	page = await http_get("/auth/google/callback?state=%s&code=own" % str(start.r.login_id).uri_encode())
	var done := await http_get("/auth/google/confirm?state=%s&page=%s&code=%s" % [str(start.r.login_id).uri_encode(), page_token_in(page.body).uri_encode(), start.r.code])
	check(done.body.contains("<main data-signed-in>"), "the code signs you in")
	eq((await _call(mallory, Protocol.AUTH_GOOGLE_POLL, {"login_id": start.r.login_id, "poll_token": start.r.poll_token})).r.status, "done")


## Each address of the site uses its own callback; nothing else is linked back to.
func test_sign_in_addresses() -> void:
	_google_server({"public_url": "https://new.example", "old_public_urls": "https://old.example", "dev_auth": false})
	eq(server._safe_return_url("https://old.example/index.html"), "https://old.example/index.html")
	for bad in ["http://localhost:x@evil.example/", "http://localhost:80@evil.example", "http://localhost:8060/", "https://new.example@evil.example/",
			"https://new.example.evil.example/", "https://new.example\\@evil.example", "javascript:alert(1)", "//evil.example", "https://new.example/\"onclick=",
			"https://new.example/\n", 5, null]:
		eq(server._safe_return_url(bad), "", "refused: " + str(bad).c_escape())
	var app := make_client("app")
	await frames(2)
	check(await wait_until(func(): return app.sync.state == SyncEngine.State.ANON), "connected")
	for site in ["https://old.example", "https://new.example"]:
		var r := await _call(app, Protocol.AUTH_GOOGLE_START, {"device_id": "d", "return_url": site + "/"})
		eq(HttpServer.parse_query(str(r.r.url).get_slice("?", 1)).redirect_uri, site + "/auth/google/callback")
	var evil := await _call(app, Protocol.AUTH_GOOGLE_START, {"device_id": "d", "return_url": "https://evil.example/"})
	eq(HttpServer.parse_query(str(evil.r.url).get_slice("?", 1)).redirect_uri, "https://new.example/auth/google/callback", "the usual one")


## What our own pages answer: nothing from outside runs in them or frames them.
func test_http_pages() -> void:
	_google_server()
	var evil := "<script>alert(1)</script>"
	for path in ["/auth/google/callback?state=%s&error=%s", "/auth/google/confirm?state=%s&page=%s&code=1", "/nothing/%s?%s"]:
		var r := await http_get(path % [evil.uri_encode(), evil.uri_encode()])
		check(not r.body.contains(evil), "not echoed: " + path)
		for h in ["content-security-policy: default-src 'none'", "frame-ancestors 'none'", "x-frame-options: deny", "x-content-type-options: nosniff",
				"cache-control: no-store", "referrer-policy: no-referrer"]:
			check(r.headers.contains(h), "%s has %s" % [path, h])
	eq((await http_get("/healthz", [], HTTPClient.METHOD_POST)).code, 405, "GET only")
	# An email address can't bring markup into the page either.
	server.google.exchange = func(_c: String, _v: String, _n: String, _r: String) -> Dictionary:
		return {"sub": "google:x", "email": evil + "@example.com", "name": evil}
	var s: Dictionary = server.google.start("d", 1)
	var page := await http_get("/auth/google/callback?state=%s&code=x" % str(s.login_id).uri_encode())
	check(page.body.contains("Enter the code") and not page.body.contains(evil), "email escaped")


## A stranger, and a member who was removed, get nothing of a group.
func test_other_peoples_groups() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	await sign_in(eve, "eve@example.com", "Eve")
	var g := alice.ledger.create_group("Secret trip", "EUR", [person(bob)])
	check(alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 9000}).ok, "expense")
	check(await settle(), "synced")
	var group_id := Schema.scope_id(g.scope)
	var expense: String = alice.ledger.expenses(g.scope)[0].id

	# Reading: asking for the scope by name gives nothing but "not yours".
	var pull := await _call(eve, Protocol.SYNC_PULL, {"cursors": {g.scope: 0, "u:" + alice.session.user_id(): 0}})
	check(not JSON.stringify(pull).contains("Secret trip") and not JSON.stringify(pull).contains("Hotel"), "eve sees nothing")
	eq(pull.r.removed.size(), 2, "both named as not hers")
	# Writing: the group, its people, its money, her own way in.
	eq(await _push(eve, g.scope, "group", group_id, {"name": "Mine"}), "forbidden")
	eq(await _push(eve, g.scope, "expense", expense, {"description": "x"}), "forbidden")
	eq(await _push(eve, g.scope, "member", Uuid7.generate(), {"display_name": "eve", "user_id": eve.session.user_id()}), "forbidden", "can't add herself")
	eq(await _push(eve, "u:" + alice.session.user_id(), "profile", alice.session.user_id(), {"display_name": "x"}), "forbidden", "alice's profile")
	eq(_code(await _call(eve, Protocol.REMIND, {"scope": g.scope, "member_id": alice.ledger.my_member_id(g.scope)})), "forbidden", "reminders")
	# Moving someone's expense into a group of her own.
	var own := eve.ledger.create_group("Eve's", "EUR")
	check(await settle(), "synced")
	eq(await _push(eve, own.scope, "expense", expense, {"description": "x"}), "entity_mismatch", "ids belong to their group")

	# Bob is in it, but can't act as alice or change what's hers.
	var hers := alice.ledger.my_member_id(g.scope)
	eq(await _push(bob, g.scope, "expense", expense, {"description": "Changed"}), "not_author")
	eq(await _push(bob, g.scope, "comment", Uuid7.generate(), {"parent_id": expense, "author": hers, "text": "I'm alice"}), "author_must_be_self")
	eq(await _push(bob, g.scope, "group", group_id, {"deleted": true}), "owner_only")
	eq(await _push(bob, g.scope, "member", hers, {"user_id": bob.session.user_id()}), "user_id_immutable")
	eq(await _push(bob, g.scope, "member", hers, {"email": "bob@example.com"}), "email_not_supported")
	eq(await _push(bob, g.scope, "member", bob.ledger.my_member_id(g.scope), {"role": "owner"}), "owner_is_creator")

	# Once removed, bob gets nothing new.
	eq(await _push(alice, g.scope, "member", bob.ledger.my_member_id(g.scope), {"removed": true}), "")
	eq(await _push(alice, g.scope, "expense", expense, {"description": "After bob"}), "")
	var later := await _call(bob, Protocol.SYNC_PULL, {"cursors": {g.scope: 0}})
	check(not JSON.stringify(later).contains("After bob"), "removed: nothing any more")


## SQL, markup and odd values in every place text goes in.
func test_injected_text() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var sql := "'); DROP TABLE users; --"
	var g := alice.ledger.create_group(sql, "EUR")
	check(g.ok, "kept as plain text")
	check(alice.ledger.add_expense(g.scope, {"description": "<script>alert(1)</script>" + sql, "amount": 100, "notes": "\" OR 1=1"}).ok, "expense")
	check(await settle(), "synced")
	eq(Merge.value(server.db.get_entity(Schema.scope_id(g.scope)), "name"), sql, "stored as typed")
	check(not server.db.user_by_id(alice.session.user_id()).is_empty(), "the users table is still there")
	for q in ["' OR '1'='1", "%%", "__", "a' UNION SELECT email", ["a", "b"], {"a": 1}, null]:
		eq((await _call(alice, Protocol.USERS_SEARCH, {"q": q})).r.users, [], "search: " + str(q))
	eq(_code(await _call(alice, Protocol.PROFILE_SET_USERNAME, {"username": "x' OR 1=1"})), "bad_username")
	# Wrong kinds of values are refused, and the server stays up.
	for p in [{"ops": "x"}, {"ops": [null, 5, "x", [], {}]}, {"ops": [{"op_id": {}, "set": []}]}]:
		await _call(alice, Protocol.SYNC_PUSH, p)
	eq(_code(await _call(alice, Protocol.SYNC_PULL, {"cursors": {"x": "y"}})), "bad_request")
	eq(_code(await _call(alice, Protocol.BLOB_GET, {"sha256": "../../boogawise.db"})), "bad_request", "no paths as photo ids")
	eq(_code(await _call(alice, "constructor", {})), "unknown_method")
	eq((await http_get("/healthz")).body, "ok", "still running")


## Nobody but you gets your email address, and a deleted account leaves no name.
func test_personal_data() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice.private@example.com", "Alice Realname", "ally")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := bob.ledger.create_group("Trip", "EUR", [person(alice)])
	check(await settle(), "synced")
	# A member from the days of email invites, address in the record.
	var old_id := Uuid7.generate()
	server.sync.server_write(g.scope, "member", old_id, {"display_name": "carol", "email": "carol.private@example.com", "role": "member", "removed": false}, "server")
	server.db.set_meta_value("member_emails_hidden", "")
	eq(server.sync.hide_member_emails(), 1, "taken out")
	var all := JSON.stringify([await _call(bob, Protocol.SYNC_PULL, {"cursors": {}}), await _call(bob, Protocol.USERS_SEARCH, {"q": "al"})])
	check(all.contains("ally"), "bob sees the username")
	for secret in ["alice.private", "Alice Realname", "carol.private", "google_sub", "refresh_hash"]:
		check(not all.contains(secret), "and never " + secret)
	eq(server.db.members_with_email("carol.private@example.com").size(), 1, "carol is still linked when she signs in")

	var alice_member := alice.ledger.my_member_id(g.scope)
	check((await _call(alice, Protocol.ACCOUNT_DELETE, {})).ok, "alice deletes her account")
	var left := JSON.stringify([server.db.rows("SELECT * FROM users"), server.db.rows("SELECT * FROM sessions WHERE user_id = ?", [alice.session.user_id()]),
		server.db.rows("SELECT * FROM entities"), server.db.rows("SELECT * FROM activity"), server.db.rows("SELECT * FROM member_emails")])
	for secret in ["ally", "alice.private", "Alice Realname"]:
		check(not left.contains(secret), "gone from the database: " + secret)
	eq(Merge.value(server.db.get_entity(alice_member), "display_name"), SyncService.DELETED_NAME)


## Sessions: signing out ends it everywhere it's open, tokens aren't stored readable.
func test_sessions() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var stored := JSON.stringify(server.db.rows("SELECT * FROM sessions"))
	check(not stored.contains(alice.session.refresh) and not stored.contains(alice.session.access), "only hashes in the database")
	var access: String = alice.session.access
	var twin := RpcClient.new()
	tree.root.add_child(twin)
	twin.open(url())
	check(await wait_until(func(): return twin.is_open()), "a second connection")
	eq((await twin.request(Protocol.HELLO, {"proto": Protocol.VERSION, "device_id": "t", "access": access})).r.authed, true, "with the same session")
	await _call(alice, Protocol.AUTH_LOGOUT, {})
	check(await wait_until(func(): return not twin.is_open(), 5.0), "signing out closes it too")
	twin.open(url())
	check(await wait_until(func(): return twin.is_open()), "again")
	eq((await twin.request(Protocol.HELLO, {"proto": Protocol.VERSION, "device_id": "t", "access": access})).r.authed, false, "the token is worthless now")
	for m in [Protocol.SYNC_PULL, Protocol.SYNC_PUSH, Protocol.USERS_SEARCH, Protocol.BLOB_GET, Protocol.ACCOUNT_DELETE, Protocol.PUSH_SUBSCRIBE, Protocol.REMIND]:
		eq(_code(await twin.request(m, {})), "unauthorized", m + " needs a sign-in")
	eq(_code(await twin.request(Protocol.AUTH_DEV + "x", {})), "unknown_method")
	twin.queue_free()


## One account (or a stranger) can't use the server up.
func test_limits_per_account() -> void:
	start_server({"ops_per_hour": 5, "searches_per_minute": 3, "max_conns_per_user": 2, "reports_per_10_min": 4, "log": true})
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var codes := []
	for i in 5:
		codes.append(_code(await _call(alice, Protocol.USERS_SEARCH, {"q": "bo"})))
	eq(codes, ["", "", "", "rate_limited", "rate_limited"], "people searches")
	var ops := []
	for i in 6:
		ops.append({})
	eq(_code(await _call(alice, Protocol.SYNC_PUSH, {"ops": ops})), "rate_limited", "changes per hour")
	# Log lines: capped for everyone together, and one line each.
	await _call(alice, Protocol.CLIENT_REPORT, {"lines": ["a\r\n[2026] forged\u001b[2J", "b", "c", "d", "over the cap", "and more"]})
	var log_text := FileAccess.get_file_as_string(run_dir.path_join("server/server.log"))
	check(log_text.contains("a  | [2026] forged [2J") and not log_text.contains("\u001b"), "control characters gone")
	check(not log_text.contains("over the cap"), "capped")
	# Connections: the oldest goes when there are too many.
	var extra := []
	for i in 2:
		var c := RpcClient.new()
		tree.root.add_child(c)
		c.open(url())
		check(await wait_until(func(): return c.is_open()), "open")
		await c.request(Protocol.HELLO, {"proto": Protocol.VERSION, "device_id": "t", "access": alice.session.access})
		extra.append(c)
	check(await wait_until(func(): return server._user_conns.get(alice.session.user_id(), {}).size() <= 2, 5.0), "at most 2 connections")
	for c in extra:
		c.queue_free()


## Old log lines go, as the privacy policy says.
func test_logs_are_not_kept_forever() -> void:
	start_server({"log": true})
	server.security.add("203.0.113.7", "something")
	for log: LogFile in [server._log_file, server.security.file]:
		var path := log.path
		server._age_logs()
		check(FileAccess.file_exists(path) and not FileAccess.file_exists(path + ".1"), "a new log stays")
		log.close()
		var f := FileAccess.open(path, FileAccess.WRITE)
		f.store_line("[%s] old" % Time.get_datetime_string_from_unix_time(int(Time.get_unix_time_from_system()) - LogFile.KEEP_S - 60))
		f = null
		server._age_logs()
		check(FileAccess.file_exists(path + ".1") and not FileAccess.file_exists(path), "an old one is set aside")
		log.add("next")
		check(FileAccess.get_file_as_string(path).contains("next"), "and a new one started")
		server._age_logs()
		check(FileAccess.file_exists(path + ".1"), "until its last line is old")


## What attempts to get in leave in security.log, and what they don't.
func test_attempts_are_logged() -> void:
	start_server({"log": true, "searches_per_minute": 1, "push_key": preload("res://tests/unit/test_google.gd").TEST_PUSH_KEY})
	var alice := make_client("alice")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(eve, "eve@example.com", "Eve")
	var g := alice.ledger.create_group("Trip", "EUR")
	check(await settle(), "synced")
	var read := func() -> String: return FileAccess.get_file_as_string(server.security.file.path)
	eq(read.call(), "", "ordinary use leaves nothing")
	var thief := RpcClient.new()
	tree.root.add_child(thief)
	thief.open(url())
	check(await wait_until(func(): return thief.is_open()), "open")
	await thief.request(Protocol.SYNC_PULL, {})
	await thief.request("admin.dump", {})
	await thief.request(Protocol.AUTH_REFRESH, {"refresh": "made-up-token"})
	var access: String = alice.session.access
	await thief.request(Protocol.HELLO, {"proto": Protocol.VERSION, "device_id": "t", "access": access.get_slice(".", 0) + ".AAAA"})
	await _call(eve, Protocol.REMIND, {"scope": g.scope, "member_id": "x"})
	for i in 2:
		await _call(eve, Protocol.USERS_SEARCH, {"q": "al"})
	var via := ["X-Visitor: 203.0.113.7", "X-Asked: GET /.env?a=b"]
	eq((await http_get("/blocked", via)).code, 404)
	eq((await http_get("/blocked?direct", ["X-Visitor: 203.0.113.9", "X-Asked: GET /"])).code, 404)
	eq((await http_get("/auth/admin", ["X-Visitor: 203.0.113.7"])).code, 404)
	eq((await http_get("/auth/google/callback", ["X-Visitor: 203.0.113.7", "X-Login-Proof: nope"])).code, 200)
	eq((await http_get("/healthz", ["X-Visitor: 203.0.113.7"], HTTPClient.METHOD_DELETE)).code, 405)
	var t: String = read.call()
	for line in ["127.0.0.1 | not signed in: sync.pull (conn ", "127.0.0.1 | asked for something that doesn't exist: admin.dump", "127.0.0.1 | old or unknown sign-in: ",
			"127.0.0.1 | forged sign-in", "127.0.0.1 | asked for something that isn't theirs: ", "127.0.0.1 | over a limit: ",
			"203.0.113.7 | no such page: GET /.env\n", "203.0.113.9 | not through Cloudflare: GET /\n", "203.0.113.7 | no such page: GET /auth/admin\n",
			"203.0.113.7 | Google sign-in refused: ", "203.0.113.7 | bad web request: DELETE /healthz\n"]:
		check(t.contains("] " + line), "logged: " + line.strip_edges())
	check(t.contains(", user %s)" % eve.session.user_id().left(8)), "whose account it was")
	check(not t.contains("made-up-token") and not t.contains("AAAA") and not t.contains("@example.com"), "no tokens or email addresses")
	check(not FileAccess.get_file_as_string(run_dir.path_join("server/server.log")).contains("127.0.0.1"), "addresses are in this log only")
	thief.queue_free()


## Uploads that aren't photos are thrown away; a device can't be taken over.
func test_uploads_and_devices() -> void:
	start_server({"push_key": preload("res://tests/unit/test_google.gd").TEST_PUSH_KEY})
	var alice := make_client("alice")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(eve, "eve@example.com", "Eve")
	var html := "<html><script>alert(1)</script></html>".to_utf8_buffer()
	var sha := Tokens.sha256(html).hex_encode()
	check((await _call(alice, Protocol.BLOB_BEGIN, {"sha256": sha, "size": html.size(), "mime": "image/jpeg"})).ok, "begin")
	check((await _call(alice, Protocol.BLOB_CHUNK, {"sha256": sha, "offset": 0, "data": Marshalls.raw_to_base64(html)})).ok, "chunk")
	eq(_code(await _call(alice, Protocol.BLOB_END, {"sha256": sha})), "not_a_photo")
	check(server.db.get_blob(sha).is_empty(), "nothing kept")
	eq(_code(await _call(alice, Protocol.BLOB_BEGIN, {"sha256": sha, "size": 10, "mime": "text/html"})), "bad_mime")

	var sub := {"endpoint": "https://fcm.googleapis.com/fcm/send/alice", "p256dh": "BPk" + "x".repeat(80), "auth": "alice-secret-auth-key"}
	check((await _call(alice, Protocol.PUSH_SUBSCRIBE, sub)).ok, "alice's phone")
	eq(_code(await _call(eve, Protocol.PUSH_SUBSCRIBE, sub.merged({"auth": "eves-own-guessed-key"}, true))), "forbidden", "not eve's")
	eq(_code(await _call(eve, Protocol.PUSH_SUBSCRIBE, sub.merged({"endpoint": "https://192.168.0.1/admin"}, true))), "bad_request", "not our own network")
	await _call(eve, Protocol.PUSH_UNSUBSCRIBE, {"endpoint": sub.endpoint})
	eq(str(server.db.push_sub(sub.endpoint).get("user_id")), alice.session.user_id(), "still alice's")
	# Waiting messages, with the secret in a header (addresses end up in logs).
	server.db.queue_push(alice.session.user_id(), "Trip", "hello", "t")
	eq((await http_get("/auth/push/pending", ["X-Push-Endpoint: " + sub.endpoint, "X-Push-Auth: wrong"])).body, "[]", "not without it")
	check((await http_get("/auth/push/pending", ["X-Push-Endpoint: " + sub.endpoint, "X-Push-Auth: " + sub.auth])).body.contains("hello"), "with it")


## The developer sign-in (anyone as anyone) can't run on a public address.
func test_dev_sign_in_never_public() -> void:
	run_dir = "user://test_runs/dev_%d" % (randi() % 1000000)
	var s := ServerRoot.new({"port": 0, "http_port": 0, "bind": "127.0.0.1", "data_dir": run_dir.path_join("server"), "dev_auth": true,
		"public_url": "https://boogawise.example", "log": false, "fx_rates": false})
	tree.root.add_child(s)
	eq(s.start(), ERR_UNAUTHORIZED, "refuses to start")
	s.queue_free()
	start_server({"dev_auth": false})
	var app := make_client("app")
	await frames(2)
	check(await wait_until(func(): return app.sync.state == SyncEngine.State.ANON), "connected")
	eq(_code(await _call(app, Protocol.AUTH_DEV, {"email": "alice@example.com", "device_id": "x"})), "unknown_method", "not there without the flag")

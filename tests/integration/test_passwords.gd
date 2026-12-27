extends IntegrationCase
## Signing in with an email address and a password: that it works, that the
## password never leaves the device, and that it can't be guessed or replayed.

const PASSWORD := "plum-Tractor violin 88"
var wire: Array = []   # every message the server got, as text


func _start(extra: Dictionary = {}) -> void:
	start_mail_server(extra)
	var real := server.ws.on_message
	server.ws.on_message = func(c, text: String):
		wire.append(text)
		real.call(c, text)


func _code(i: int = -1) -> String:
	var m := RegEx.create_from_string("\\b(\\d{4}) (\\d{4})\\b").search(str(mails[i].text))
	return m.get_string(1) + m.get_string(2) if m else ""


## What an app sends as proof, for a key we pick (skips the slow part).
func _proof(app: ClientApp, email: String, key: String) -> Dictionary:
	var b: Dictionary = await app.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": email})
	check(b.ok, "begin %s" % str(b))
	var lock := CryptoKey.new()
	lock.load_from_string(b.r.public_key, true)
	var sealed := Crypto.new().encrypt(lock, key.sha256_buffer() + Marshalls.base64_to_raw(b.r.challenge))
	return {"email": email, "device_id": app.session.device_id, "key_id": b.r.key_id, "sealed": Marshalls.raw_to_base64(sealed)}


func _try(app: ClientApp, email: String, key: String, method := Protocol.PASSWORD_SIGN_IN, extra := {}) -> String:
	var p: Dictionary = await _proof(app, email, key)
	p.merge(extra, true)
	var r: Dictionary = await app.sync.rpc.request(method, p)
	return "" if r.ok else str(r.e.code)


## Makes an account with a made-up key: quick, for the tests about limits.
func _account(app: ClientApp, email: String, key: String) -> String:
	var r: Dictionary = await app.email_code(email)
	check(r.ok, "code %s" % str(r))
	return await _try(app, email, key, Protocol.PASSWORD_SET, {"request_id": r.request_id, "code": _code()})


func _connected(app: ClientApp) -> void:
	check(await wait_until(func(): return app.sync.state == SyncEngine.State.ANON, 5.0), "connected")


## New account, sign out, sign in again; what went over the line and what's
## stored gives nothing away.
func test_password_account() -> void:
	_start()
	var ann := make_client("ann")
	await _connected(ann)
	check(ann.has_passwords(), "offered")
	eq((await ann.sign_in_with_password("ann@example.com", PASSWORD)).error, "wrong_login", "no account yet")
	var r: Dictionary = await ann.email_code("Ann@Example.com ")
	check(r.ok, "code sent %s" % str(r))
	eq([mails[-1].to, mails[-1].subject], [["ann@example.com"], "Your Boogawise code"])
	check(not mails[-1].has("headers"), "no unsubscribe on something they asked for")
	var made: Dictionary = await ann.set_password("ann@example.com", r.request_id, _code(), PASSWORD)
	check(made.ok and not made.existed, "account made %s" % str(made))
	check(ann.needs_username(), "picks a username like everyone")
	eq([ann.session.user.google, ann.session.user.password], [false, true])
	check((await ann.set_username("ann")).ok, "username")
	check(ann.ledger.create_group("Flat", "EUR").ok, "and is in")
	check(await settle(), "synced")
	eq(mails.size(), 1, "no notice about an account that's new")

	await ann.sign_out()
	await _connected(ann)
	eq((await ann.sign_in_with_password("ann@example.com", PASSWORD + "9")).error, "wrong_login")
	check((await ann.sign_in_with_password(" ANN@example.com", PASSWORD)).ok, "signed in again")
	check(await settle(), "synced")
	eq(ann.ledger.groups().size(), 1, "with the group")

	# Nothing that was sent or stored has the password or its key in it.
	var salt := server.passwords._salt_for("ann@example.com")
	var key := PasswordKey.pbkdf2(PASSWORD.to_utf8_buffer(), salt, PasswordKey.ITERATIONS)
	var secrets := [PASSWORD, PASSWORD.to_utf8_buffer().hex_encode(), Marshalls.utf8_to_base64(PASSWORD), key.hex_encode(), Marshalls.raw_to_base64(key), PASSWORD.sha256_text()]
	var row: Dictionary = server.db.rows("SELECT * FROM passwords")[0]
	eq(row.hash, PasswordAuth._hash(row.salt, key), "only a salted hash of the key is kept")
	for s in secrets:
		check(not "\n".join(wire).contains(s), "never sent")
		check(not JSON.stringify(row).contains(s), "never stored")
	check(wire.size() > 10 and "\n".join(wire).contains("sealed"), "(we did look at the messages)")


## Recorded messages are worthless: they work once, on their own connection.
func test_password_messages_cannot_be_replayed() -> void:
	_start()
	var ann := make_client("ann")
	var eve := make_client("eve")
	await _connected(ann)
	await _connected(eve)
	eq(await _account(ann, "ann@example.com", "k"), "")
	var p: Dictionary = await _proof(ann, "ann@example.com", "k")
	eq((await eve.sync.rpc.request(Protocol.PASSWORD_SIGN_IN, p)).e.code, "try_again", "on another connection")
	await eve.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": "ann@example.com"})
	eq((await eve.sync.rpc.request(Protocol.PASSWORD_SIGN_IN, p)).e.code, "try_again", "even after asking for a challenge")
	check((await ann.sync.rpc.request(Protocol.PASSWORD_SIGN_IN, p)).ok, "right one, first time")
	eq((await ann.sync.rpc.request(Protocol.PASSWORD_SIGN_IN, p)).e.code, "try_again", "not twice")
	for bad in [null, 5, "", "x".repeat(344), "A".repeat(342) + "= ", {}]:
		var q := p.duplicate()
		q.sealed = bad
		await ann.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": "ann@example.com"})
		eq((await ann.sync.rpc.request(Protocol.PASSWORD_SIGN_IN, q)).e.code, "try_again", "junk: " + str(bad).left(20))
	# The key that opens them only exists in memory, and is replaced daily.
	var first: String = server.passwords._keys[0].id
	check(not JSON.stringify(server.db.rows("SELECT * FROM meta")).contains("BEGIN"), "not in the database")
	server.passwords._keys[0].made_ms -= PasswordAuth.KEY_LIFE_MS + 1
	eq(await _try(ann, "ann@example.com", "k"), "", "goes on")
	check(server.passwords._keys[0].id != first and server.passwords._keys.size() == 2, "with a new key")
	# A server (or someone posing as it) can't talk the app into a weak key.
	eq((await PasswordKey.derive(PASSWORD, "0123456789abcdef".to_utf8_buffer(), 1000, ann)).size(), 0, "too few rounds")


## Guessing: stopped per account and per place, without locking the owner out,
## and without telling anyone which addresses have an account.
func test_password_guessing() -> void:
	_start()
	var ann := make_client("ann")
	var eve := make_client("eve")
	await _connected(ann)
	await _connected(eve)
	eq(await _account(ann, "ann@example.com", "right"), "")
	var known: Dictionary = (await eve.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": "ann@example.com"})).r
	var unknown: Dictionary = (await eve.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": "nobody@example.com"})).r
	eq([known.keys(), known.iterations, known.salt.length()], [unknown.keys(), unknown.iterations, unknown.salt.length()], "looks the same")
	eq((await eve.sync.rpc.request(Protocol.PASSWORD_BEGIN, {"email": "nobody@example.com"})).r.salt, unknown.salt, "and stays the same")
	check(known.salt != unknown.salt, "a salt per address")
	server.security.file = LogFile.new(run_dir.path_join("security.log"))
	for who in ["ann@example.com", "nobody@example.com"]:
		for i in PasswordAuth.TRIES_PER_ACCOUNT:
			eq(await _try(eve, who, "guess%d" % i), "wrong_login")
		eq(await _try(eve, who, "right"), "too_many_tries", "enough, right or not: " + who)
	eq(await _try(ann, "ann@example.com", "right"), "", "the owner's own device still gets in")
	var log := FileAccess.get_file_as_string(server.security.file.path)
	check(log.contains("127.0.0.1 | wrong password: account %s (conn " % str(server.db.user_by_email("ann@example.com").id).left(8)), "guessing is logged, with the account")
	check(log.contains("127.0.0.1 | too many wrong passwords: ") and log.contains("127.0.0.1 | signed in: with a password (conn "), "and what came of it")
	check(not log.contains("@") and not log.contains("guess"), "not the address or what was tried")
	# From one place, whatever the address.
	for i in PasswordAuth.TRIES_PER_PLACE - 2 * PasswordAuth.TRIES_PER_ACCOUNT:
		eq(await _try(eve, "a%d@example.com" % i, "guess"), "wrong_login")
	eq(await _try(eve, "fresh@example.com", "guess"), "too_many_tries", "place")
	# Asking for a code and choosing a new password clears the way.
	server.passwords._wrong.erase("place:127.0.0.1")
	eq(await _try(eve, "ann@example.com", "right"), "too_many_tries")
	eq(await _account(ann, "ann@example.com", "newer"), "")
	eq(await _try(eve, "ann@example.com", "right"), "wrong_login", "the old one is out, the wait is over")


func test_password_codes() -> void:
	_start()
	var ann := make_client("ann")
	var eve := make_client("eve")
	await _connected(ann)
	await _connected(eve)
	eq((await ann.email_code("not an address")).error, "bad_email")
	var r: Dictionary = await ann.email_code("ann@example.com")
	var code := _code()
	eq(code.length(), PasswordKey.CODE_DIGITS)
	var other := "00000000" if code != "00000000" else "11111111"
	var with := func(app: ClientApp, email: String, id: String, c: Variant) -> String:
		return await _try(app, email, "k", Protocol.PASSWORD_SET, {"request_id": id, "code": c})
	eq(await with.call(eve, "ann@example.com", "guess", code), "code_expired", "only for who asked")
	eq(await with.call(eve, "eve@example.com", r.request_id, code), "code_expired", "only for that address")
	for i in PasswordAuth.CODE_TRIES:
		eq(await with.call(ann, "ann@example.com", r.request_id, other), "wrong_code" if i < PasswordAuth.CODE_TRIES - 1 else "code_expired", "try %d" % i)
	eq(await with.call(ann, "ann@example.com", r.request_id, code), "code_expired", "too many tries: the right one is dead too")
	r = await ann.email_code("ann@example.com")
	server.passwords._codes[r.request_id].made_ms -= PasswordAuth.CODE_TTL_MS + 1
	eq(await with.call(ann, "ann@example.com", r.request_id, _code()), "code_expired", "ran out")
	r = await ann.email_code("ann@example.com")
	eq(await with.call(ann, "ann@example.com", r.request_id, _code()), "")
	eq(await with.call(ann, "ann@example.com", r.request_id, _code()), "code_expired", "once")
	check(not JSON.stringify(server.db.rows("SELECT * FROM email_log")).contains("ann"), "the log has no address")

	# Nobody's mailbox gets flooded, and the day's emails aren't used up from one place.
	for i in 2:
		check((await eve.email_code("ann@example.com")).ok, "fourth, fifth")
	eq((await eve.email_code("a.nn+x@example.com")).ok, true, "(another mailbox)")
	eq((await eve.email_code("ann+x@example.com")).error, "too_many_codes", "per mailbox")
	for i in PasswordAuth.CODES_PER_PLACE_PER_HOUR - 6:
		check((await eve.email_code("e%d@example.com" % i)).ok, "other addresses")
	eq((await eve.email_code("last@example.com")).error, "too_many_codes", "per place")
	server.passwords._wrong.clear()
	server.passwords.emails_per_day = 1
	eq((await eve.email_code("last@example.com")).error, "invite_limit_all", "everyone together")
	server.passwords.emails_per_day = 90
	mail_answer = {"status": 422, "body": "{}"}
	eq((await eve.email_code("last@example.com")).error, "code_not_sent")


## Google and a password for the same person, in either order; a new password
## signs out every other device.
func test_password_and_google() -> void:
	_start()
	var phone := make_client("phone")
	var laptop := make_client("laptop")
	await _connected(laptop)
	await sign_in(phone, "ann@gmail.com", "Ann")
	var uid := phone.session.user_id()
	eq([phone.session.user.google, phone.session.user.password], [true, false])
	server.db.exec("INSERT INTO push_subs (endpoint, user_id, auth, p256dh, created_at) VALUES ('https://push.example/1', ?, '', '', 0)", [uid])
	eq(await _account(laptop, "ann@gmail.com", "k"), "", "adds a password")
	check(await wait_until(func(): return not phone.is_signed_in(), 5.0), "the phone is signed out")
	eq(server.db.rows("SELECT * FROM push_subs"), [], "and gets no more notifications")
	eq(server.db.rows("SELECT id FROM users").size(), 1, "the same account")
	eq(server.db.password_for("ann@gmail.com").user_id, uid)
	check(await wait_until(func(): return mails[-1].subject == "Your Boogawise account has a new password", 5.0), "and its owner is told")
	await _connected(phone)
	await sign_in(phone, "ann@gmail.com", "Ann")
	eq(phone.session.user_id(), uid, "Google still works")
	eq([phone.session.user.google, phone.session.user.password], [true, true])

	# Password first: Google joins it when Google hosts the mailbox, not otherwise.
	eq(await _account(laptop, "bob@gmail.com", "k"), "")
	var bob: String = server.db.password_for("bob@gmail.com").user_id
	eq(await _account(laptop, "bob@firm.example", "k"), "")
	var firm := server.auth.sign_in({"sub": "google:1", "email": "bob@firm.example", "name": "Bob", "sure": false}, "device123")
	eq(firm, {"ok": false, "code": "use_password"}, "an old Google account with somebody's address doesn't get in")
	var google := server.auth.sign_in({"sub": "google:2", "email": "bob@gmail.com", "name": "Bob", "sure": true}, "device123")
	eq([google.ok, google.user.id, google.user.google, google.user.password], [true, bob, true, true], "same person")
	var claims := {"iss": "https://accounts.google.com", "aud": "me", "exp": int(Time.get_unix_time_from_system()) + 60, "nonce": "n", "email_verified": true, "sub": "9"}
	for c in [["x@gmail.com", {}, true], ["x@firm.example", {}, false], ["x@firm.example", {"hd": "firm.example"}, true], ["x@gmail.com.evil.example", {}, false]]:
		var full := claims.merged({"email": c[0]}).merged(c[1])
		eq(GoogleAuth.identity_from_id_token("h." + Tokens.b64url(JSON.stringify(full).to_utf8_buffer()) + ".s", "me", "n").sure, c[2], str(c))

	# Deleting the account takes the password with it.
	check((await phone.delete_account()).ok, "deleted")
	eq(server.db.password_for("ann@gmail.com"), {})
	eq(server.db.rows("SELECT * FROM known_devices WHERE user_id = ?", [uid]), [])


func test_password_rules() -> void:
	for weak in ["", "short", "elevenchars", "password1234!", "123456789012", "aaaaaaaaaaaaaaaa", "qwertyuiop123", "Boogawise2026", "ann.smith@example.com", "ann.smith12345", "abababababababab"]:
		check(PasswordKey.problem(weak, "ann.smith@example.com") != "", "refused: " + weak)
	for fine in ["plum tractor violin", "Xk9#mQ2$vL7!", "je mange des pommes", "größe über alles 7", "雨が降っている日は家で本を読む"]:
		eq(PasswordKey.problem(fine, "ann.smith@example.com"), "", fine)
	eq(PasswordKey.problem("ab cd ef gh ".repeat(11), ""), "too_long")
	# RFC 7914 section 11 (PBKDF2-HMAC-SHA256, first 32 bytes).
	eq(PasswordKey.pbkdf2("passwd".to_utf8_buffer(), "salt".to_utf8_buffer(), 1).hex_encode(), "55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc")
	eq(PasswordKey.pbkdf2("Password".to_utf8_buffer(), "NaCl".to_utf8_buffer(), 80000).hex_encode(), "4ddcd8f60b98be21830cee5ef22701f9641a4418d04c0414aeff08876b34ab56")
	# Whose limits a visitor counts for: only what our own Caddy says is believed.
	eq(WsServer.place_of("/ws?ip=203.0.113.7", "127.0.0.1"), "203.0.113.7")
	eq(WsServer.place_of("/ws?ip=203.0.113.7", "198.51.100.2"), "198.51.100.2", "not a visitor's own word")
	eq(WsServer.place_of("/ws?ip=2001:DB8:1:2:3:4:5:6", "127.0.0.1"), "2001:db8:1:2", "a household")
	eq(WsServer.place_of("/ws?ip=2001:db8::7", "127.0.0.1"), "2001:db8:0:0")
	for junk in ["/ws", "/ws?ip=", "/ws?ip=evil", ""]:
		eq(WsServer.place_of(junk, "127.0.0.1"), "127.0.0.1")


## The screens, from an invite link to being in the group with a new account.
func test_password_screens() -> void:
	_start()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await _connected(bob)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Lisbon trip", "EUR")
	check(await settle([alice]), "synced")
	check((await alice.invite_by_email(g.scope, "bob@example.com", "Bob")).sent, "invited")
	var ui: Control = load("res://client/ui/app_ui.gd").new()
	ui.app = bob
	tree.root.add_child(ui)
	await frames(3)
	bob._take_invite_link("#join=" + mailed("join"))
	check(await wait_until(func(): return _button(ui.current(), "New here? Create an account") != null, 5.0), "both ways are there")
	check(ui.current().body.get_combined_minimum_size().x <= 328, "fits a 360 wide phone (%d)" % ui.current().body.get_combined_minimum_size().x)
	var google := _button(ui.current(), "Continue with Google")
	var email := _button(ui.current(), "Sign in with email and password")
	check(google.icon != null and email.icon != null and google.icon != email.icon, "each with its icon")
	eq(google.get_theme_color("icon_normal_color"), Color.WHITE, "Google's logo in its own colours")
	eq((google.get_theme_stylebox("normal") as StyleBoxFlat).bg_color, Color.WHITE, "on white, whatever the theme")
	eq(email.get_theme_color("icon_normal_color"), UiKit.TEXT, "the envelope like the text")
	_button(ui.current(), "New here? Create an account").pressed.emit()
	await frames(2)
	var s: PasswordScreen = ui.current()
	check(s.body.get_combined_minimum_size().x <= 328, "fits")
	s._go_button.pressed.emit()
	check(s._error.text != "", "an address is needed")
	s._email.text = "bob@example.com"
	s._go_button.pressed.emit()
	check(await wait_until(func(): return s._code != null, 5.0), "code asked for")
	check(s._password.secret, "hidden while typing")
	s._code.text = _code().left(4) + " " + _code().substr(4)
	s._password.text = "password1234"
	s._go_button.pressed.emit()
	eq(s._error.text, Screen.friendly("password_too_easy"))
	s._password.text = PASSWORD
	s.restyle()
	eq([s._password.text, s._code.text.length()], [PASSWORD, 9], "kept when the colours change")
	var began := Time.get_ticks_msec()
	var seen := [0]
	s._go_button.pressed.emit()
	check(s._go_button.disabled, "busy")
	check(await wait_until(func():
		seen[0] += 1
		return bob.is_signed_in(), 10.0), "account made")
	check(seen[0] > 10, "the screen kept going meanwhile (%d frames in %d ms)" % [seen[0], Time.get_ticks_msec() - began])
	await frames(2)
	check(ui.current() is ProfileSetupScreen, "picks a username")
	check((await bob.set_username("bobby")).ok, "picked")
	check(await wait_until(func(): return _button(ui.current(), "Join") != null, 5.0), "the invite is waiting")
	_button(ui.current(), "Join").pressed.emit()
	check(await wait_until(func(): return bob.ledger.groups().size() == 1, 5.0), "in the group")
	check(await settle(), "synced")
	await wait_until(func(): return not bob._invites_due and not bob._asking_invites, 5.0)
	await frames(3)
	eq([bob.invite_link, bob._invite_token, _button(ui.current(), "OK")], [{}, "", null], "and no word about the link being used up")

	ui.push(AccountScreen.new())
	await frames(2)
	_button(ui.current(), "Change password").pressed.emit()
	await frames(2)
	s = ui.current()
	eq([s.mode, s._email.text, s._email.editable], [PasswordScreen.CHANGE, "bob@example.com", false])
	ui.pop()
	await frames(2)
	await bob.sign_out()
	await _connected(bob)
	await frames(2)
	_button(ui.current(), "Sign in with email and password").pressed.emit()
	await frames(2)
	s = ui.current()
	s._email.text = "bob@example.com"
	s._password.text = "not the password"
	s._go_button.pressed.emit()
	check(await wait_until(func(): return s._error.text == Screen.friendly("wrong_login"), 5.0), "wrong one says so")
	s._password.text = PASSWORD
	s._go_button.pressed.emit()
	check(await wait_until(func(): return bob.is_signed_in(), 5.0), "right one gets in")
	ui.free()


func test_passwords_off() -> void:
	start_server()
	var ann := make_client("ann")
	await _connected(ann)
	check(not ann.has_passwords(), "needs email")
	eq((await ann.email_code("ann@example.com")).error, "passwords_off")
	eq((await ann.sign_in_with_password("ann@example.com", PASSWORD)).error, "passwords_off")


func _button(n: Node, text: String) -> Button:
	if n is Button and n.text == text:
		return n
	for ch in n.get_children():
		var hit := _button(ch, text)
		if hit:
			return hit
	return null

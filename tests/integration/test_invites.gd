extends IntegrationCase
## Inviting people to a group by email: from the invite to joining, and what
## could go wrong or be abused.


func _group(alice: ClientApp) -> String:
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Lisbon trip", "EUR")
	check(await settle([alice]), "synced")
	return g.scope


func _member(app: ClientApp, scope: String, name: String) -> Dictionary:
	for m in app.ledger.members(scope):
		if Merge.value(m, "display_name") == name:
			return m
	return {}


## The whole way: invited, already splitting costs, joins with the link using
## another Google address, and takes over what was waiting.
func test_invite_join_by_link() -> void:
	start_mail_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	var scope: String = await _group(alice)
	check(alice.can_invite_by_email(), "offered")
	var r: Dictionary = await alice.invite_by_email(scope, " Bob.Work@Example.com ", "Bob")
	check(r.ok and r.sent, "sent %s" % str(r))
	eq(mails.size(), 1)
	eq(mails[0].to, ["bob.work@example.com"])
	eq(mails[0].from, "Boogawise <invites@mail.boogawise.test>")
	eq(mails[0].subject, "alice invited you to \"Lisbon trip\" on Boogawise")
	check(str(mails[0].html).contains("https://boogawise.test/#join=" + mailed("join")), "the button has the link")
	check(mails[0]._headers.has("Authorization: Bearer re_test"), "with the key")
	check(mails[0].headers["List-Unsubscribe"].contains(mailed("stop")), "and mail apps can unsubscribe")

	# In the group at once, by the typed name; nobody there sees the address.
	check(await settle([alice]), "synced")
	var waiting := _member(alice, scope, "Bob")
	check(not waiting.is_empty() and Merge.value(waiting, "user_id") == null, "Bob is in it, not joined")
	check(alice.ledger.add_expense(scope, {"description": "Hotel", "amount": 10000}).ok, "split with him already")
	check(await settle([alice]), "synced")
	check(not JSON.stringify(server.db.rows("SELECT data FROM entities")).contains("bob.work"), "the address isn't in the group's data")
	check(not JSON.stringify(server.db.rows("SELECT summary FROM activity")).contains("bob.work"), "nor in its history")
	check(not JSON.stringify(server.db.rows("SELECT * FROM email_log")).contains("bob.work"), "nor in the sending log")

	# The link, before signing in: what it's for.
	check(await wait_until(func(): return bob.sync.state == SyncEngine.State.ANON), "connected")
	bob._take_invite_link("#join=" + mailed("join"))
	check(await wait_until(func(): return bob.invite_link.has("group"), 5.0), "told what it's for")
	eq([bob.invite_link.by, bob.invite_link.group], ["alice", "Lisbon trip"])
	await sign_in(bob, "bob.home@example.com", "Bob", "bobby")
	check(await wait_until(func(): return bob.invites.size() == 1, 5.0), "waiting after signing in")
	eq(bob.ledger.groups().size(), 0, "not in it before saying yes")
	var ok: Dictionary = await bob.accept_invite(bob.invites[0])
	check(ok.ok, "joined %s" % str(ok))
	check(await settle(), "synced")
	eq(bob.ledger.groups().size(), 1, "bob has the group")
	eq(bob.ledger.my_member_id(scope), waiting.id, "as the member who was waiting")
	eq(bob.ledger.my_net(scope), {"EUR": -5000}, "with what he owes")
	eq(str(Merge.value(alice.ledger.store.get_row(waiting.id), "display_name")), "bobby", "alice sees his username now")
	eq(server.db.rows("SELECT * FROM invites"), [], "the invite and the address are gone")
	var ui: Control = load("res://client/ui/screens/activity_screen.gd").new()
	var joined := false
	for a in alice.ledger.activity(scope):
		joined = joined or (a.type == "member" and a.summary.fields.has("user_id") and a.kind == "update")
	check(joined, "in the group's history")
	ui.free()

	# The link works once.
	var carol := make_client("carol")
	await frames(2)
	await sign_in(carol, "carol@example.com", "Carol")
	carol._take_invite_link("#join=" + mailed("join"))
	check(await wait_until(func(): return carol.invite_link.get("problem") == "gone", 5.0), "used up")
	eq((await carol.sync.rpc.request(Protocol.INVITE_ACCEPT, {"member_id": waiting.id, "token": mailed("join")})).e.code, "invite_gone")


## Someone whose Google address was invited finds the invite in the app,
## without the link; the inviter can't tell that there's such an account.
func test_invite_found_by_address() -> void:
	start_mail_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(bob, "bob@example.com", "Bob")
	var scope: String = await _group(alice)
	var known: Dictionary = await alice.invite_by_email(scope, "bob@example.com", "Bob")
	var unknown: Dictionary = await alice.invite_by_email(scope, "nobody@example.com", "Nobody")
	eq(known.keys(), unknown.keys(), "the same answer")
	eq([known.sent, known.problem], [unknown.sent, unknown.problem], "either way")
	check(await wait_until(func(): return bob.invites.size() == 1, 5.0), "bob's app shows it right away")
	eq(Merge.value(server.db.get_entity(known.member_id), "user_id"), null, "but he isn't added without asking")
	check((await bob.decline_invite(bob.invites[0])).ok, "no thanks")
	eq(bob.invites, [])
	eq(server.db.rows("SELECT email FROM invites").map(func(r): return r.email), ["nobody@example.com"], "his address is forgotten")
	check(not _member(alice, scope, "Bob").is_empty() or await wait_until(func(): return not _member(alice, scope, "Bob").is_empty(), 5.0), "still listed as not joined")
	# Someone else can't answer an invite that isn't theirs.
	var carol := make_client("carol")
	await frames(2)
	await sign_in(carol, "carol@example.com", "Carol")
	eq((await carol.sync.rpc.request(Protocol.INVITE_ACCEPT, {"member_id": unknown.member_id})).e.code, "invite_gone", "not hers")
	eq((await carol.sync.rpc.request(Protocol.INVITE_ACCEPT, {"member_id": unknown.member_id, "token": "x".repeat(43)})).e.code, "invite_gone", "nor with a guess")
	eq((await carol.sync.rpc.request(Protocol.INVITE_LIST, {})).r.invites, [], "nor see it")


## An invite ends with what it's for: the member removed, the group deleted,
## the inviter gone, or two weeks passed.
func test_invite_ends() -> void:
	start_mail_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(eve, "eve@example.com", "Eve")
	await sign_in(bob, "bob@example.com", "Bob")
	var scope: String = await _group(alice)
	check(alice.ledger.add_member(scope, person(eve)).ok, "eve is in it")
	check(await settle(), "synced")

	var one: Dictionary = await alice.invite_by_email(scope, "one@example.com", "One")
	check(await settle([alice]), "synced")
	check(alice.ledger.remove_member(scope, one.member_id).ok, "taken out again")
	check(await settle(), "synced")
	eq(server.invites.info(mailed("join")), {}, "removed: over")

	# Eve invites her other address, then is removed herself: that's no way back in.
	var two: Dictionary = await eve.invite_by_email(scope, "eve.second@example.com", "Friend")
	check(two.ok, "eve invites")
	var eves := mailed("join")
	check(not server.invites.info(eves).is_empty(), "open")
	check(alice.ledger.remove_member(scope, eve.ledger.my_member_id(scope)).ok, "eve removed")
	check(await settle(), "synced")
	eq(server.invites.info(eves), {}, "her invite is over too")

	var three: Dictionary = await alice.invite_by_email(scope, "three@example.com", "Three")
	var token := mailed("join")
	server.db.exec("UPDATE invites SET expires_at = ? WHERE member_id = ?", [int(Time.get_unix_time_from_system()) - 5, three.member_id])
	eq(server.invites.info(token), {}, "ran out")
	server.db.prune()
	eq(server.db.rows("SELECT * FROM invites WHERE email = 'three@example.com'"), [], "and its address is deleted")

	# Invited again (another address): the earlier link stops.
	var again: Dictionary = await alice.invite_by_email(scope, "three.new@example.com", "", three.member_id)
	check(again.ok and again.member_id == three.member_id, "same person %s" % str(again))
	eq(server.invites.info(token), {}, "old link")
	token = mailed("join")
	check(not server.invites.info(token).is_empty(), "new link")
	check(await settle([alice]), "synced")
	check(alice.ledger.delete_group(scope).ok, "group deleted")
	check(await settle(), "synced")
	eq(server.invites.info(token), {}, "over with the group")


## Nobody can use the invites to pester people, and an email can't carry bait.
func test_invites_cannot_be_abused() -> void:
	start_mail_server({"invites_per_day": 6})
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(bob, "bob@example.com", "Bob")
	var scope: String = await _group(alice)
	var invite := func(app: ClientApp, p: Dictionary) -> String:
		var q := {"scope": scope, "name": "X"}
		q.merge(p, true)
		var r: Dictionary = await app.sync.rpc.request(Protocol.INVITE, q)
		return "" if r.ok else str(r.e.code)
	eq(await invite.call(bob, {"email": "x@example.com"}), "forbidden", "not your group")
	for bad in ["", "x", "x@y", "a@example.com, b@example.com", "a@example.com\nBcc: c@example.com", "<a@example.com>", "a b@example.com", "\"a\"@example.com",
			"a@exa_mple.com", "a@example..com", "ä@example.com", ["a@example.com"], {"to": "a@example.com"}, null, 5]:
		eq(await invite.call(alice, {"email": bad}), "bad_email", "refused: " + str(bad).c_escape())
	eq(await invite.call(alice, {"email": "ok@example.com", "name": "  "}), "name:bad")
	eq(await invite.call(alice, {"email": "alice@example.com"}), "already_in_group", "yourself")
	eq(await invite.call(alice, {"email": "ok@example.com", "member_id": alice.ledger.my_member_id(scope)}), "already_in_group")
	eq(mails.size(), 0, "nothing sent by any of that")

	eq(await invite.call(alice, {"email": "v.ictim@gmail.com"}), "")
	eq(await invite.call(alice, {"email": "victim+2@googlemail.com"}), "already_invited", "the same mailbox, written differently")
	# Another group doesn't get around the limit per person for long.
	for i in 3:
		var g := alice.ledger.create_group("More %d" % i, "EUR")
		check(await settle([alice]), "synced")
		eq(await invite.call(alice, {"scope": g.scope, "email": "victim@gmail.com"}), "" if i < 2 else "invited_recently", "group %d" % i)
	for i in 3:
		eq(await invite.call(alice, {"email": "friend%d@example.com" % i}), "", "friend %d" % i)
	eq(await invite.call(alice, {"email": "friend9@example.com"}), "invite_limit", "per account per day")
	eq(mails.size(), 6)
	server.invites.per_user_per_day = 100
	server.invites.per_day = 6
	eq(await invite.call(alice, {"email": "friend9@example.com"}), "invite_limit_all", "everyone together")

	# What a group is called can't become a link, an address or a phone number.
	for bait in ["Win at evil.com", "https://evil.example/x", "see www.evil", "mail me@evil.example", "Call 1-800-555-0199 now", "x\nSubject: y evil.com"]:
		eq(Mailer.presentable(bait), "", "left out: " + bait.c_escape())
	for fine in ["Lisbon trip", "Flat 3B", "Mum & Dad's 60th", "Ski 2027", "Été à Paris 🎿"]:
		eq(Mailer.presentable(fine), fine)
	var m: Dictionary = server.mailer.compose("evil.com", "<img src=x onerror=alert(1)>", "https://boogawise.test/#join=t", "https://boogawise.test/s", 0)
	check(not m.html.contains("<img") and m.html.contains("&lt;img"), "escaped")
	check(not m.html.contains("evil.com") and not m.text.contains("evil.com"), "a username isn't a link either")


## "Don't email me again" works from the link and from a mail app's own button,
## not by just opening it (mail scanners do) or with a made-up link.
func test_dont_email_me_again() -> void:
	start_mail_server()
	var alice := make_client("alice")
	await frames(2)
	var scope: String = await _group(alice)
	check((await alice.invite_by_email(scope, "v.ictim@gmail.com", "V")).sent, "sent")
	var link := "/auth/email/stop?t=" + mailed("stop")
	var page := await http_get(link)
	check(page.code == 200 and page.body.contains("Don't email me again?") and page.body.contains("method=\"post\""), "asks first")
	eq(server.db.rows("SELECT * FROM email_stops").size(), 0, "opening it isn't enough")
	for forged in ["", "x.y", mailed("stop").get_slice(".", 0) + ".AAAA", mailed("stop") + "x", "<script>"]:
		await http_get("/auth/email/stop?t=" + forged.uri_encode(), [], HTTPClient.METHOD_POST)
	eq(server.db.rows("SELECT * FROM email_stops").size(), 0, "nor a made-up link")
	check((await http_get(link, [], HTTPClient.METHOD_POST)).body.contains("Nobody can invite this address any more"), "done")
	check(not JSON.stringify(server.db.rows("SELECT * FROM email_stops")).contains("ictim"), "kept without the address")
	server.db.exec("DELETE FROM email_log")
	server.db.exec("DELETE FROM invites")
	eq((await alice.invite_by_email(scope, "victim+again@gmail.com", "V2")).error, "email_stopped")
	eq(mails.size(), 1, "never again")
	eq((await http_get("/auth/report", [], HTTPClient.METHOD_POST)).code, 405, "POST only there")


## When the email can't be sent: tried again by itself, and by hand after that.
func test_email_problems() -> void:
	start_mail_server()
	var alice := make_client("alice")
	await frames(2)
	var scope: String = await _group(alice)
	mail_answer = {"status": 500, "body": "{\"name\":\"internal_server_error\"}"}
	var r: Dictionary = await alice.invite_by_email(scope, "bob@example.com", "Bob")
	check(r.ok and not r.sent and r.problem == "email_failed", "said so %s" % str(r))
	eq(mails.size(), Mailer.TRIES, "tried a few times")
	var keys := {}
	for m in mails:
		for h: String in m._headers:
			if h.begins_with("Idempotency-Key: "):
				keys[h] = true
	eq(keys.size(), 1, "as one email, never twice")
	mail_answer = {"status": 403, "body": "{\"name\":\"validation_error\"}"}
	r = await alice.invite_by_email(scope, "bob@example.com", "", r.member_id)
	eq([r.get("problem"), mails.size()], ["email_failed", Mailer.TRIES + 1], "a refusal isn't repeated")
	mail_answer = {"status": 200, "body": "{}"}
	r = await alice.invite_by_email(scope, "bob@example.com", "", r.member_id)
	check(r.ok and r.sent, "works later (failed ones don't count) %s" % str(r))
	eq(alice.ledger.members(scope).size() if await settle([alice]) else 0, 2, "still one Bob")
	eq((await alice.invite_by_email(scope, "bob@example.com", "", r.member_id)).error, "invited_recently")
	alice.sync.set_enabled(false)
	eq((await alice.invite_by_email(scope, "x@example.com", "X")).error, "offline")


## Without a key (or a public address) nothing is offered.
func test_invites_off() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	var scope: String = await _group(alice)
	check(not alice.can_invite_by_email(), "not offered")
	eq((await alice.invite_by_email(scope, "bob@example.com", "Bob")).error, "email_not_configured")


## The screens: invite from People, the card with Join, and joining.
func test_invite_screens() -> void:
	start_mail_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	var scope: String = await _group(alice)
	var ui := _ui(alice)
	await frames(3)
	ui.push(MembersScreen.make(scope))
	await frames(2)
	var people: MembersScreen = ui.current()
	people._picker._query.text = "bob@example.com"
	people._picker._search()
	check(_button(people._picker, "Invite by email") != null, "typing an address offers to invite it")
	_button(people._picker, "Invite by email").pressed.emit()
	await frames(2)
	var form: InviteScreen = ui.current()
	eq(form._email.text, "bob@example.com", "taken over")
	form._go()
	check(form._error.text != "", "a name is needed")
	form._name.text = "Bob"
	form.restyle()
	eq([form._name.text, form._email.text], ["Bob", "bob@example.com"], "kept when the colours change")
	form._go()
	check(await wait_until(func(): return ui.current() is MembersScreen, 5.0), "sent, back at People")
	check(await wait_until(func(): return _button(ui.current(), "Invite again") != null, 5.0), "with a way to send it again")
	ui.free()

	var bui := _ui(bob)
	await frames(3)
	check(await wait_until(func(): return bob.sync.state == SyncEngine.State.ANON), "connected")
	bob._take_invite_link("#join=" + mailed("join"))
	check(await wait_until(func(): return _says(bui.current(), "alice invited you to \"Lisbon trip\". Make an account or sign in to join."), 5.0), "on the sign-in screen")
	await sign_in(bob, "bob@example.com", "Bob")
	check(await wait_until(func(): return _button(bui.current(), "Join") != null, 5.0), "a card to join")
	_button(bui.current(), "Join").pressed.emit()
	check(await wait_until(func(): return bob.ledger.groups().size() == 1 and _button(bui.current(), "Join") == null, 5.0), "in the group, card gone")
	bob._take_invite_link("#join=" + mailed("join"))
	check(await wait_until(func(): return _button(bui.current(), "OK") != null, 5.0), "a used link says so")
	_button(bui.current(), "OK").pressed.emit()
	await frames(2)
	check(_button(bui.current(), "OK") == null, "until it's read")
	bui.free()


## Inviting by email while making the group: sent once the group is on the
## server; what couldn't be sent stays on the screen, with the reason.
func test_invite_while_creating_a_group() -> void:
	start_mail_server()
	var alice := make_client("alice")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(eve, "eve@example.com", "Eve")
	var ui := _ui(alice)
	await frames(3)
	ui.push(NewGroupScreen.new())
	await frames(2)
	var s: NewGroupScreen = ui.current()
	s._name.text = "Ski trip"
	s._people.append(person(eve))
	_button(s, "Invite by email").pressed.emit()
	await frames(2)
	var form: InviteScreen = ui.current()
	check(form is InviteScreen and _button(form, "Add") != null, "asks who")
	var add := func(who: String, email: String):
		var open: InviteScreen = ui.current()
		open._name.text = who
		open._email.text = email
		open._go()
	add.call("Me", "Alice@example.com")
	eq(form._error.text, Screen.friendly("already_in_group"), "not yourself")
	add.call("Bob", "bob@example.com")
	await frames(3)
	check(ui.current() == s and s._name.text == "Ski trip", "back, with everything still there")
	check(_says(s, "Gets an invite at bob@example.com"), "Bob is listed")
	s._picker._query.text = "carol@example.com"
	s._picker._search()
	_button(s._picker, "Invite by email").pressed.emit()
	await frames(2)
	form = ui.current()
	eq(form._email.text, "carol@example.com", "an address typed in the search is taken over")
	add.call("Bob again", "bob@example.com")
	eq(form._error.text, Screen.friendly("already_listed"))
	add.call("Carol", "carol@example.com")
	await frames(3)
	eq(mails.size(), 0, "nothing is sent before the group is made")
	server.db.stop_email(server.mailer.address_id("carol@example.com"))
	s._create()
	check(s._create_button.disabled, "busy")
	check(await wait_until(func(): return not s._sending, 10.0), "tried")
	check(ui.current() == s, "still open")
	eq(s._invites.map(func(p): return [p.name, p.error]), [["Carol", "email_stopped"]], "only Carol is left")
	check(_says(s, Screen.friendly("email_stopped")), "with the reason")
	eq([mails.size(), mails[0].to], [1, ["bob@example.com"]])
	check(mails[0].subject.contains("Ski trip"), "named after the group")
	check(not s._picker.visible and not s._name.editable, "the group exists now")
	check(await settle([alice, eve]), "synced")
	eq(alice.ledger.members(s.scope).map(func(m): return Merge.value(m, "display_name")), ["alice", "Bob", "eve"])
	server.db.exec("DELETE FROM email_stops")
	_button(s, "Try again").pressed.emit()
	check(await wait_until(func(): return ui.current() is GroupScreen, 10.0), "sent now: on to the group")
	eq(alice.ledger.groups().size(), 1, "one group, not two")
	eq(mails.size(), 2)

	# Offline: the group is made, the invites wait on the screen.
	ui.push(NewGroupScreen.new())
	await frames(2)
	s = ui.current()
	s._name.text = "Later"
	eq(s._add_invite("Dan", "dan@example.com"), "")
	alice.sync.set_enabled(false)
	s._create()
	check(await wait_until(func(): return not s._sending, 5.0), "tried")
	eq(s._invites[0].error, "offline")
	alice.sync.set_enabled(true)
	check(await settle([alice]), "back")
	# Closed while sending: it still happens, and is still said.
	s._create()
	ui.pop()
	check(await wait_until(func(): return mails.size() == 3, 10.0), "sent anyway")
	check(await wait_until(func(): return ui._toast != null and _find(ui._toast, func(n: Node): return n is Label and n.text == "Invite sent to Dan.") != null, 5.0), "and said")
	ui.free()


func _ui(app: ClientApp) -> Control:
	var ui: Control = load("res://client/ui/app_ui.gd").new()
	ui.app = app
	tree.root.add_child(ui)
	return ui


func _find(n: Node, pred: Callable) -> Node:
	if pred.call(n):
		return n
	for ch in n.get_children():
		var hit := _find(ch, pred)
		if hit:
			return hit
	return null


func _button(root: Node, text: String) -> Button:
	return _find(root, func(n: Node): return n is Button and n.text == text)


func _says(root: Node, text: String) -> bool:
	return _find(root, func(n: Node): return n is Label and n.text == text) != null

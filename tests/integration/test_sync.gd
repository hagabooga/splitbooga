extends IntegrationCase
## End-to-end: server + clients over real WebSockets.


## A new account picks a username first; usernames are unique ignoring case.
func test_username_profile() -> void:
	start_server()
	var dan := make_client("dan")
	var erin := make_client("erin")
	await frames(2)
	await sign_in(dan, "Dan.Lee+test@example.com", "Dan", "-")
	check(dan.needs_username(), "new account has no username yet")
	eq(dan.username(), "")
	var changed := [0]
	dan.profile_changed.connect(func(): changed[0] += 1)
	eq((await dan.set_username("ab")).get("error"), "bad_username", "too short")
	eq((await dan.set_username("dan lee")).get("error"), "bad_username", "no spaces")
	eq((await dan.set_username("_dan")).get("error"), "bad_username", "must start with a letter or digit")
	var ok: Dictionary = await dan.set_username("@Dan.Lee")
	check(ok.ok, "set username %s" % str(ok))
	eq(dan.username(), "dan.lee", "stored lower-case, without the @")
	check(not dan.needs_username(), "profile complete")
	check(changed[0] >= 1, "profile_changed emitted")
	eq(dan.ledger.my_name(), "dan.lee", "the ledger uses the new name")
	eq(str(server.db.user_by_id(dan.session.user_id()).get("username")), "dan.lee", "saved on the server")

	await sign_in(erin, "erin@example.com", "Erin")
	eq((await erin.set_username("DAN.LEE")).get("error"), "username_taken", "taken, ignoring case")
	check((await dan.set_username("dan.lee")).ok, "keeping your own name is fine")

	# Another device of the same account hears about a change right away.
	var dan2 := make_client("dan2")
	await frames(2)
	await sign_in(dan2, "Dan.Lee+test@example.com", "Dan")
	eq(dan2.username(), "dan.lee", "second device gets the username at sign-in")
	check((await dan.set_username("danny")).ok, "rename")
	check(await wait_until(func(): return dan2.username() == "danny", 5.0), "other device updated live")
	check((await erin.set_username("dan.lee")).ok, "old name is free again")

	# Offline: picking a username needs the server.
	dan.sync.set_enabled(false)
	eq((await dan.set_username("dan_offline")).get("error"), "offline")
	eq((await dan.search_users("er")).get("error"), "offline")


## Find people by username, add them, remove and re-add; renames show up in
## every group.
func test_groups_and_members_by_username() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	var carol := make_client("carol")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	await sign_in(carol, "carol@example.com", "Carol")
	var nameless := make_client("nameless")
	await frames(2)
	await sign_in(nameless, "bobcat@example.com", "No name yet", "-")

	# Search: by prefix, case/@ ignored, never yourself, not people without a username.
	var s: Dictionary = await alice.search_users("@BO")
	check(s.ok, "search %s" % str(s))
	eq(s.users, [person(bob)], "finds bob by prefix")
	eq((await alice.search_users("al")).users, [], "you don't find yourself")
	eq((await alice.search_users("b")).users, [], "needs 2 characters")
	eq((await alice.search_users("zz")).users, [], "nobody")
	eq((await alice.search_users("a b")).users, [], "not a username")

	var r := alice.ledger.create_group("Trip", "EUR", [s.users[0]])
	check(r.ok, "create_group %s" % str(r))
	eq(alice.ledger.members(r.scope).size(), 2, "two members locally, before sync")
	check(alice.ledger.has_member_user(r.scope, bob.session.user_id()), "bob is in it locally")
	check(await settle(), "settled")
	check(server.db.is_active_member(r.scope, alice.session.user_id()), "alice is an active member on the server")
	check(server.db.is_active_member(r.scope, bob.session.user_id()), "bob is an active member on the server")
	var groups := bob.ledger.groups()
	eq(groups.size(), 1, "bob sees the group")
	var bob_member := bob.ledger.my_member_id(r.scope)
	check(bob_member != "", "bob has a member record")
	eq(bob.ledger.member_name(r.scope, alice.ledger.my_member_id(r.scope)), "alice", "members are shown by username")
	eq(alice.ledger.add_member(r.scope, person(bob)).get("error"), "already_in_group")
	eq(alice.ledger.add_member(r.scope, {"id": "nope", "username": "x"}).get("error"), "bad_user")

	# Remove carol after adding her, then add her back: same member record.
	var add := alice.ledger.add_member(r.scope, person(carol))
	check(add.ok, "add carol")
	check(await settle(), "settle after carol")
	eq(carol.ledger.groups().size(), 1, "carol sees the group")
	check(alice.ledger.remove_member(r.scope, add.member_id).ok, "remove carol")
	check(await settle(), "settle after removal")
	eq(carol.ledger.groups().size(), 0, "carol no longer sees it")
	var back := alice.ledger.add_member(r.scope, person(carol))
	eq(back.get("member_id"), add.member_id, "re-added as the same member")
	check(await settle(), "settle after re-adding")
	eq(carol.ledger.groups().size(), 1, "carol sees it again")

	# Renaming updates the name in the group for everyone.
	check((await bob.set_username("bobby")).ok, "bob renames")
	check(await settle(), "settle after rename")
	eq(alice.ledger.member_name(r.scope, bob_member), "bobby", "alice sees the new name")
	eq(str(Merge.value(server.db.get_entity(bob_member), "display_name")), "bobby", "server too")
	eq((await alice.search_users("bob")).users, [person(bob)], "found by the new name")
	var feed_titles := []
	for a in alice.ledger.activity(r.scope):
		feed_titles.append(str(a.summary.get("title", "")))
	check(not feed_titles.has("bobby"), "renames don't clutter the activity feed")

	# Two people add the same person while offline: the later push is refused.
	var dave := make_user("dave")
	alice.sync.set_enabled(false)
	bob.sync.set_enabled(false)
	await frames(2)
	check(alice.ledger.add_member(r.scope, dave).ok, "alice adds dave offline")
	check(bob.ledger.add_member(r.scope, dave).ok, "bob adds dave offline")
	var rejected := []
	bob.sync.op_rejected.connect(func(_op, reason): rejected.append(reason))
	alice.sync.set_enabled(true)
	check(await settle([alice]), "alice synced first")
	bob.sync.set_enabled(true)
	check(await settle(), "both synced")
	eq(rejected, ["already_in_group"], "bob's duplicate refused")
	var daves := 0
	for m in bob.ledger.members(r.scope):
		if Merge.value(m, "user_id") == dave.id:
			daves += 1
	eq(daves, 1, "dave is in the group once")


## Only the group's creator deletes it (the server enforces it too); once
## they have left, anyone still in it may.
func test_delete_group_owner_only() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	check(alice.ledger.can_delete_group(g.scope), "the creator may delete")
	check(not bob.ledger.can_delete_group(g.scope), "others may not")
	eq(bob.ledger.delete_group(g.scope).get("error"), "owner_only", "bob's app refuses")
	# A tampered app is refused by the server, and can't make itself the owner.
	var del := Schema.make_op(g.scope, "group", g.group_id, {"deleted": true}, bob.hlc.tick())
	var promote := Schema.make_op(g.scope, "member", bob.ledger.my_member_id(g.scope), {"role": "owner"}, bob.hlc.tick())
	var r: Dictionary = await bob.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [del, promote]})
	eq([r.r.results[0].get("reason"), r.r.results[1].get("reason")], ["owner_only", "owner_is_creator"], "server refuses")
	eq(Merge.value(server.db.get_entity(g.group_id), "deleted"), false, "group still there")
	# The owner deletes it: gone for everyone.
	check(alice.ledger.delete_group(g.scope).ok, "alice deletes")
	check(await settle(), "synced after delete")
	eq(bob.ledger.groups().size(), 0, "bob no longer sees it")
	eq(alice.ledger.groups().size(), 0, "nor does alice")
	# Once the owner has left, anyone in the group may delete it.
	var g2 := alice.ledger.create_group("Flat", "USD", [person(bob)])
	check(await settle(), "second group synced")
	check(alice.ledger.leave_group(g2.scope).ok, "alice leaves")
	check(await settle(), "synced after leaving")
	check(bob.ledger.can_delete_group(g2.scope), "bob may delete once the owner left")
	var rejected := []
	bob.sync.op_rejected.connect(func(_op, reason): rejected.append(reason))
	check(bob.ledger.delete_group(g2.scope).ok, "bob deletes")
	check(await settle(), "synced after bob's delete")
	eq(rejected, [], "the server agreed")
	eq(bob.ledger.groups().size(), 0, "gone")


## A group everyone has left is deleted (nobody could ever reach it again),
## including ones abandoned before this rule (cleared at server start).
func test_last_member_leaving_deletes_group() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var solo := alice.ledger.create_group("Solo", "USD")
	alice.ledger.add_expense(solo.scope, {"description": "Lunch", "amount": 1200})
	var shared := alice.ledger.create_group("Shared", "USD", [person(bob)])
	check(await settle(), "synced")
	check(alice.ledger.leave_group(solo.scope).ok, "alice leaves her own group")
	check(alice.ledger.leave_group(shared.scope).ok, "alice leaves the shared group")
	check(await settle(), "synced after leaving")
	eq(Merge.value(server.db.get_entity(solo.group_id), "deleted"), true, "the group nobody is in was deleted")
	eq(Merge.value(server.db.get_entity(shared.group_id), "deleted"), false, "bob is still in the other one")
	eq(bob.ledger.groups().size(), 1, "bob still sees it")
	# A group abandoned before this rule existed: cleared by the maintenance pass.
	var old := alice.ledger.create_group("Old", "EUR")
	check(await settle(), "old group synced")
	var mine := alice.ledger.my_member_id(old.scope)
	server.db.set_membership(old.scope, mine, alice.session.user_id(), false)  # left, the old way
	eq(server.sync.delete_abandoned_groups(), 1, "one abandoned group found")
	eq(Merge.value(server.db.get_entity(old.group_id), "deleted"), true, "and deleted")
	eq(server.sync.delete_abandoned_groups(), 0, "nothing left to do")


## People across groups: what's between you and each person, over all groups.
func test_people_across_groups() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	var carol := make_client("carol")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	await sign_in(carol, "carol@example.com", "Carol")
	var trip := alice.ledger.create_group("Trip", "EUR", [person(bob), person(carol)])
	var flat := alice.ledger.create_group("Flat", "EUR", [person(bob)])
	check(await settle(), "groups synced")
	check(alice.ledger.add_expense(trip.scope, {"description": "Dinner", "amount": 9000}).ok, "alice pays 90 for 3")
	check(bob.ledger.add_expense(flat.scope, {"description": "Internet", "amount": 4000}).ok, "bob pays 40 for 2")
	check(await settle(), "expenses synced")

	var by_name := {}
	for p in alice.ledger.people():
		by_name[p.name] = p
	eq(by_name.keys().size(), 2, "alice shares groups with bob and carol")
	eq(by_name["bob"].net, {"EUR": 1000}, "bob owes alice 30 - 20 = 10")
	eq(by_name["bob"].groups.size(), 2, "over two groups")
	eq(by_name["carol"].net, {"EUR": 3000}, "carol owes alice 30")
	eq(alice.ledger.people()[0].name, "carol", "biggest open balance first")
	eq(bob.ledger.person(alice.session.user_id()).net, {"EUR": -1000}, "bob sees he owes alice 10")

	# Bob pays his trip share: what's left is alice owing bob 20 for the flat.
	var trip_payment: Dictionary = {}
	for ge in bob.ledger.person(alice.session.user_id()).groups:
		if ge.scope == trip.scope:
			trip_payment = ge.payments[0]
	check(bob.ledger.add_settlement(trip.scope, trip_payment.from, trip_payment.to, trip_payment.amount, trip_payment.currency).ok, "bob settles the trip")
	check(await settle(), "payment synced")
	eq(alice.ledger.person(bob.session.user_id()).net, {"EUR": -2000}, "now alice owes bob 20")


## Repeating expenses: the server adds every due one exactly once (also the
## ones that were due before the rule was created), until it's stopped.
func test_recurring_expenses() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Flat", "EUR", [person(bob)])
	check(await settle(), "synced")
	var start := "2026-08-15"
	var due := Recurrence.dates_until(start, "month", Schema.today())
	var r := alice.ledger.add_expense(g.scope, {"description": "Rent", "amount": 120000, "date": start, "repeat": "month"})
	check(r.ok, "repeating expense %s" % str(r))
	eq(r.id, Recurrence.occurrence_id(r.recurring_id, start), "the first one gets the id the server would give it")
	eq(alice.ledger.expenses(g.scope).size(), 1, "the first one shows right away (offline too)")
	check(await settle(), "synced")
	var rents := func(app: ClientApp) -> int:
		var n := 0
		for e in app.ledger.expenses(g.scope):
			if Merge.value(e, "recurring") == r.recurring_id:
				n += 1
		return n
	eq(rents.call(alice), due.size(), "every due month was added (%d)" % due.size())
	eq(rents.call(bob), due.size(), "bob has them too")
	eq(server.add_due_recurring(), 0, "running again adds nothing")
	eq(alice.ledger.recurring(g.scope).size(), 1, "the rule is listed")
	eq(alice.ledger.my_net(g.scope), {"EUR": 60000 * due.size()}, "bob owes half of every rent")

	# Rent goes up: the next one uses the new amount, the past ones don't change.
	var me := alice.ledger.my_member_id(g.scope)
	var split := SplitCalc.equal_split(alice.ledger.member_ids(g.scope))
	var new_fin := SplitCalc.build_fin(130000, "EUR", [{"m": me, "a": 130000}], split)
	check(alice.ledger.update_recurring(r.recurring_id, {"fin": new_fin, "description": "Rent (new)"}).ok, "edit the rule")
	check(await settle(), "synced")
	var next := Recurrence.next_after(start, "month", Schema.today())
	eq(server.sync.add_due_recurring(next), 1, "next month's one is added")
	server.add_due_recurring()  # (tells the apps)
	check(await settle(), "synced")
	var upcoming := alice.store.get_row(Recurrence.occurrence_id(r.recurring_id, next))
	eq(Merge.value(upcoming, "fin").amount, 130000, "with the new amount")
	eq(Merge.value(upcoming, "description"), "Rent (new)", "and description")
	eq(Merge.value(upcoming, "author"), me, "added in the name of whoever set it up")
	eq(Merge.value(alice.store.get_row(r.id), "fin").amount, 120000, "the first one is unchanged")
	eq(alice.ledger.update_recurring("nope", {"notes": "x"}).get("error"), "unknown_recurring")
	# Only whoever set it up changes or stops it (and the ones it added).
	eq(bob.ledger.update_recurring(r.recurring_id, {"notes": "x"}).get("error"), "not_author", "bob can't change alice's")
	eq(bob.ledger.stop_recurring(r.recurring_id).get("error"), "not_author", "or stop it")
	eq(bob.ledger.update_expense(upcoming.id, {"notes": "x"}).get("error"), "not_author", "or edit one it added")

	check(alice.ledger.stop_recurring(r.recurring_id).ok, "stop")
	check(await settle(), "synced")
	eq(alice.ledger.recurring(g.scope).size(), 0, "no longer listed")
	eq(rents.call(bob), due.size() + 1, "the ones already added stay")

	# A rule must name its creator as author.
	var bob_member := bob.ledger.my_member_id(g.scope)
	var fin := SplitCalc.build_fin(1000, "EUR", [{"m": bob_member, "a": 1000}], SplitCalc.equal_split([bob_member]))
	var forged := Schema.make_op(g.scope, "recurring", Uuid7.generate(), {"fin": fin, "description": "x", "every": "week",
		"start": Schema.today(), "author": bob_member}, alice.hlc.tick())
	var pr: Dictionary = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [forged]})
	eq(pr.r.results[0].get("reason"), "author_must_be_self", "can't create one in someone else's name")


## Notifications: what's new goes to the people it concerns, as an empty push;
## their service worker then fetches the text with its subscription secret.
func test_push_notifications() -> void:
	start_server({"push_key": preload("res://tests/unit/test_google.gd").TEST_PUSH_KEY, "public_url": "http://split.example.com", "push_hosts": ["push.example.com"]})
	var sent := []
	server.push.sender = func(endpoint: String, headers: PackedStringArray) -> int:
		sent.append({"endpoint": endpoint, "headers": headers})
		return 410 if endpoint.ends_with("/gone") else 201
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	eq(str(bob.sync.server_info.get("push_key")), server.push.public_key(), "apps get the key to subscribe with")
	var bob_sub := {"endpoint": "https://push.example.com/send/bob-device", "p256dh": "BPk" + "x".repeat(80), "auth": "bob-secret-auth-key"}
	check((await bob.sync.rpc.request(Protocol.PUSH_SUBSCRIBE, bob_sub)).ok, "bob's device subscribes")
	check((await alice.sync.rpc.request(Protocol.PUSH_SUBSCRIBE, {"endpoint": "https://push.example.com/send/alice-device",
		"p256dh": "BPk" + "y".repeat(80), "auth": "alice-secret-auth-key"})).ok, "alice's too")
	eq((await bob.sync.rpc.request(Protocol.PUSH_SUBSCRIBE, {"endpoint": "http://not-https", "p256dh": "x", "auth": "y"})).e.get("code"), "bad_request", "https endpoints only")

	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	check(alice.ledger.add_expense(g.scope, {"description": "Dinner", "amount": 9000}).ok, "alice adds an expense")
	check(await settle(), "synced")
	check(await wait_until(func(): return sent.size() >= 1, 5.0), "a push went out after the short pause")
	await sleep_ms(300)
	var endpoints := sent.map(func(s): return s.endpoint)
	eq(endpoints, ["https://push.example.com/send/bob-device"], "only bob, once (being added + the expense, together)")
	var auth := ""
	for h in sent[0].headers:
		if h.begins_with("Authorization: "):
			auth = h
	check(auth.begins_with("Authorization: vapid t=ey") and auth.ends_with(", k=" + server.push.public_key()), "VAPID authorization")

	var pending := await _http_get("/auth/push/pending?endpoint=%s&auth=%s" % [bob_sub.endpoint.uri_encode(), bob_sub.auth])
	var items: Variant = JSON.parse_string(pending.body)
	eq(items.map(func(i): return i.body), ["alice added you to Trip", "alice added Dinner · €90.00"], "the messages, oldest first")
	eq(items[0].title, "Trip", "titled with the group")
	eq(JSON.parse_string((await _http_get("/auth/push/pending?endpoint=%s&auth=%s" % [bob_sub.endpoint.uri_encode(), bob_sub.auth])).body), [], "each message is fetched once")
	eq(JSON.parse_string((await _http_get("/auth/push/pending?endpoint=%s&auth=wrong" % bob_sub.endpoint.uri_encode())).body), [], "the secret is required")

	# A subscription the push service says is gone is forgotten.
	check((await alice.sync.rpc.request(Protocol.PUSH_SUBSCRIBE, {"endpoint": "https://push.example.com/send/gone", "p256dh": "BPk" + "z".repeat(80), "auth": "gone-secret-auth-key"})).ok, "alice's old device")
	check(bob.ledger.add_comment(alice.ledger.expenses(g.scope)[0].id, "thanks!").ok, "bob comments")
	check(await settle(), "synced")
	check(await wait_until(func(): return server.db.push_sub("https://push.example.com/send/gone").is_empty(), 5.0), "410 -> removed")
	check(sent.any(func(s): return s.endpoint == "https://push.example.com/send/alice-device"), "alice is told about bob's comment")


## "Remind to pay": the server works out the amount, notifies, logs it in the
## group's activity, and allows one a day per person per group.
func test_remind_to_pay() -> void:
	start_server({"push_key": preload("res://tests/unit/test_google.gd").TEST_PUSH_KEY, "public_url": "http://split.example.com", "push_hosts": ["push.example.com"]})
	server.push.sender = func(_e: String, _h: PackedStringArray) -> int: return 201
	var alice := make_client("alice")
	var bob := make_client("bob")
	var carol := make_client("carol")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	await sign_in(carol, "carol@example.com", "Carol")
	var bob_sub := {"endpoint": "https://push.example.com/send/bob", "p256dh": "BPk" + "x".repeat(80), "auth": "bob-secret-auth-key"}
	check((await bob.sync.rpc.request(Protocol.PUSH_SUBSCRIBE, bob_sub)).ok, "bob gets notifications")
	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	check(alice.ledger.add_expense(g.scope, {"description": "Dinner", "amount": 9000}).ok, "alice pays 90 for both")
	check(await settle(), "synced")
	var bob_m := bob.ledger.my_member_id(g.scope)
	var alice_m := alice.ledger.my_member_id(g.scope)
	await _http_get("/auth/push/pending?endpoint=%s&auth=%s" % [bob_sub.endpoint.uri_encode(), bob_sub.auth])  # (clear older messages)

	var r: Dictionary = await alice.remind(g.scope, bob_m)
	eq(r, {"ok": true, "owed": "€45.00"}, "reminded, amount from the server")
	eq((await alice.remind(g.scope, bob_m)).get("error"), "reminded_recently", "once a day")
	eq((await bob.remind(g.scope, alice_m)).get("error"), "nothing_owed", "alice owes bob nothing")
	eq((await alice.remind(g.scope, alice_m)).get("error"), "unknown_member", "not yourself")
	eq((await carol.remind(g.scope, bob_m)).get("error"), "forbidden", "only people in the group")
	check(await settle(), "synced")
	var lines := []
	for a in bob.ledger.activity(g.scope):
		lines.append(ActivityScreen.describe(bob.ledger, g.scope, a))
	check(lines.has("alice reminded you to pay €45.00."), "in bob's activity: %s" % str(lines))
	check(await wait_until(func(): return server.push._due.is_empty(), 5.0), "push sent")
	var items: Variant = JSON.parse_string((await _http_get("/auth/push/pending?endpoint=%s&auth=%s" % [bob_sub.endpoint.uri_encode(), bob_sub.auth])).body)
	eq(items.map(func(i): return i.body), ["alice reminds you: you owe them €45.00"], "bob's notification")


## Exchange rates: fetched by the server, handed to apps, kept for offline use.
func test_exchange_rates() -> void:
	start_server()
	server.fx.fetch = func() -> Dictionary:
		return {"amount": 1.0, "base": "EUR", "date": "2026-11-27", "rates": {"USD": 1.1, "GBP": 0.8}}
	await server.fx.refresh_if_old()
	eq(server.fx.current().get("date"), "2026-11-27", "stored on the server")
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	eq(alice.fx.get("date"), "2026-11-27", "the app got them with hello")
	check(FileAccess.file_exists(alice.session.base_dir.path_join("fx.json")), "kept for offline use")
	eq(alice.ledger.home_currency(), "USD", "default currency from the profile")
	eq(alice.ledger.approx_total({"EUR": 1000, "USD": 1100}), {"value": 2200, "missing": [], "currency": "USD", "date": "2026-11-27"}, "€10 + $11 = about $22")
	eq(alice.ledger.approx_total({"USD": 500}), {}, "only your own currency: nothing to add")
	var again := ClientApp.new("alice", url())
	again.base_dir = alice.base_dir
	again.session.base_dir = alice.session.base_dir
	again._load_fx()
	eq(again.fx.get("date"), "2026-11-27", "available after a restart, before connecting")
	again.free()


## Searching and filtering a group's expenses and payments.
func test_search_and_filter() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	var l := alice.ledger
	var me := l.my_member_id(g.scope)
	var bob_m := ""
	for m in l.members(g.scope):
		if Merge.value(m, "user_id") == bob.session.user_id():
			bob_m = m.id
	check(l.add_expense(g.scope, {"description": "Dinner at Taberna", "amount": 9000, "category": "Food & drink", "date": "2026-10-05"}).ok, "dinner")
	check(l.add_expense(g.scope, {"description": "Taxi", "amount": 3000, "category": "Transport", "date": "2026-11-02"}).ok, "taxi")
	check(l.add_expense(g.scope, {"description": "Snacks", "amount": 2000, "date": "2026-11-03", "notes": "for the train",
		"split": SplitCalc.equal_split([me])}).ok, "snacks, only alice")
	check(l.add_settlement(g.scope, bob_m, me, 1000, "EUR", "2026-11-10").ok, "bob pays alice")
	var names := func(items: Array) -> Array:
		var out := []
		for it in items:
			out.append(str(Merge.value(it.row, "description")) if it.kind == "expense" else "payment")
		return out
	eq(names.call(l.filter_feed(g.scope, {"text": "TABERNA"})), ["Dinner at Taberna"], "text, any case")
	eq(names.call(l.filter_feed(g.scope, {"text": "90"})), ["Dinner at Taberna"], "by amount")
	eq(names.call(l.filter_feed(g.scope, {"text": "train"})), ["Snacks"], "by notes")
	eq(names.call(l.filter_feed(g.scope, {"category": "Transport"})), ["Taxi"], "by category")
	eq(names.call(l.filter_feed(g.scope, {"category": "payments"})), ["payment"], "payments only")
	eq(names.call(l.filter_feed(g.scope, {"month": "2026-10"})), ["Dinner at Taberna"], "by month")
	eq(names.call(l.filter_feed(g.scope, {"member": bob_m})), ["payment", "Taxi", "Dinner at Taberna"], "everything bob is in, newest first")
	eq(names.call(l.filter_feed(g.scope, {"member": bob_m, "month": "2026-11", "text": "tax"})), ["Taxi"], "filters combine")
	eq(l.filter_feed(g.scope, {}).size(), 4, "no filter: everything")
	eq(l.feed_months(g.scope), ["2026-11", "2026-10"], "months with entries, newest first")

	# Spreadsheet export of the same group.
	var rows := l.export_csv(g.scope).strip_edges().split("\n")
	eq(rows.size(), 5, "header + 4 rows")
	eq(rows[0], "Date,Type,Description,Category,Notes,Currency,Amount,Paid by,alice,bob", "header with a column per person")
	eq(rows[1], "2026-10-05,Expense,Dinner at Taberna,Food & drink,,EUR,90.00,alice,45.00,-45.00", "oldest first; balance effect per person")
	eq(rows[3], "2026-11-03,Expense,Snacks,,for the train,EUR,20.00,alice,0.00,", "someone not involved: empty")
	eq(rows[4], "2026-11-10,Payment,bob paid alice,,,EUR,10.00,bob,-10.00,10.00", "a payment")
	eq(Ledger._csv_row(["a,b", "say \"hi\"", null, "two\nlines"]), "\"a,b\",\"say \"\"hi\"\"\",,\"two\nlines\"", "CSV quoting")
	check(l.export_file_name(g.scope).begins_with("Trip ") and l.export_file_name(g.scope).ends_with(".csv"), "file name")


## Deleting an account removes the personal data; groups keep the expenses
## (shown as "Deleted user") so the others' balances still add up.
func test_delete_account() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	var bob2 := make_client("bob2")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	await sign_in(bob2, "bob@example.com", "Bob")  # bob's second device
	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	var bob_member := bob.ledger.my_member_id(g.scope)
	check(bob.ledger.add_expense(g.scope, {"description": "Taxi", "amount": 3000}).ok, "bob pays")
	check(await settle(), "expense synced")
	var bob_id := bob.session.user_id()
	var signed_out := [false]
	bob.signed_out.connect(func(): signed_out[0] = true)

	var r: Dictionary = await bob.delete_account()
	check(r.ok, "deleted %s" % str(r))
	check(signed_out[0] and not bob.is_signed_in(), "this device is signed out")
	check(server.db.user_by_id(bob_id).is_empty(), "account gone")
	eq(int(server.db.one("SELECT COUNT(*) AS n FROM sessions WHERE user_id = ?", [bob_id]).n), 0, "sessions gone")
	check(server.db.get_entity(bob_id).is_empty(), "private profile gone")
	check(await wait_until(func(): return not bob2.is_signed_in() or bob2.sync.state != SyncEngine.State.LIVE, 10.0), "other device cut off")
	check(await settle([alice]), "alice synced")
	var row := alice.store.get_row(bob_member)
	eq(Merge.value(row, "display_name"), "Deleted user", "shown as Deleted user")
	eq(Merge.value(row, "removed"), true, "no longer in the group")
	eq(alice.ledger.expenses(g.scope).size(), 1, "the expense stays")
	eq(alice.ledger.my_net(g.scope), {"EUR": -1500}, "alice still owes her half")
	var carol := make_client("carol")
	await frames(2)
	await sign_in(carol, "carol@example.com", "Carol", "bob")
	eq(carol.username(), "bob", "the username is free again")


## Daily backups: encrypted, restorable, old ones pruned.
func test_backup_and_restore() -> void:
	var backups := ProjectSettings.globalize_path("user://test_runs/backups_%d" % (randi() % 100000))
	start_server({"backup_dir": backups, "backup_password": "correct horse battery"})
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Backed up", "EUR")
	var e := alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 24000})
	check(await settle(), "synced")
	eq(server.backup_if_due(), {}, "not due again right after the start-up backup")
	var r := server.backup_if_due(true)
	check(r.get("ok", false), "backup written %s" % str(r))
	check(FileAccess.file_exists(r.path), "file exists")
	var head := FileAccess.get_file_as_bytes(r.path).slice(0, 4096).get_string_from_ascii()
	check(not head.contains("SQLite format"), "the file is encrypted")

	var target := ProjectSettings.globalize_path(run_dir.path_join("restored"))
	var rr := Backup.restore(r.path, "correct horse battery", target)
	check(rr.ok, "restored %s" % str(rr))
	var restored := ServerDB.new()
	check(restored.open(target), "restored database opens")
	eq(Merge.value(restored.get_entity(e.id), "description"), "Hotel", "the expense is in the backup")
	restored.close()
	eq(Backup.restore(r.path, "correct horse battery", target).get("ok"), false, "never restores over existing data")

	# Only the newest Backup.KEEP are kept, by date, whatever the name (these
	# old ones are named like backups from before the app was renamed).
	for i in Backup.KEEP + 2:
		var f := FileAccess.open(backups.path_join("splitbooga-2000-01-%02d-000000.sbk" % (i + 1)), FileAccess.WRITE)
		f.store_string("old")
		f.close()
	server.backup_if_due(true)
	eq(Backup.list(backups).size(), Backup.KEEP, "pruned to %d" % Backup.KEEP)
	check(not Backup.list(backups)[0].begins_with("splitbooga-2000"), "the newest (real) backups are the ones kept")
	rm_rf(backups)


## From before the app was renamed (splitbooga): a desktop's data folder moves
## into the new one, and the database file takes the new name, data and all.
func test_data_from_before_the_rename() -> void:
	var root := ProjectSettings.globalize_path("user://test_runs/rename_%d" % (randi() % 100000))
	var old := root.path_join("splitbooga")
	var here := root.path_join("Boogawise")
	var db := ServerDB.new()
	check(db.open(old.path_join("server")), "a database in the old folder")
	db.set_meta_value("probe", "kept")
	db.close()
	check(DirAccess.rename_absolute(old.path_join("server").path_join(ServerDB.FILE), old.path_join("server").path_join(ServerDB.OLD_FILE)) == OK, "named the old way")
	DirAccess.make_dir_recursive_absolute(old.path_join("profiles/default"))
	FileAccess.open(old.path_join("settings.cfg"), FileAccess.WRITE).store_string("[ui]\ntheme=\"light\"\n")
	DirAccess.make_dir_recursive_absolute(here.path_join("profiles"))  # one already here stays
	var main := preload("res://main.gd")
	eq(main.move_old_data(here, old), [], "nothing stuck")
	check(DirAccess.dir_exists_absolute(here.path_join("server")) and not DirAccess.dir_exists_absolute(old.path_join("server")), "the server's data moved")
	check(FileAccess.file_exists(here.path_join("settings.cfg")), "the settings moved")
	check(DirAccess.dir_exists_absolute(old.path_join("profiles/default")), "what already exists here isn't replaced")
	var again := ServerDB.new()
	check(again.open(here.path_join("server")), "opens")
	eq(again.get_meta_value("probe"), "kept", "the same data")
	again.close()
	check(FileAccess.file_exists(here.path_join("server").path_join(ServerDB.FILE)), "under the new file name")
	check(not FileAccess.file_exists(here.path_join("server").path_join(ServerDB.OLD_FILE)), "not the old one")
	eq(main.move_old_data(here, old), [], "a second run does nothing")
	rm_rf(root)


## Devices edit while offline, then reconnect and converge. Only whoever
## added an expense changes it, so the edits that race are one person's two
## devices; someone else's change to it is refused and rolled back.
func test_offline_edits_converge() -> void:
	start_server()
	var alice := make_client("alice")
	var phone := make_client("alice_phone")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(phone, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Flat", "USD", [person(bob)])
	check(await settle(), "group synced")
	var scope: String = g.scope
	var e1 := alice.ledger.add_expense(scope, {"description": "Dinner", "amount": 10000})
	var e2 := alice.ledger.add_expense(scope, {"description": "Taxi", "amount": 3000})
	check(e1.ok and e2.ok, "expenses %s %s" % [str(e1), str(e2)])
	check(await settle(), "expenses synced")
	eq(bob.ledger.expenses(scope).size(), 2, "bob has both expenses")
	eq(phone.ledger.expenses(scope).size(), 2, "so does alice's phone")

	for app in [alice, phone, bob]:
		app.sync.set_enabled(false)
	await frames(2)
	var a_mine := alice.ledger.my_member_id(scope)
	var b_mine := bob.ledger.my_member_id(scope)
	var rejected := []
	bob.sync.op_rejected.connect(func(_op, reason): rejected.append(reason))

	# Same field on both devices: the later edit wins.
	check(alice.ledger.update_expense(e1.id, {"description": "Dinner (laptop)"}).ok, "laptop edit")
	await sleep_ms(25)
	check(phone.ledger.update_expense(e1.id, {"description": "Dinner (phone)"}).ok, "phone edit")
	# Different fields: both survive (money is one register, notes another).
	check(alice.ledger.update_expense(e1.id, {"amount": 12000}).ok, "laptop amount")
	check(phone.ledger.update_expense(e1.id, {"notes": "phone was here"}).ok, "phone notes")
	# Edit vs delete: the later write wins.
	check(alice.ledger.update_expense(e2.id, {"description": "Taxi home"}).ok, "laptop taxi")
	await sleep_ms(25)
	check(phone.ledger.delete_expense(e2.id).ok, "phone delete")
	# Bob may not change alice's expense; an app that tries anyway (say an old
	# version) sees the server refuse it and the change roll back.
	eq(bob.ledger.update_expense(e1.id, {"notes": "bob was here"}).get("error"), "not_author", "only the author edits")
	eq(bob.ledger.delete_expense(e1.id).get("error"), "not_author", "or deletes")
	bob.store.add_op(Schema.make_op(scope, "expense", e1.id, {"notes": "bob was here"}, bob.hlc.tick()))
	eq(Merge.value(bob.store.get_row(e1.id), "notes"), "bob was here", "(shown on his phone until the server says no)")
	# New data on all sides.
	check(alice.ledger.add_expense(scope, {"description": "Groceries", "amount": 4550}).ok, "laptop groceries")
	check(bob.ledger.add_settlement(scope, b_mine, a_mine, 2500, "USD").ok, "bob settles up")
	eq(alice.store.pending_count(), 4, "the laptop queued 4 ops offline")
	eq(phone.store.pending_count(), 3, "the phone 3")
	eq(bob.store.pending_count(), 2, "bob 2")

	for app in [alice, phone, bob]:
		app.sync.set_enabled(true)
	check(await settle(), "converged after reconnect")

	var e1a := alice.store.get_row(e1.id)
	var e1b := bob.store.get_row(e1.id)
	eq(Protocol.canonical(e1a.f), Protocol.canonical(e1b.f), "E1 identical on alice's laptop and bob's phone")
	eq(Protocol.canonical(e1a.f), Protocol.canonical(phone.store.get_row(e1.id).f), "and alice's phone")
	eq(Merge.value(e1a, "description"), "Dinner (phone)", "later description wins")
	eq(Merge.value(e1a, "fin").amount, 12000, "the laptop's amount kept")
	eq(Merge.value(e1a, "notes"), "phone was here", "the phone's notes kept, not bob's")
	eq(rejected, ["not_author"], "bob's edit was refused")
	eq(Merge.value(alice.store.get_row(e2.id), "deleted"), true, "later delete wins")
	eq(Protocol.canonical(e1a.f), Protocol.canonical(server.db.get_entity(e1.id).f), "server agrees")
	eq(alice.ledger.expenses(scope).size(), 2, "dinner + groceries visible")
	eq(Protocol.canonical(alice.ledger.balances(scope).net), Protocol.canonical(bob.ledger.balances(scope).net), "same balances")
	# Alice paid 120 + 45.50 split in two; Bob paid back 25.
	eq(alice.ledger.my_net(scope), {"USD": 6000 + 2275 - 2500}, "alice's balance")
	eq(bob.ledger.activity(scope).size() > 0, true, "activity feed synced")


## Only whoever added an expense or payment changes it (edit, delete,
## restore); anyone in the group may once they've left it. Group settings
## stay open to everyone. The activity feed says what changed, from what to what.
func test_author_only_and_activity() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Trip", "EUR", [person(bob)])
	check(await settle(), "synced")
	var scope: String = g.scope
	var a_mine := alice.ledger.my_member_id(scope)
	var b_mine := bob.ledger.my_member_id(scope)
	var year := Schema.today().left(4)
	var e := alice.ledger.add_expense(scope, {"description": "Dinner", "amount": 9000, "date": year + "-01-05"})
	var p := alice.ledger.add_settlement(scope, b_mine, a_mine, 1000, "EUR")
	check(e.ok and p.ok, "alice adds an expense and records bob's payment")
	check(await settle(), "synced")
	eq(Merge.value(bob.store.get_row(e.id), "author"), a_mine, "the expense records who added it")
	eq(Merge.value(bob.store.get_row(p.id), "author"), a_mine, "so does the payment")
	check(alice.ledger.can_change(alice.store.get_row(e.id)), "alice may change it")
	check(not bob.ledger.can_change(bob.store.get_row(e.id)), "bob may not")
	eq(bob.ledger.update_expense(e.id, {"amount": 100}).get("error"), "not_author", "bob can't edit it")
	eq(bob.ledger.delete_expense(e.id).get("error"), "not_author", "or delete it")
	eq(bob.ledger.delete_settlement(p.id).get("error"), "not_author", "or the payment alice recorded")

	# The server refuses it too, whatever an app sends.
	var bfin := SplitCalc.build_fin(500, "EUR", [{"m": b_mine, "a": 500}], SplitCalc.equal_split([b_mine]))
	var edit := Schema.make_op(scope, "expense", e.id, {"description": "mine now"}, bob.hlc.tick())
	var claim := Schema.make_op(scope, "expense", e.id, {"author": b_mine}, bob.hlc.tick())
	var as_alice := Schema.make_op(scope, "expense", Uuid7.generate(), {"fin": bfin, "description": "x", "date": Schema.today(), "author": a_mine}, bob.hlc.tick())
	var undo := Schema.make_op(scope, "settlement", p.id, {"deleted": true}, bob.hlc.tick())
	var r: Dictionary = await bob.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [edit, claim, as_alice, undo]})
	eq(r.r.results.map(func(x): return x.get("reason")), ["not_author", "author_immutable", "author_must_be_self", "not_author"], "server rules")
	# An app from before authors were recorded sends none: the server fills it in.
	var legacy := Schema.make_op(scope, "expense", Uuid7.generate(), {"fin": bfin, "description": "Snacks", "date": Schema.today()}, bob.hlc.tick())
	r = await bob.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [legacy]})
	eq(r.r.results[0].status, "ok", "accepted")
	eq(Merge.value(server.db.get_entity(legacy.id), "author"), b_mine, "with bob as its author")

	# Expenses from before authors were recorded get theirs from the activity log, once.
	var afin := SplitCalc.build_fin(700, "EUR", [{"m": a_mine, "a": 700}], SplitCalc.equal_split([a_mine]))
	var old_id := Uuid7.generate()
	server.db.begin()
	server.sync.server_write(scope, "expense", old_id, {"fin": afin, "description": "Old one", "date": Schema.today(), "deleted": false}, alice.session.user_id())
	server.db.set_meta_value("authors_backfilled", "")
	check(server.db.commit(), "an old-style expense")
	eq(server.sync.backfill_authors(), 1, "one to fill in")
	eq(Merge.value(server.db.get_entity(old_id), "author"), a_mine, "alice added it")
	eq(server.sync.backfill_authors(), 0, "only once")
	server.add_due_recurring()  # (tells the apps)

	# Group settings: anyone in the group.
	check(bob.ledger.update_group(scope, {"name": "Lisbon trip", "default_currency": "USD", "simplify_debts": true}).ok, "bob changes the group's settings")
	check(alice.ledger.update_expense(e.id, {"description": "Dinner out", "amount": 12000, "date": year + "-01-06", "notes": "with dessert"}).ok, "alice edits hers")
	check(alice.ledger.delete_settlement(p.id).ok, "alice deletes the payment she recorded")
	check(await settle(), "synced")
	eq(Merge.value(alice.ledger.group(scope), "name"), "Lisbon trip", "bob's settings apply")

	var lines := []
	for a in bob.ledger.activity(scope):
		lines.append(ActivityScreen.describe(bob.ledger, scope, a))
	for want in [
		"You renamed the group from \"Trip\" to \"Lisbon trip\", changed the default currency from EUR to USD and turned simplify debts on.",
		"alice edited \"Dinner out\": renamed from \"Dinner\", amount from €90.00 to €120.00, date from %s to %s, notes added." % [UiKit.short_date(year + "-01-05"), UiKit.short_date(year + "-01-06")],
		"alice deleted a payment (You paid alice €10.00).",
		"You paid alice €10.00 (recorded by alice).",
		"You added \"Snacks\" (€5.00).",
	]:
		check(lines.has(want), "bob's activity has: %s\n  (has: %s)" % [want, "\n   ".join(lines)])

	# Once alice has left the group, the rest may change what she added.
	check(bob.ledger.add_settlement(scope, b_mine, a_mine, 6000, "EUR").ok, "bob pays alice back")
	check(await settle(), "synced")
	check(alice.ledger.leave_group(scope).ok, "alice leaves")
	check(await settle(), "synced")
	check(bob.ledger.can_change(bob.store.get_row(e.id)), "bob may change it now")
	check(bob.ledger.update_expense(e.id, {"notes": "alice left"}).ok, "bob edits it")
	check(await settle(), "synced")
	eq(Merge.value(server.db.get_entity(e.id), "notes"), "alice left", "the server took it")


## Pushing the same op twice is harmless (lost-ack retry).
func test_duplicate_push_is_idempotent() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Dup", "USD")
	check(await settle(), "settled")
	var op := Schema.make_op(g.scope, "group", g.group_id, {"name": "Dup 2"}, alice.hlc.tick())
	var r1: Dictionary = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [op]})
	var r2: Dictionary = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [op]})
	eq(r1.r.results[0].status, "ok", "first push")
	eq(r2.r.results[0].status, "ok", "second push ok")
	eq(r2.r.results[0].get("dup"), true, "second push flagged dup")
	var seq_after := server.db.current_seq()
	await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [op]})
	eq(server.db.current_seq(), seq_after, "replay changes nothing")


## The server rejects what the client must not do; the rejected op simply
## disappears from the client's view.
func test_server_rejects_and_client_rolls_back() -> void:
	start_server()
	var alice := make_client("alice")
	var mallory := make_client("mallory")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(mallory, "mallory@example.com", "Mallory")
	var g := alice.ledger.create_group("Private", "USD")
	check(await settle(), "settled")

	var rejected := []
	mallory.sync.op_rejected.connect(func(op, reason): rejected.append(reason))
	# Mallory forges an expense into a group she is not in.
	var fake_member := alice.ledger.my_member_id(g.scope)
	var fin := SplitCalc.build_fin(500, "USD", [{"m": fake_member, "a": 500}], SplitCalc.equal_split([fake_member]))
	var forged := Schema.make_op(g.scope, "expense", Uuid7.generate(), {"fin": fin, "description": "steal", "date": Schema.today()}, mallory.hlc.tick())
	mallory.store.add_op(forged)
	check(not mallory.store.get_row(forged.id).is_empty(), "optimistically visible")
	mallory.sync.sync_now()
	check(await settle(), "settled after forgery")
	eq(rejected, ["forbidden"], "rejected as forbidden")
	check(mallory.store.get_row(forged.id).is_empty(), "rolled back on the client")
	check(server.db.get_entity(forged.id).is_empty(), "never stored on the server")

	# Tampered money: owed does not match the split.
	var bad := SplitCalc.build_fin(1000, "USD", [{"m": fake_member, "a": 1000}], SplitCalc.equal_split([fake_member]))
	bad.owed[0].a = 999
	var op := Schema.make_op(g.scope, "expense", Uuid7.generate(), {"fin": bad, "description": "x", "date": Schema.today()}, alice.hlc.tick())
	var r: Dictionary = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [op]})
	eq(r.r.results[0].reason, "fin:fin_not_canonical", "tampered fin rejected")
	# Members must name a real account; email invites are gone; the account
	# behind a member can't be swapped.
	var ghost := Schema.make_op(g.scope, "member", Uuid7.generate(), {"display_name": "ghost", "user_id": Uuid7.generate()}, alice.hlc.tick())
	var by_email := Schema.make_op(g.scope, "member", Uuid7.generate(), {"display_name": "m", "email": "m@example.com", "user_id": mallory.session.user_id()}, alice.hlc.tick())
	var swap := Schema.make_op(g.scope, "member", fake_member, {"user_id": mallory.session.user_id()}, alice.hlc.tick())
	var nameless := Schema.make_op(g.scope, "member", Uuid7.generate(), {"display_name": "x"}, alice.hlc.tick())
	r = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [ghost, by_email, swap, nameless]})
	var reasons := []
	for res in r.r.results:
		reasons.append(res.get("reason"))
	eq(reasons, ["unknown_user", "email_not_supported", "user_id_immutable", "unknown_user"], "member rules")
	# A client can't rename someone: the server puts their username back.
	var rename := Schema.make_op(g.scope, "member", fake_member, {"display_name": "Queen Alice"}, alice.hlc.tick())
	r = await alice.sync.rpc.request(Protocol.SYNC_PUSH, {"ops": [rename]})
	eq(str(Merge.value(server.db.get_entity(fake_member), "display_name")), "alice", "name stays the username")


## Google sign-in, with Google's token exchange replaced by a fake.
func test_google_sign_in_flow() -> void:
	start_server({"google_client_id": "test-client.apps.googleusercontent.com"})
	server.google.exchange = func(code: String, _verifier: String, _nonce: String, _redirect: String) -> Dictionary:
		if code == "bad":
			return {"error": "invalid_grant"}
		return {"sub": "google:sub-" + code, "email": code + "@example.com", "name": code.capitalize()}
	var dave := make_client("dave")
	var opened := []
	dave.open_url = func(u): opened.append(u)
	await frames(2)
	check(await wait_until(func(): return dave.sync.state == SyncEngine.State.ANON), "connected, signed out")
	var r: Dictionary = await dave.sign_in_with_google()
	check(r.ok, "start %s" % str(r))
	eq(opened.size(), 1, "browser opened once")
	var auth_url: String = opened[0]
	check(auth_url.begins_with(GoogleAuth.AUTH_URL), "google url")
	check(auth_url.contains("code_challenge_method=S256"), "PKCE")
	var q := HttpServer.parse_query(auth_url.substr(auth_url.find("?") + 1))
	eq(q.redirect_uri, "http://localhost:%d/auth/google/callback" % server.http_port(), "redirect uri")

	# The app gets closed while the user is in the browser (Android may do
	# that; a web page may reload). A fresh start picks the sign-in up again.
	apps.erase(dave)
	dave.queue_free()
	await frames(3)
	dave = make_client("dave")
	await frames(2)
	check(dave.sign_in_pending(), "pending sign-in restored after restart")

	# A second copy of the app sharing that storage (on a phone, the "Back to
	# Boogawise" link opens one in the browser tab) must not lock the first out.
	var pending_text := FileAccess.get_file_as_string(dave.session.base_dir.path_join(ClientApp.PENDING_LOGIN_FILE))
	check(pending_text != "", "pending sign-in saved")
	var copy_dir := run_dir.path_join("client_dave_copy")
	DirAccess.make_dir_recursive_absolute(copy_dir)
	var pf := FileAccess.open(copy_dir.path_join(ClientApp.PENDING_LOGIN_FILE), FileAccess.WRITE)
	pf.store_string(pending_text)
	pf.close()
	var dave_copy := make_client("dave_copy")
	await frames(2)
	check(dave_copy.sign_in_pending(), "the copy picked up the same sign-in")

	# A forged/unknown state is refused.
	var resp := await _http_get("/auth/google/callback?state=nope&code=dave")
	check(resp.body.contains("expired"), "unknown state refused")
	# Google redirects the browser back with a code.
	resp = await google_returns(q.state, dave._login.poll_token, "dave")
	eq(resp.code, 200, "callback http 200")
	check(resp.body.contains("dave@example.com"), "success page names the account")
	check(not resp.body.contains("Back to Boogawise"), "no back link when the app gave none")
	check(await wait_until(func(): return dave.is_signed_in(), 10.0), "restarted app picked up the session")
	check(not dave.sign_in_pending(), "pending sign-in cleared")
	check(await wait_until(func(): return dave_copy.is_signed_in(), 10.0), "the second copy is signed in too")
	check(dave_copy.session.refresh != "" and dave_copy.session.refresh != dave.session.refresh, "each copy has its own session")
	eq(dave_copy.session.user_id(), dave.session.user_id(), "same account")
	eq(dave.session.user.email, "dave@example.com")
	check(dave.needs_username(), "a new Google account picks a username first")
	check(await wait_until(func(): return dave.sync.state == SyncEngine.State.LIVE, 10.0), "syncing after google sign-in")
	# The code can't be replayed.
	resp = await _http_get("/auth/google/callback?state=%s&code=dave" % q.state.uri_encode())
	check(resp.body.contains("expired"), "state is single-use")
	var profile := dave.ledger.profile()
	eq(Merge.value(profile, "display_name"), "Dave", "profile created from google name")
	eq((await _http_get("/healthz")).body, "ok", "health check")

	# Web app: the result page links back to it, but only to safe places.
	var rpc: RpcClient = dave.sync.rpc
	var ok_start: Dictionary = await rpc.request(Protocol.AUTH_GOOGLE_START, {"return_url": "http://localhost:8060/"})
	resp = await google_returns(ok_start.r.login_id, ok_start.r.poll_token, "erin")
	check(resp.body.contains("href=\"http://localhost:8060/\""), "back link to the local web app")
	var evil: Dictionary = await rpc.request(Protocol.AUTH_GOOGLE_START, {"return_url": "https://evil.example/phish"})
	resp = await google_returns(evil.r.login_id, evil.r.poll_token, "frank")
	check(not resp.body.contains("evil.example"), "foreign return url dropped")
	# The site's old address (still served after a move to a new domain) counts as safe.
	server.config.old_public_urls = "https://old.example/, https://older.example"
	var old_site: Dictionary = await rpc.request(Protocol.AUTH_GOOGLE_START, {"return_url": "https://older.example/index.html"})
	resp = await google_returns(old_site.r.login_id, old_site.r.poll_token, "gina")
	check(resp.body.contains("href=\"https://older.example/index.html\""), "back link to the old address")
	var lookalike: Dictionary = await rpc.request(Protocol.AUTH_GOOGLE_START, {"return_url": "https://old.example.evil.example/"})
	resp = await google_returns(lookalike.r.login_id, lookalike.r.poll_token, "hank")
	check(not resp.body.contains("evil.example"), "a look-alike of the old address is dropped")


## Several copies of the app on one phone (browser tabs share storage): one
## starts a newer sign-in than the other; after Google finishes it, both copies
## are signed in, and a copy that was just sitting on the sign-in screen too.
func test_google_sign_in_copies_follow_each_other() -> void:
	start_server({"google_client_id": "test-client.apps.googleusercontent.com"})
	server.google.exchange = func(code: String, _v: String, _n: String, _r: String) -> Dictionary:
		return {"sub": "google:sub-" + code, "email": code + "@example.com", "name": code.capitalize()}
	var tab_a := make_client("tab_a")
	var tab_b := make_client("tab_b")
	var tab_c := make_client("tab_c")
	var urls := {}
	tab_a.open_url = func(u): urls["a"] = u
	tab_b.open_url = func(u): urls["b"] = u
	await frames(2)
	check(await wait_until(func(): return tab_a.sync.state == SyncEngine.State.ANON and tab_b.sync.state == SyncEngine.State.ANON \
		and tab_c.sync.state == SyncEngine.State.ANON), "all connected")
	check((await tab_a.sign_in_with_google()).ok, "tab a starts")
	await sleep_ms(1100)  # b's sign-in is a second newer
	check((await tab_b.sign_in_with_google()).ok, "tab b starts a newer one")
	# Shared storage: the newest saved sign-in (b's) is what every tab sees.
	var shared := FileAccess.get_file_as_string(tab_b.session.base_dir.path_join(ClientApp.PENDING_LOGIN_FILE))
	for tab in [tab_a, tab_c]:
		var f := FileAccess.open(tab.session.base_dir.path_join(ClientApp.PENDING_LOGIN_FILE), FileAccess.WRITE)
		f.store_string(shared)
		f.close()
	check(await wait_until(func(): return tab_c.sign_in_pending(), 5.0), "idle tab c picks up the sign-in in progress")
	# Google finishes b's sign-in (a's was abandoned in the browser).
	var url: String = urls["b"]
	var q := HttpServer.parse_query(url.substr(url.find("?") + 1))
	var resp := await google_returns(q.state, tab_b._login.poll_token, "gina")
	check(resp.body.contains("You're signed in"), "google finished")
	for tab in [tab_a, tab_b, tab_c]:
		check(await wait_until(func(): return tab.is_signed_in(), 10.0), "%s signed in" % tab.profile)
	eq(tab_a.session.user.email, "gina@example.com", "tab a followed b's sign-in")
	check(tab_a.session.refresh != tab_b.session.refresh and tab_b.session.refresh != tab_c.session.refresh, "a session each")


## Receipts: resumable chunked upload, then members-only download.
func test_receipt_blob_roundtrip() -> void:
	start_server()
	var alice := make_client("alice")
	var eve := make_client("eve")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(eve, "eve@example.com", "Eve")
	var small := Image.create(8, 6, false, Image.FORMAT_RGB8)
	var bytes := small.save_jpg_to_buffer()  # a real photo, padded to several chunks
	for i in 120_000:
		bytes.append((i * 7) % 256)
	var sha := Tokens.sha256(bytes).hex_encode()
	var rpc: RpcClient = alice.sync.rpc
	var b: Dictionary = await rpc.request(Protocol.BLOB_BEGIN, {"sha256": sha, "size": bytes.size(), "mime": "image/jpeg"})
	eq(b.r.have, 0, "fresh upload")
	var offset := 0
	while offset < bytes.size():
		var piece := bytes.slice(offset, offset + Protocol.BLOB_CHUNK_BYTES)
		var c: Dictionary = await rpc.request(Protocol.BLOB_CHUNK, {"sha256": sha, "offset": offset, "data": Marshalls.raw_to_base64(piece)})
		check(c.ok, "chunk at %d: %s" % [offset, str(c)])
		offset = c.r.have
		if offset == Protocol.BLOB_CHUNK_BYTES:
			# Simulate an interrupted upload: begin again and resume.
			var again: Dictionary = await rpc.request(Protocol.BLOB_BEGIN, {"sha256": sha, "size": bytes.size(), "mime": "image/jpeg"})
			eq(again.r.have, Protocol.BLOB_CHUNK_BYTES, "resume offset")
	var fin: Dictionary = await rpc.request(Protocol.BLOB_END, {"sha256": sha})
	eq(fin.r.get("complete"), true, "upload complete")

	var g := alice.ledger.create_group("Receipts", "USD")
	var e := alice.ledger.add_expense(g.scope, {"description": "Lunch", "amount": 1500,
		"receipt": {"sha256": sha, "mime": "image/jpeg", "size": bytes.size(), "w": 800, "h": 600}})
	check(e.ok, "expense with receipt %s" % str(e))
	check(await settle(), "settled")
	var got := PackedByteArray()
	var eof := false
	while not eof:
		var part: Dictionary = await rpc.request(Protocol.BLOB_GET, {"sha256": sha, "offset": got.size()})
		check(part.ok, "download %s" % str(part))
		if not part.ok:
			break
		got.append_array(Marshalls.base64_to_raw(part.r.data))
		eof = part.r.eof
	eq(got.size(), bytes.size(), "downloaded size")
	check(got == bytes, "downloaded bytes match")
	var denied: Dictionary = await eve.sync.rpc.request(Protocol.BLOB_GET, {"sha256": sha, "offset": 0})
	eq(denied.e.get("code"), "forbidden", "non-members cannot download")


## A photo attached while offline uploads after reconnecting; another member
## downloads the same bytes.
func test_receipt_photo_offline_queue() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Receipts", "EUR", [person(bob)])
	check(await settle(), "group synced")

	alice.sync.set_enabled(false)
	var img := Image.create(3000, 2000, false, Image.FORMAT_RGB8)
	img.fill(Color(0.9, 0.85, 0.7))
	img.fill_rect(Rect2i(200, 200, 1200, 300), Color.BLACK)
	var r := alice.add_receipt_photo(img.save_png_to_buffer())
	check(r.ok, "photo prepared %s" % str(r.get("error", "")))
	eq(r.receipt.mime, "image/jpeg")
	eq(maxi(r.receipt.w, r.receipt.h), Receipts.MAX_SIDE, "resized to max side")
	var e := alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 24000, "receipt": r.receipt})
	check(e.ok, "expense with receipt")
	eq(alice.blobs.pending_count(), 1, "upload queued while offline")

	# The queue survives a restart of the queue (persisted to disk).
	var again := BlobQueue.new()
	tree.root.add_child(again)
	again.setup(alice.blobs.dir, null)
	eq(again.pending_count(), 1, "pending upload persisted")
	again.queue_free()

	alice.sync.set_enabled(true)
	check(await settle(), "synced after reconnect")
	check(await wait_until(func(): return alice.blobs.pending_count() == 0, 10.0), "uploaded")
	eq(int(server.db.get_blob(r.receipt.sha256).get("complete", 0)), 1, "server has the photo")
	var got: PackedByteArray = await bob.blobs.fetch(r.receipt.sha256)
	eq(Receipts.sha256_hex(got), r.receipt.sha256, "bob downloads identical bytes")
	check(bob.blobs.has_local(r.receipt.sha256), "cached for offline viewing")
	check(Receipts.texture(got) != null, "decodes as an image")


## In the app: tapping an expense's receipt shows it full screen, zoomable,
## with the mascot out of the way until Back. (Also from the edit screen.)
func test_receipt_opens_full_screen() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Receipts", "EUR")
	var img := Image.create(1200, 1600, false, Image.FORMAT_RGB8)
	img.fill(Color(0.9, 0.85, 0.7))
	var r := alice.add_receipt_photo(img.save_png_to_buffer())
	var e := alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 24000, "receipt": r.receipt})
	check(e.ok, "expense with receipt")
	var ui: Control = load("res://client/ui/app_ui.gd").new()
	ui.app = alice
	tree.root.add_child(ui)
	await frames(3)
	ui.push(ExpenseScreen.make(e.id))
	await frames(3)
	check(ui.current() is ExpenseScreen, "still on the expense once the server has it")
	var photo: Button = _find(ui.current(), func(n: Node): return n is Button and n.has_meta("picture"))
	check(photo != null, "the receipt is a button")
	if photo == null:
		ui.free()
		return
	var pic: TextureRect = photo.get_meta("picture")
	check(await wait_until(func(): return pic.texture != null, 5.0), "the photo shows")
	photo.pressed.emit()
	var viewer := ui.current() as ImageViewerScreen
	check(viewer != null, "opened full screen")
	if viewer:
		check(await wait_until(func(): return viewer.view.texture != null, 5.0), "the photo loads")
		eq(viewer.view.texture.get_size(), Vector2(1200, 1600), "full size")
		check(not viewer._spinner.visible and not (photo.get_meta("spinner") as Spinner).visible, "no loading circle any more")
		var shown := viewer.view.texture.get_image()
		check(shown == null or shown.has_mipmaps(), "with mipmaps, for zooming out")
		await frames(2)
		check(viewer.view.size.y > 300.0, "fills the screen: %s" % viewer.view.size)
		viewer.view.zoom_by(3.0)
		eq(viewer.view.zoom, 3.0, "zooms")
		if ui._mascot:
			check(ui._mascot.is_ducked(), "the mascot steps aside")
	ui.pop()  # (Back)
	check(ui.current() is ExpenseScreen, "back on the expense")
	if ui._mascot:
		check(not ui._mascot.is_ducked(), "the mascot is back")
	# The edit screen's photo opens it too, and the edit stays as it was.
	ui.push(ExpenseEditScreen.make(g.scope, e.id))
	await frames(3)
	var edit_photo: Button = _find(ui.current(), func(n: Node): return n is Button and n.has_meta("picture"))
	check(edit_photo != null, "the edit screen's photo is a button")
	if edit_photo:
		var edit_pic: TextureRect = edit_photo.get_meta("picture")
		check(await wait_until(func(): return edit_pic.texture != null, 5.0), "shown there")
		var editing: Screen = ui.current()
		edit_photo.pressed.emit()
		check(ui.current() is ImageViewerScreen, "opens full screen")
		ui.pop()
		check(ui.current() == editing, "back to the same edit screen")
	ui.free()


## While a photo is on its way a circle goes round in its place, here and full
## screen, and it stops when there turns out to be no photo.
func test_photo_loading_circle() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Receipts", "EUR")
	var receipt := {"sha256": "ab".repeat(32), "mime": "image/jpeg", "size": 1000, "w": 40, "h": 30}
	var e := alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 24000, "receipt": receipt})
	check(e.ok, "a receipt whose photo nobody has uploaded: %s" % str(e.get("error", "")))
	check(await settle(), "synced")
	var ui := _ui(alice)
	await frames(3)
	for screen in [ExpenseScreen.make(e.id), ExpenseEditScreen.make(g.scope, e.id), ImageViewerScreen.make(receipt.sha256)]:
		ui.push(screen)
		var circle: Spinner = _find(ui.current(), func(n: Node): return n is Spinner)
		var where: String = screen.get_script().get_global_name()
		check(circle != null and circle.visible, where + ": going round while it loads")
		if circle:
			check(await wait_until(func(): return not circle.visible, 5.0), where + ": stops when there's no photo")
			check(_find(ui.current(), func(n: Node): return n is Label and n.text.begins_with("The photo isn't available yet")) != null, where + ": and says why")
		ui.pop()
		await frames(1)
	ui.free()


## Turning a receipt photo. In the viewer: kept (one change, when it closes)
## for whoever added the expense, then shown turned everywhere and told in
## the activity; anyone else turns it just to look. On the edit screen: turned
## before saving, a new expense too.
func test_receipt_turns_are_kept() -> void:
	start_server()
	var alice := make_client("alice")
	var bob := make_client("bob")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	await sign_in(bob, "bob@example.com", "Bob")
	var g := alice.ledger.create_group("Receipts", "EUR", [person(bob)])
	var img := Image.create(1200, 1600, false, Image.FORMAT_RGB8)
	img.fill(Color(0.9, 0.85, 0.7))
	var png := img.save_png_to_buffer()
	var r := alice.add_receipt_photo(png)
	var e := alice.ledger.add_expense(g.scope, {"description": "Hotel", "amount": 24000, "receipt": r.receipt})
	check(e.ok, "expense with receipt")
	check(await settle(), "synced")
	check(await wait_until(func(): return alice.blobs.pending_count() == 0, 10.0), "photo uploaded")
	var turns_at := func(app: ClientApp) -> int: return Receipts.turns_of(Merge.value(app.store.get_row(e.id), "receipt"))

	# Alice added it: she turns it in the viewer, and it stays turned.
	var ui := _ui(alice)
	await frames(3)
	ui.push(ExpenseScreen.make(e.id))
	await frames(3)
	var viewer := await _open_receipt(ui)
	check(viewer != null and viewer.on_turned.is_valid(), "alice's turn is kept")
	if viewer:
		var turn: Button = _find(viewer, func(n: Node): return n is Button and n.name == "Turn")
		turn.pressed.emit()
		eq(viewer.view.turns, 1, "a quarter turn")
		check(await wait_until(func(): return not viewer.view.is_animating(), 2.0), "turned")
		var shown := viewer.view.picture_rect()
		check(shown.size.x > shown.size.y, "now wider than tall: %s" % shown)
		eq(turns_at.call(alice), 0, "nothing saved while it's open")
	ui.pop()
	eq(turns_at.call(alice), 1, "kept when it closes")
	eq(alice.pending_count(), 1, "one change")
	var thumb := await _receipt_thumb(ui)
	eq(thumb.get_size() if thumb else Vector2.ZERO, Vector2(1600, 1200), "the expense shows it turned")
	ui.free()
	check(await settle(), "synced")
	eq(Receipts.turns_of(Merge.value(server.db.get_entity(e.id), "receipt")), 1, "the server has it")
	eq(turns_at.call(bob), 1, "and bob")
	var lines := bob.ledger.activity(g.scope).map(func(a): return ActivityScreen.describe(bob.ledger, g.scope, a))
	check(lines.has("alice edited \"Hotel\": receipt photo turned."), "told in the activity: %s" % "\n  ".join(lines))

	# Bob didn't add it: he can turn it to look, but it isn't saved.
	ui = _ui(bob)
	await frames(3)
	ui.push(ExpenseScreen.make(e.id))
	await frames(3)
	viewer = await _open_receipt(ui)
	check(viewer != null and not viewer.on_turned.is_valid(), "bob's turn is just to look")
	if viewer:
		check(viewer.only_for_now.contains("alice"), "he's told who can: %s" % viewer.only_for_now)
		eq(viewer.view.turns, 1, "he sees it the way alice turned it")
		viewer.view.turn_by(1)
		check(viewer._hint.visible and viewer._hint_text.text == viewer.only_for_now, "and told so when he turns it")
	ui.pop()
	eq(turns_at.call(bob), 1, "bob's turn isn't saved")
	eq(bob.pending_count(), 0, "nothing to sync")
	ui.free()

	# The edit screen turns it before saving (and its viewer hands turns back).
	ui = _ui(alice)
	await frames(3)
	ui.push(ExpenseEditScreen.make(g.scope, e.id))
	await frames(3)
	var editing := ui.current() as ExpenseEditScreen
	thumb = await _receipt_thumb(ui)
	eq(thumb.get_size() if thumb else Vector2.ZERO, Vector2(1600, 1200), "shown turned there too")
	var turn_photo: Button = _find(editing, func(n: Node): return n is Button and n.name == "TurnPhoto")
	turn_photo.pressed.emit()
	eq(Receipts.turns_of(editing._receipt), 2, "turned on the edit screen")
	eq((editing._thumb.get_meta("picture").texture as Texture2D).get_size(), Vector2(1200, 1600), "upside down now: tall again")
	eq(turns_at.call(alice), 1, "not saved yet")
	viewer = await _open_receipt(ui)
	if viewer:
		eq(viewer.view.turns, 2, "the viewer shows it the same way")
		viewer.view.turn_by(1)
	ui.pop()
	check(ui.current() == editing, "back on the edit screen")
	eq(Receipts.turns_of(editing._receipt), 3, "the viewer's turn came back")
	eq(turns_at.call(alice), 1, "still not saved")
	_button(editing, "Save").pressed.emit()
	await frames(2)
	eq(turns_at.call(alice), 3, "saved with the expense")
	# A new expense: attach, turn, save.
	ui.push(ExpenseEditScreen.make(g.scope))
	await frames(3)
	var adding := ui.current() as ExpenseEditScreen
	adding._on_photo(png)
	check(await wait_until(func(): return adding._thumb != null and adding._thumb.get_meta("picture").texture != null, 5.0), "attached")
	_find(adding, func(n: Node): return n is Button and n.name == "TurnPhoto").pressed.emit()
	adding._desc.text = "Taxi"
	adding._amount.text = "12.00"
	_button(adding, "Save").pressed.emit()
	await frames(2)
	var taxi := alice.ledger.expenses(g.scope).filter(func(x): return Merge.value(x, "description") == "Taxi")
	eq(taxi.size(), 1, "added")
	if taxi.size() == 1:
		eq(Receipts.turns_of(Merge.value(taxi[0], "receipt")), 1, "with its photo turned")
	ui.free()
	check(await settle(), "synced")
	eq(Receipts.turns_of(Merge.value(server.db.get_entity(e.id), "receipt")), 3, "the server has the edit's turn")


## Changing the theme recolours the open screens where they are (no jump back
## to the start), and people can keep up to 5 themes of their own, each colour
## picked by hand.
func test_themes() -> void:
	var real_file := Themes.file
	Themes.file = "user://test_themes.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Themes.file))
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var ui := _ui(alice)
	await frames(3)
	eq(ui.theme_choice(), "system", "new here: the same as the device")
	var device := {"dark": false}
	ui._system_dark_probe = func() -> bool: return device.dark
	for dark in [true, false, true]:
		device.dark = dark
		ui._next_system_check_ms = 0
		await frames(2)
		eq(UiKit.BG, Color((UiKit.DARK if dark else UiKit.LIGHT).BG), "a dark device: dark, a light one: light")
	check(not FileAccess.file_exists(Themes.file), "nothing picked for them")
	var home: Screen = ui.current()
	ui.push(AccountScreen.new())
	var account: Screen = ui.current()
	_find(account, func(n: Node): return n is Button and n.name == "Theme").pressed.emit()
	var themes := ui.current() as ThemesScreen
	check(themes != null, "Account > Theme")

	# Light: the same screens, where they were, in the new colours.
	_card_with(themes, "Light").pressed.emit()
	await frames(2)
	eq(ui.theme_choice(), "light")
	eq(UiKit.BG, Color(UiKit.LIGHT.BG), "light colours")
	eq(ui._bg.color, UiKit.BG)
	check(ui._stack == [home, account, themes], "still Home > Account > Theme")
	check(_text_in(_card_with(themes, "Light"), "In use"), "the list shows it in use")
	check(_text_in(account, "Light"), "and so does Account")
	var card_style := (_card_with(themes, "Dark").get_theme_stylebox("normal") as StyleBoxFlat)
	eq(card_style.bg_color, UiKit.CARD, "rebuilt in light")

	# A theme of her own.
	_button(themes, "Make a new theme").pressed.emit()
	var maker := ui.current() as ThemeEditScreen
	check(maker != null, "the theme maker")
	eq(_count(maker, func(n: Node): return n is Button and str(n.name).begins_with("Colour_")), UiKit.COLOR_INFO.size(), "a colour for everything")
	eq(UiKit.COLOR_INFO.size(), UiKit.DARK.size(), "every palette colour is listed")
	var name_edit: LineEdit = _find(maker, func(n: Node): return n is LineEdit)
	name_edit.text = "Forest"
	await frames(1)
	eq(maker._name_text, "Forest", "named")
	maker.set_colour("ACCENT", Color("#2e7d32"))
	maker.set_colour("ON_ACCENT", Color.BLACK)
	_find(maker, func(n: Node): return n is Button and n.name == "Colour_TEXT").pressed.emit()
	check(maker._picker_popup != null and maker._picker_popup.visible, "a colour picker opens")
	var picker: ColorPicker = _find(maker._picker_popup, func(n: Node): return n is ColorPicker)
	eq(picker.color, UiKit.TEXT, "at the colour it has")
	picker.color_changed.emit(Color("#102030"))
	eq(maker._colors.TEXT, Color("#102030"), "picking changes it")
	maker._picker_popup.hide()
	await frames(2)
	check(_find(maker, func(n: Node): return n is Label and n.text == "Boogawise" and n.get_theme_color("font_color") == Color.BLACK) != null, "the preview follows")
	_button(maker, "Save and use").pressed.emit()
	await frames(3)
	var mine := Themes.custom()
	eq(mine.size(), 1, "kept")
	if mine.size() == 1:
		eq(mine[0].name, "Forest")
		eq(ui.theme_choice(), "custom:" + mine[0].id, "and used")
	check(ui.current() == themes and ui._stack.size() == 3, "back on the list")
	eq(UiKit.ACCENT, Color("#2e7d32"), "its accent")
	eq(UiKit.TEXT, Color("#102030"), "its text")
	eq(UiKit.BG, Color(UiKit.LIGHT.BG), "the rest as it started (light)")
	eq(ui._title.get_theme_color("font_color"), Color.BLACK, "the top bar's writing")
	check(_text_in(_card_with(themes, "Forest"), "In use"), "in use on the list")

	# Five at most.
	for i in 4:
		check(Themes.save({"name": "T%d" % i, "colors": {"BG": "#000000"}}).ok, "theme %d" % (i + 2))
	eq(Themes.save({"name": "Sixth", "colors": {}}).get("error"), "too_many", "no sixth")
	eq(Themes.save({"name": "  ", "colors": {}}).get("error"), "no_name", "a name is needed")
	themes.restyle()
	check(_button(themes, "Make a new theme").disabled, "the list says so too")
	# A theme from before a colour existed gets it from dark or light.
	var t0: Dictionary = Themes.custom()[1]
	var p := Themes.palette("custom:" + t0.id, false)
	eq(p.BG, Color.BLACK)
	eq(p.ON_ACCENT, Color(UiKit.DARK.ON_ACCENT), "missing colours from dark (its background is dark)")
	eq(p.size(), UiKit.DARK.size(), "every colour")

	# Edit hers, then delete it while it's in use: back to the default.
	_button(themes, "Edit").pressed.emit()
	var editor := ui.current() as ThemeEditScreen
	check(editor != null and editor.theme_id == mine[0].id, "editing Forest")
	if editor:
		eq(editor._name_text, "Forest")
		eq(editor._colors.ACCENT, Color("#2e7d32"), "with its colours")
		_button(editor, "Delete theme").pressed.emit()
		var ask: ConfirmationDialog = _find(editor, func(n: Node): return n is ConfirmationDialog)
		ask.confirmed.emit()
		await frames(3)
	eq(Themes.custom().size(), 4, "deleted")
	eq(ui.theme_choice(), "system", "back to the device's (dark here)")
	eq(UiKit.BG, Color(UiKit.DARK.BG))
	check(ui.current() == themes, "on the list")
	check(not _button(themes, "Make a new theme").disabled, "room for another")
	ui.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Themes.file))
	Themes.file = real_file
	UiKit.set_dark(true)


## "Same as this device" follows the device while the app is open, but never
## empties a form that's being filled in.
func test_theme_follows_device() -> void:
	var real_file := Themes.file
	Themes.file = "user://test_themes.cfg"
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Themes.file))
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var ui := _ui(alice)
	var device := {"dark": false}
	ui._system_dark_probe = func() -> bool: return device.dark
	await frames(2)
	ui.set_theme_choice("system")
	eq(UiKit.BG, Color(UiKit.LIGHT.BG), "light like the device")
	device.dark = true
	ui._next_system_check_ms = 0
	await frames(2)
	eq(UiKit.BG, Color(UiKit.DARK.BG), "the device went dark: so does the app")
	ui.push(NewGroupScreen.new())
	device.dark = false
	ui._next_system_check_ms = 0
	await frames(2)
	eq(UiKit.BG, Color(UiKit.DARK.BG), "not while a form is open")
	ui.pop()
	ui._next_system_check_ms = 0
	await frames(2)
	eq(UiKit.BG, Color(UiKit.LIGHT.BG), "once it's closed")
	ui.set_theme_choice("dark")
	ui._next_system_check_ms = 0
	await frames(2)
	eq(UiKit.BG, Color(UiKit.DARK.BG), "a picked theme stays")
	ui.free()
	DirAccess.remove_absolute(ProjectSettings.globalize_path(Themes.file))
	Themes.file = real_file
	UiKit.set_dark(true)


## Browser tabs offer to install the app each time it's opened, until it is.
func test_install_banner() -> void:
	start_server()
	var alice := make_client("alice")
	var ui := _ui(alice)
	await frames(2)
	check(not ui._install_box.visible, "nothing outside a browser")
	var how := {"v": "prompt"}
	ui._install_probe = func() -> String: return how.v
	ui._next_install_check_ms = 0
	await frames(2)
	check(ui._install_box.visible, "offered")
	check(_button(ui._install_box, "Install") != null, "with a button where the browser can ask")
	how.v = "ios"
	ui._next_install_check_ms = 0
	await frames(2)
	check(_button(ui._install_box, "Install") == null, "iPhone: explained instead")
	ui.apply_theme()
	check(ui._install_box.visible, "still there after a theme change")
	how.v = ""
	ui._next_install_check_ms = 0
	await frames(2)
	check(not ui._install_box.visible, "gone once installed")
	how.v = "prompt"
	ui._next_install_check_ms = 0
	await frames(2)
	_button(ui._install_box, "Not now").pressed.emit()
	await frames(2)
	check(not ui._install_box.visible, "put off until the app is opened again")
	ui.free()


## A new version of the web app reloads the page: never while that would lose
## something.
func test_updates_wait_for_forms() -> void:
	start_server()
	var alice := make_client("alice")
	var ui := _ui(alice)
	await frames(2)
	check(not ui.is_busy(), "sign-in page: free")
	ui.push(PasswordScreen.make(PasswordScreen.NEW))
	check(ui.is_busy(), "a code may be on its way")
	ui.pop()
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Trip", "EUR")
	check(alice.ledger.add_expense(g.scope, {"description": "Taxi", "amount": 900}).ok, "expense")
	check(ui.is_busy(), "until it's sent")
	check(await settle(), "synced")
	check(not ui.is_busy(), "home: free")
	for form in [NewGroupScreen.new(), InviteScreen.make(g.scope), ExpenseEditScreen.make(g.scope), SettleScreen.make(g.scope)]:
		ui.push(form)
		await frames(2)
		check(ui.is_busy(), "%s is a form" % form.get_script().get_global_name())
		ui.pop()
		await frames(2)
		check(not ui.is_busy(), "closed again")
	# Screens with a field on them only count once something was typed.
	ui.push(GroupScreen.make(g.scope))
	ui.push(ExpenseScreen.make(alice.ledger.expenses(g.scope)[0].id))
	ui.push(AccountScreen.new())
	await frames(2)
	check(not ui.is_busy(), "just looking (a username that's filled in isn't typing)")
	ui.pop()
	await frames(2)
	var s: ExpenseScreen = ui.current()
	s._comment.text = "Thanks"
	check(ui.is_busy(), "a comment")
	ui.push(AccountScreen.new())
	check(ui.is_busy(), "also under another screen")
	ui.pop()
	s._comment.text = ""
	check(not ui.is_busy(), "sent or emptied")
	s.alert("Hello", "there")
	check(ui.is_busy(), "a question is open")
	ui.pop()
	await frames(2)
	# A change that can't get through doesn't hold updates up for good.
	alice.ledger.create_group("Stuck", "EUR")
	check(ui.is_busy(), "being sent")
	ui._unsynced_since_ms -= ui.SYNC_PATIENCE_MS
	check(alice.pending_count() == 0 or not ui.is_busy(), "long enough")
	ui.free()


## Account > Reinstall: the browser's own prompt when there is one, steps for
## this device otherwise, and it follows along when that changes.
func test_reinstall_screen() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var ui := _ui(alice)
	await frames(2)
	var now := {"how": "prompt", "where": "tab:desktop"}
	ui._install_probe = func() -> String: return now.how
	ui._where_probe = func() -> String: return now.where
	ui.push(ReinstallScreen.new())
	await frames(2)
	var s: ReinstallScreen = ui.current()
	check(_button(s, "Install") != null and _button(s, "Repair the app") != null, "both")
	ui._next_install_check_ms = 0
	await frames(2)
	check(not ui._install_box.visible, "no second Install button in the banner")
	check(s.body.get_combined_minimum_size().x <= 328, "fits a 360 wide phone")
	now.how = ""
	now.where = "done:desktop"
	s._next_check_ms = 0
	await frames(2)
	check(_button(s, "Install") == null and _find(s, func(n: Node): return n is Label and n.text.begins_with("Boogawise is installed")) != null, "installed from here")
	now.where = "app:android"
	alice.sync.set_enabled(false)
	check(alice.ledger.create_group("Not synced", "EUR").ok, "something unsynced")
	s._next_check_ms = 0
	await frames(2)
	check(_find(s, func(n: Node): return n is Label and n.text.begins_with("Wait before removing")) != null, "warns about unsynced changes")
	check(_find(s, func(n: Node): return n is Label and n.text.begins_with("1. Hold the Boogawise icon")) != null, "and says how")
	ui.free()


## A long description is cut off in the top bar, so the expense shows it whole.
func test_expense_shows_its_whole_description() -> void:
	start_server()
	var alice := make_client("alice")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")
	var g := alice.ledger.create_group("Trip", "EUR")
	var text := "Groceries for the whole weekend, plus charcoal and the big parasol"
	check(alice.ledger.add_expense(g.scope, {"description": text, "amount": 8450}).ok, "expense")
	var ui := _ui(alice)
	await frames(3)
	ui.push(ExpenseScreen.make(alice.ledger.expenses(g.scope)[0].id))
	await frames(3)
	var shown: Label = _find(ui.current(), func(n: Node): return n is Label and n.text == text)
	check(shown != null, "on the page itself")
	if shown:
		check(shown.autowrap_mode != TextServer.AUTOWRAP_OFF and shown.text_overrun_behavior == TextServer.OVERRUN_NO_TRIMMING, "wrapped, never cut off")
	eq(ui._title.text, text, "and in the top bar")
	ui.free()


func _ui(app: ClientApp) -> Control:
	var ui: Control = load("res://client/ui/app_ui.gd").new()
	ui.app = app
	tree.root.add_child(ui)
	return ui


## Taps the current screen's receipt photo (once it shows); returns the viewer
## with the photo loaded, or null.
func _open_receipt(ui: Control) -> ImageViewerScreen:
	var photo: Button = _find(ui.current(), func(n: Node): return n is Button and n.has_meta("picture"))
	check(photo != null, "a photo to tap")
	if photo == null:
		return null
	var pic: TextureRect = photo.get_meta("picture")
	check(await wait_until(func(): return pic.texture != null, 5.0), "the photo shows")
	photo.pressed.emit()
	var viewer := ui.current() as ImageViewerScreen
	check(viewer != null, "opened full screen")
	if viewer:
		check(await wait_until(func(): return viewer.view.texture != null, 5.0), "loaded")
	return viewer


## The current screen's receipt picture, once it shows (its texture), or null.
func _receipt_thumb(ui: Control) -> Texture2D:
	var got: Array = [null]
	await wait_until(func():
		var photo: Node = _find(ui.current(), func(n: Node): return n is Button and n.has_meta("picture"))
		got[0] = (photo.get_meta("picture") as TextureRect).texture if photo else null
		return got[0] != null, 5.0)
	return got[0]


func _find(n: Node, pred: Callable) -> Node:
	if pred.call(n):
		return n
	for ch in n.get_children():
		var hit := _find(ch, pred)
		if hit:
			return hit
	return null


func _count(n: Node, pred: Callable) -> int:
	var k := 1 if pred.call(n) else 0
	for ch in n.get_children():
		k += _count(ch, pred)
	return k


func _button(root: Node, text: String) -> Button:
	return _find(root, func(n: Node): return n is Button and n.text == text)


## The (card) button with a label saying `text`.
func _card_with(root: Node, text: String) -> Button:
	return _find(root, func(n: Node): return n is Button and n.text == "" and _text_in(n, text))


func _text_in(root: Node, text: String) -> bool:
	return root != null and _find(root, func(n: Node): return n is Label and n.text == text) != null


## Abuse limits: request rate, idle unauthenticated sockets, photo quota,
## group size.
func test_server_limits() -> void:
	start_server({"rate_per_s": 5.0, "rate_burst": 10.0, "unauthed_timeout_s": 1,
		"blob_quota_bytes": 100_000, "max_group_members": 3})
	var alice := make_client("alice")
	var idle := make_client("idle")
	await frames(2)
	await sign_in(alice, "alice@example.com", "Alice")

	# Rate limit: a burst of 30 requests, only ~10 get through.
	var results := []
	for i in 30:
		_hello_into(alice.sync.rpc, results)
	check(await wait_until(func(): return results.size() == 30, 10.0), "all answered")
	var limited := results.filter(func(r): return not r.ok and r.e.get("code") == "rate_limited").size()
	check(limited >= 15, "most of the burst was rate limited (%d)" % limited)
	await sleep_ms(2500)  # refill

	# Sockets that never sign in are closed by the server.
	check(await wait_until(func(): return idle.sync.state == SyncEngine.State.ANON, 5.0), "idle client connected")
	var closed := [false]
	idle.sync.rpc.closed.connect(func(_c, _r): closed[0] = true)
	check(await wait_until(func(): return closed[0], 5.0), "unauthenticated socket closed after timeout")

	# Photo quota.
	var rpc: RpcClient = alice.sync.rpc
	var a: Dictionary = await rpc.request(Protocol.BLOB_BEGIN, {"sha256": "a".repeat(64), "size": 60_000, "mime": "image/jpeg"})
	check(a.ok, "first upload within quota")
	var b: Dictionary = await rpc.request(Protocol.BLOB_BEGIN, {"sha256": "b".repeat(64), "size": 60_000, "mime": "image/jpeg"})
	eq(b.e.get("code"), "quota_exceeded", "second upload over quota")

	# Group size: you + 3 others, limit 3 -> the last one is refused by the server.
	var rejected := []
	alice.sync.op_rejected.connect(func(op, reason): rejected.append(reason))
	var g := alice.ledger.create_group("Big", "USD", [make_user("b_one"), make_user("c_two"), make_user("d_three")])
	check(g.ok, "group created locally")
	check(await settle([alice]), "settled")
	eq(rejected, ["group_full"], "4th member refused")
	eq(alice.ledger.members(g.scope).size(), 3, "rolled back to 3 members on the client")


func _hello_into(rpc: RpcClient, out: Array) -> void:
	out.append(await rpc.request(Protocol.HELLO, {"proto": Protocol.VERSION, "device_id": "x"}))


func _http_get(path: String) -> Dictionary:
	var req := HTTPRequest.new()
	tree.root.add_child(req)
	req.request("http://127.0.0.1:%d%s" % [server.http_port(), path])
	var res: Array = await req.request_completed
	req.queue_free()
	return {"code": res[1], "body": (res[3] as PackedByteArray).get_string_from_utf8()}

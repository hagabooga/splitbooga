class_name Invites
extends RefCounted
## Inviting someone to a group by email.
##
## The person becomes a member right away, under the name the inviter types
## and without an account, so expenses can already be split with them. The
## email's link holds a secret token; whoever opens it (signed in with any
## Google account) can take that member's place, once. An account that has the
## invited address, as confirmed by Google, is offered the same in the app.
##
## Nobody joins without saying yes, and the inviter isn't told whether an
## address has an account. The address itself is only kept in `invites`, until
## the person joins or declines, or the invite runs out.

const TTL_S := 14 * 86400
const DAY_S := 86400
const PER_ADDRESS_PER_DAY := 3      # one person, however many groups
const PER_GROUP_ADDRESS_PER_DAY := 1

var db: ServerDB
var sync: SyncService
var mailer: Mailer
var per_user_per_day := 10
var emails_per_day := 90            # of any kind (Resend's free plan: 100)
var per_day := 60                   # everyone together; the rest of the day's emails are for sign-in codes


func _init(p_db: ServerDB, p_sync: SyncService, p_mailer: Mailer) -> void:
	db = p_db
	sync = p_sync
	mailer = p_mailer


## Prepares an invite by `uid`. p: {"scope", "email"} plus "name" for someone
## new, or "member_id" to invite a member who hasn't joined again (the earlier
## link stops working). Returns {"invite": what Mailer.send_invite() takes,
## "member_id", "log_id"}, or {"error": code}.
func create(uid: String, p: Dictionary) -> Dictionary:
	if not mailer.configured():
		return {"error": "email_not_configured"}
	var scope := str(p.get("scope", ""))
	if not Schema.is_valid_scope(scope) or Schema.scope_kind(scope) != "g" or not db.is_active_member(scope, uid):
		return {"error": "forbidden"}
	var group := db.get_entity(Schema.scope_id(scope))
	if group.is_empty() or Merge.value(group, "deleted"):
		return {"error": "unknown_scope"}
	var me := db.user_by_id(uid)
	if not (me.get("username") is String):
		return {"error": "bad_username"}
	var email := Mailer.sendable(p.get("email"))
	if email == "":
		return {"error": "bad_email"}
	var address := mailer.address_id(email)
	if address == mailer.address_id(str(me["email"])):
		return {"error": "already_in_group"}

	var member_id := ""
	var name := ""
	if p.has("member_id"):
		member_id = str(p.member_id)
		var m := db.get_entity(member_id)
		if m.is_empty() or m.type != "member" or m.scope != scope or Merge.value(m, "removed"):
			return {"error": "unknown_member"}
		if Merge.value(m, "user_id") != null:
			return {"error": "already_in_group"}
	else:
		name = ServerRoot.one_line(str(p.get("name", ""))).strip_edges()
		if Schema.validate_field("member", "display_name", name) != "":
			return {"error": "name:bad"}
		if sync.is_full(scope):
			return {"error": "group_full"}
	for inv in db.invites_in(scope):
		if mailer.address_id(str(inv["email"])) == address and str(inv["member_id"]) != member_id and is_open(inv):
			return {"error": "already_invited"}

	if db.is_email_stopped(address):
		return {"error": "email_stopped"}
	var since := _now() - DAY_S
	if db.emails_sent("invite", since, "", address, scope) >= PER_GROUP_ADDRESS_PER_DAY or db.emails_sent("invite", since, "", address) >= PER_ADDRESS_PER_DAY:
		return {"error": "invited_recently"}
	if db.emails_sent("invite", since, uid) >= per_user_per_day:
		return {"error": "invite_limit"}
	if db.emails_sent("invite", since) >= per_day or db.emails_sent("", since) >= emails_per_day:
		return {"error": "invite_limit_all"}

	var token := Tokens.random_token()
	var expires := _now() + TTL_S
	db.begin()
	if member_id == "":
		member_id = Uuid7.generate()
		sync.server_write(scope, "member", member_id, {"display_name": name, "user_id": null, "role": "member", "removed": false}, uid)
	db.put_invite(member_id, scope, Tokens.sha256_hex(token), email, uid, expires)
	var log_id := db.log_email("invite", uid, address, scope)
	if not db.commit():
		db.rollback()
		sync.take_touched()
		sync.take_notifications()
		return {"error": "server_error"}
	return {"member_id": member_id, "log_id": log_id, "invite": {
		"email": email, "by": str(me["username"]), "group": str(Merge.value(group, "name")), "token": token, "expires_at": expires}}


## The invites waiting for this account: those sent to its address, plus the
## one it has the link of. {"invites": [{"member_id", "group", "by", "name"}],
## "token": "" (none given) | "ok" | "gone" | "already_in_group"}.
func list_for(uid: String, token: Variant) -> Dictionary:
	var out := []
	var state := ""
	var by_link := _by_token(token)
	if token is String and token != "":
		state = "gone" if by_link.is_empty() else ("already_in_group" if db.is_active_member(str(by_link["scope"]), uid) else "ok")
	if state == "ok":
		out.append(_describe(by_link))
	for inv in db.invites_to(str(db.user_by_id(uid).get("email", ""))):
		if is_open(inv) and not db.is_active_member(str(inv["scope"]), uid) and str(inv["member_id"]) != str(by_link.get("member_id", "")):
			out.append(_describe(inv))
	return {"invites": out, "token": state}


## What someone who isn't signed in yet may see of the invite they have the
## link of: {"group", "by", "name"}, or {} when it's gone.
func info(token: Variant) -> Dictionary:
	var inv := _by_token(token)
	return {} if inv.is_empty() else _describe(inv)


## `uid` takes the invited member's place. Returns {"scope", "invited_by"} or {"error"}.
func accept(uid: String, member_id: Variant, token: Variant) -> Dictionary:
	var inv := _mine(uid, member_id, token)
	if inv.is_empty():
		return {"error": "invite_gone"}
	var scope := str(inv["scope"])
	if db.is_active_member(scope, uid):
		return {"error": "already_in_group"}
	db.begin()
	sync.server_write(scope, "member", str(inv["member_id"]), {"user_id": uid}, uid)  # (also ends the invite)
	if not db.commit():
		db.rollback()
		sync.take_touched()
		return {"error": "server_error"}
	return {"scope": scope, "invited_by": str(inv["invited_by"])}


## "No thanks": the invite and the address are gone (the member stays in the
## group, not joined, until someone removes them).
func decline(uid: String, member_id: Variant, token: Variant) -> void:
	var inv := _mine(uid, member_id, token)
	if not inv.is_empty():
		db.delete_invite(str(inv["member_id"]))


## Whether an invite can still be used: not run out, the group and the member
## are still there, and so is whoever sent it (someone who was removed from a
## group must not get back in with an invite they left behind).
func is_open(inv: Dictionary) -> bool:
	if inv.is_empty() or int(inv["expires_at"]) < _now():
		return false
	var scope := str(inv["scope"])
	var g := db.get_entity(Schema.scope_id(scope))
	var m := db.get_entity(str(inv["member_id"]))
	return not g.is_empty() and not Merge.value(g, "deleted") and not m.is_empty() and not Merge.value(m, "removed") \
		and Merge.value(m, "user_id") == null and db.is_active_member(scope, str(inv["invited_by"]))


func _by_token(token: Variant) -> Dictionary:
	if not (token is String) or token.length() < 20 or token.length() > 100:
		return {}
	var inv := db.invite_by_token(Tokens.sha256_hex(token))
	return inv if is_open(inv) else {}


## The open invite this account may answer: it has the link, or the address.
func _mine(uid: String, member_id: Variant, token: Variant) -> Dictionary:
	var by_link := _by_token(token)
	if not by_link.is_empty() and str(by_link["member_id"]) == str(member_id):
		return by_link
	for inv in db.invites_to(str(db.user_by_id(uid).get("email", ""))):
		if str(inv["member_id"]) == str(member_id) and is_open(inv):
			return inv
	return {}


func _describe(inv: Dictionary) -> Dictionary:
	return {
		"member_id": str(inv["member_id"]), "group": str(Merge.value(db.get_entity(Schema.scope_id(str(inv["scope"]))), "name")),
		"by": str(db.user_by_id(str(inv["invited_by"])).get("username", "")), "name": str(Merge.value(db.get_entity(str(inv["member_id"])), "display_name")),
	}


static func _now() -> int:
	return int(Time.get_unix_time_from_system())

class_name SyncService
extends RefCounted
## Server side of offline replication.
##   push(): validate + merge client ops (idempotent by op_id), assign seq,
##           write activity, report which scopes changed.
##   pull(): state-based delta per scope: entity rows with seq > cursor.
## The SAME Schema/SplitCalc/Merge code runs on the client, so a client can
## predict exactly what the server will accept.

const MAX_CLOCK_SKEW_MS := 5 * 60 * 1000
const ACTIVITY_PER_PULL := 200

var db: ServerDB
var clock: HLC
var max_group_members := 200

## scope -> latest seq, filled by push()/server_write(); the caller reads and
## clears it after committing, to notify connected clients.
var touched := {}

## New things people may want a notification about (added expenses,
## payments, comments, members), since the last take_notifications().
var notifications: Array = []


func _init(p_db: ServerDB) -> void:
	db = p_db
	clock = HLC.new("server")


# =============================================================== push

## Applies a batch of client ops inside one transaction.
## Returns {"results": [{"op_id", "status", "reason"?}], "server_time"}.
func push(uid: String, ops: Array) -> Dictionary:
	var results := []
	db.begin()
	for op in ops:
		results.append(_apply_client_op(uid, op))
	if not db.commit():
		db.rollback()
		touched.clear()
		notifications.clear()
		return {"error": "db_error"}
	return {"results": results, "server_time": HLC.wall_ms()}


func _apply_client_op(uid: String, op: Variant) -> Dictionary:
	var op_id: String = str(op.get("op_id", "")) if op is Dictionary else ""
	var err := Schema.validate_op(op)
	if err != "":
		return _reject(op_id, uid, err, Uuid7.is_valid(op_id))

	var prev := db.get_applied(op.op_id)
	if not prev.is_empty():
		var r := {"op_id": op.op_id, "status": str(prev["status"]), "dup": true}
		if str(prev["reason"]) != "":
			r["reason"] = str(prev["reason"])
		return r

	# A client clock far in the future would win every conflict; ask it to
	# re-stamp (its HLC offset is corrected by the server_time we return).
	if HLC.physical_ms(op.hlc) > HLC.wall_ms() + MAX_CLOCK_SKEW_MS:
		return {"op_id": op.op_id, "status": Protocol.OP_RETRY, "reason": "clock_skew"}

	var scope: String = op.scope
	var type: String = op.type
	var existing := db.get_entity(op.id)
	if not existing.is_empty() and (existing.type != type or existing.scope != scope):
		return _reject(op.op_id, uid, "entity_mismatch")

	# ---- authorization
	var creating_scope := false
	if Schema.scope_kind(scope) == "u":
		if Schema.scope_id(scope) != uid:
			return _reject(op.op_id, uid, "forbidden")
	elif db.scope_creator(scope) == "":
		if type != "group":
			return _reject(op.op_id, uid, "unknown_scope")
		creating_scope = true
	elif not can_write(scope, uid):
		return _reject(op.op_id, uid, "forbidden")

	var perr := _policy(uid, op, existing, creating_scope)
	if perr != "":
		return _reject(op.op_id, uid, perr)

	# ---- shape against current state
	if existing.is_empty():
		for f in Schema.required_fields(type):
			if not op.set.has(f):
				return _reject(op.op_id, uid, "missing:" + f)
	else:
		for f in op.set:
			if Schema.is_immutable(type, f) and existing.f.has(f) \
					and Protocol.canonical(existing.f[f]) != Protocol.canonical(op.set[f]):
				return _reject(op.op_id, uid, "immutable:" + f)
	for f in op.set:
		for m in Schema.member_refs(type, f, op.set[f]):
			var mem := db.get_entity(m)
			if mem.is_empty() or mem.type != "member" or mem.scope != scope:
				return _reject(op.op_id, uid, "unknown_member")
	if type == "comment" and op.set.has("parent_id"):
		var parent := db.get_entity(op.set.parent_id)
		if parent.is_empty() or parent.scope != scope or not (parent.type in ["expense", "settlement"]):
			return _reject(op.op_id, uid, "unknown_parent")

	# ---- apply
	if creating_scope:
		db.create_scope(scope, uid)
	clock.observe(op.hlc)
	var seq := _write(existing, op, uid)
	db.record_applied(op.op_id, uid, Protocol.OP_OK, "", seq)
	return {"op_id": op.op_id, "status": Protocol.OP_OK}


## Type-specific rules beyond field validation. "" = allowed.
func _policy(uid: String, op: Dictionary, existing: Dictionary, creating_scope: bool) -> String:
	var scope: String = op.scope
	match op.type:
		"group":
			# Deleting (or restoring) a group is for its owner only, unless the
			# owner has left: then anyone in it may.
			if op.set.has("deleted") and not creating_scope and not can_delete_group(scope, uid):
				return "owner_only"
		"member":
			# A new member names an existing account; that link never changes.
			var person: Variant
			if op.set.has("email"):
				return "email_not_supported"  # (the group would see it: see Invites)
			if existing.is_empty():
				person = op.set.get("user_id")
				if not (person is String) or db.user_by_id(person).is_empty():
					return "unknown_user"
			elif op.set.has("user_id"):
				return "user_id_immutable"
			else:
				person = Merge.value(existing, "user_id")
			# The owner is whoever created the group; only they change roles.
			if op.set.has("role"):
				if op.set.role == "owner" and person != db.scope_creator(scope):
					return "owner_is_creator"
				if not existing.is_empty() and op.set.role != Merge.value(existing, "role") and not is_group_owner(scope, uid):
					return "owner_only"
			# One active member per person per group (also catches two people
			# adding the same person while both offline: the later push loses).
			var becomes_active: bool = existing.is_empty() and not op.set.get("removed", false) \
				or (not existing.is_empty() and op.set.get("removed", true) == false and Merge.value(existing, "removed"))
			if becomes_active and person is String and db.member_id_for(scope, person) not in ["", op.id]:
				return "already_in_group"
			var email: Variant = Merge.value(existing, "email") if not existing.is_empty() else null
			if becomes_active and email is String and _active_member_with_email(scope, email, op.id) != "":
				return "already_in_group"
			if becomes_active and is_full(scope):
				return "group_full"
		"expense", "settlement", "recurring":
			# Whoever adds one is its author; afterwards only they change it
			# (edit, delete, restore), unless they've left the group.
			var mine := db.member_id_for(scope, uid)
			if existing.is_empty():
				if not op.set.has("author") and op.type != "recurring" and mine != "":
					op.set["author"] = mine  # (an app from before authors were recorded)
				elif op.set.get("author") != mine:
					return "author_must_be_self"
			else:
				if op.set.has("author") and op.set.author != Merge.value(existing, "author"):
					return "author_immutable"
				if not may_change(scope, uid, existing):
					return "not_author"
		"comment":
			var my_member := db.member_id_for(scope, uid)
			if existing.is_empty():
				if op.set.get("author") != my_member:
					return "author_must_be_self"
			elif Merge.value(existing, "author") != my_member:
				return "not_comment_author"
	return ""


## Whether a group has as many people as it may have (invited ones count).
func is_full(scope: String) -> bool:
	var active := 0
	for m in db.entities_of_type(scope, "member"):
		if not Merge.value(m, "removed"):
			active += 1
	return active >= max_group_members


## Whether `uid` may change this expense, payment or repeating expense
## (Schema.may_change: its author, or anyone once the author has left).
func may_change(scope: String, uid: String, row: Dictionary) -> bool:
	var author: Variant = Merge.value(row, "author")
	return Schema.may_change(row, db.member_id_for(scope, uid), db.get_entity(str(author)) if author is String else {})


## True when `uid` is an active member with the owner role.
func is_group_owner(scope: String, uid: String) -> bool:
	var mine := db.member_id_for(scope, uid)
	return mine != "" and Merge.value(db.get_entity(mine), "role") == "owner"


## The owner may delete the group; if no active member is owner any more
## (the owner left), any active member may.
func can_delete_group(scope: String, uid: String) -> bool:
	if is_group_owner(scope, uid):
		return true
	for m in db.entities_of_type(scope, "member"):
		if Merge.value(m, "role") == "owner" and not Merge.value(m, "removed"):
			return false
	return db.is_active_member(scope, uid)


## Members (active) can write; the creator of a brand-new group can write
## until their own member record exists (bootstrap of an offline-created group).
func can_write(scope: String, uid: String) -> bool:
	if db.is_active_member(scope, uid):
		return true
	return db.scope_creator(scope) == uid and not db.has_any_membership(scope, uid)


## Merges an (already validated) op into storage. Returns the new seq, or 0
## when the op lost every LWW comparison and nothing changed.
## With `quiet`, no activity row is written (bookkeeping changes nobody needs to read about).
func _write(existing: Dictionary, op: Dictionary, actor: String, quiet: bool = false) -> int:
	var was_new := existing.is_empty()
	var row: Dictionary = Merge.new_row(op.id, op.type, op.scope) if was_new else existing
	var before := {}  # the values this op replaces, for the activity log
	if not was_new:
		for f in op.set:
			before[f] = Merge.value(row, f)
	var changed := Merge.apply_op(row, op)
	if changed.is_empty():
		return 0
	var seq := db.next_seq()
	row.seq = seq
	db.put_entity(row)
	if not quiet:
		var kind := _kind(row, changed, was_new)
		var summary := _summary(row, changed)
		if not was_new:
			var c := _changes(row, changed, before)
			if not c.is_empty():
				summary["changes"] = c
		db.add_activity(seq, row.scope, actor, row.type, row.id, kind, summary)
		if kind == "create" and row.type in ["expense", "settlement", "comment", "member"]:
			notifications.append({"scope": row.scope, "actor": actor, "type": row.type, "id": row.id, "summary": summary})
	_project(row)
	touched[row.scope] = maxi(int(touched.get(row.scope, 0)), seq)
	return seq


## Keeps lookup tables in sync with entity state. A linked member always
## shows the person's current username.
func _project(row: Dictionary) -> void:
	match row.type:
		"member":
			var email: Variant = Merge.value(row, "email")
			if email is String:
				db.set_member_email(row.scope, row.id, email)
			var u: Variant = Merge.value(row, "user_id")
			if u is String or Merge.value(row, "removed"):
				db.delete_invite(row.id)  # joined, or no longer wanted
			if u is String and u != "":
				db.set_membership(row.scope, row.id, u, not Merge.value(row, "removed"))
				if Merge.value(row, "removed"):
					delete_if_abandoned(row.scope, u)
				var username: Variant = db.user_by_id(u).get("username")
				if username is String and Merge.value(row, "display_name") != username:
					# Quiet: "X added Y" / "Y is now called Z" isn't news for the feed.
					server_write(row.scope, "member", row.id, {"display_name": username}, u, true)
			elif email is String and not Merge.value(row, "removed"):
				# (Members invited by email before usernames existed.) That
				# person already has an account: link right away.
				var user := db.user_by_email(email)
				if not user.is_empty():
					var set := {"user_id": str(user["id"])}
					if Merge.value(row, "display_name") == email.get_slice("@", 0):
						set["display_name"] = str(user["display_name"])
					server_write(row.scope, "member", row.id, set, str(user["id"]), true)
		"expense":
			var r: Variant = Merge.value(row, "receipt")
			db.set_receipt_ref(row.id, row.scope, str(r.sha256) if r is Dictionary else "")


func _kind(row: Dictionary, changed: Array, was_new: bool) -> String:
	if was_new:
		return "create"
	for flag in ["deleted", "removed"]:
		if changed.has(flag):
			return "delete" if Merge.value(row, flag) else "restore"
	return "update"


func _summary(row: Dictionary, changed: Array) -> Dictionary:
	var s := {"fields": changed}
	match row.type:
		"group":
			s["title"] = Merge.value(row, "name")
		"member", "profile":
			s["title"] = Merge.value(row, "display_name")
		"expense":
			s["title"] = Merge.value(row, "description")
			var fin: Variant = Merge.value(row, "fin")
			if fin is Dictionary:
				s["amount"] = fin.amount
				s["currency"] = fin.currency
			if Merge.value(row, "recurring") != null:
				s["repeat"] = true
		"settlement":
			var fin: Variant = Merge.value(row, "fin")
			if fin is Dictionary:
				s["amount"] = fin.amount
				s["currency"] = fin.currency
				s["from"] = fin.from
				s["to"] = fin.to
		"comment":
			s["title"] = str(Merge.value(row, "text")).left(80)
			s["parent_id"] = Merge.value(row, "parent_id")
		"recurring":
			s["title"] = Merge.value(row, "description")
			s["every"] = Merge.value(row, "every")
			var rfin: Variant = Merge.value(row, "fin")
			if rfin is Dictionary:
				s["amount"] = rfin.amount
				s["currency"] = rfin.currency
	return s


## What an edit changed, for the activity feed: {field: [before, after]} for
## the fields people read (money as {"amount", "currency"}, long text cut
## short, a photo as {"photo", "turns"} or null). Flags (deleted, removed)
## are the row's kind.
func _changes(row: Dictionary, changed: Array, before: Dictionary) -> Dictionary:
	var out := {}
	for f in changed:
		if f in ["deleted", "removed", "author", "user_id", "email", "parent_id", "recurring", "every", "start"]:
			continue
		out[f] = [_shown(f, before.get(f)), _shown(f, Merge.value(row, f))]
	return out


static func _shown(field: String, v: Variant) -> Variant:
	match field:
		"fin":
			if not (v is Dictionary):
				return null
			var m := {"amount": v.get("amount"), "currency": v.get("currency")}
			for k in ["from", "to"]:  # a payment's
				if v.has(k):
					m[k] = v[k]
			if v.has("split"):  # an expense's: who paid and how it's split
				m["split"] = v.split.get("method")
				m["people"] = v.get("owed", []).size()
			return m
		"receipt":
			# Which photo (the start of its hash) and how it's turned: enough to
			# tell a turned photo from a new one. (Older rows say true/false.)
			return {"photo": str(v.sha256).left(12), "turns": int(v.get("turns", 0))} if v is Dictionary else null
		"notes", "text":
			return str(v).left(80) if v != null else ""
	return v


## What `debtor` owes `creditor` in a group, per currency, by the group's own
## suggested payments (simplified when the group simplifies debts).
func owed_between(scope: String, debtor: String, creditor: String) -> Dictionary:
	var exps := db.entities_of_type(scope, "expense")
	var sets := db.entities_of_type(scope, "settlement")
	var transfers: Array
	if Merge.value(db.get_entity(Schema.scope_id(scope)), "simplify_debts") == true:
		transfers = Simplify.all_currencies(Balances.net_by_currency(exps, sets))
	else:
		transfers = Balances.pairwise(exps, sets)
	var out := {}
	for t in transfers:
		if t.from == debtor and t.to == creditor:
			out[t.currency] = int(out.get(t.currency, 0)) + int(t.amount)
	return out


## Id of another active member in `scope` with this email, or "".
func _active_member_with_email(scope: String, email: String, except_id: String) -> String:
	for m in db.members_with_email(email):
		if m.scope != scope or m.member_id == except_id:
			continue
		var row := db.get_entity(m.member_id)
		if not row.is_empty() and not Merge.value(row, "removed"):
			return m.member_id
	return ""


## When the last person has left a group it is deleted: otherwise it would
## linger where nobody can ever reach it again (only members open a group,
## and only members can add people). Returns true if it deleted one.
func delete_if_abandoned(scope: String, actor: String) -> bool:
	if Schema.scope_kind(scope) != "g" or db.active_member_count(scope) > 0:
		return false
	var g := db.get_entity(Schema.scope_id(scope))
	if g.is_empty() or g.type != "group" or Merge.value(g, "deleted"):
		return false
	server_write(scope, "group", g.id, {"deleted": true}, actor)
	return true


## Deletes every group everyone has left (server start + maintenance; covers
## groups abandoned before this rule existed). Returns how many.
func delete_abandoned_groups() -> int:
	var n := 0
	db.begin()
	for scope in db.abandoned_scopes():
		if delete_if_abandoned(scope, "server"):
			n += 1
	if not db.commit():
		db.rollback()
		return 0
	return n


## Adds every repeating expense that is due up to `today` and not added yet
## (the expense id comes from the rule and the date, so this never adds one
## twice, also when the app already did). Returns how many were added.
func add_due_recurring(today: String) -> int:
	var added := 0
	db.begin()
	for rule in db.entities_by_type("recurring"):
		if Merge.value(rule, "deleted"):
			continue
		var g := db.get_entity(Schema.scope_id(rule.scope))
		if g.is_empty() or Merge.value(g, "deleted"):
			continue
		var fin: Variant = Merge.value(rule, "fin")
		if not _members_active(rule.scope, Schema.member_refs("recurring", "fin", fin)):
			continue  # someone in it left the group: don't put money on them
		var author_row := db.get_entity(str(Merge.value(rule, "author")))
		var actor: Variant = Merge.value(author_row, "user_id") if not author_row.is_empty() else null
		for date in Recurrence.dates_until(str(Merge.value(rule, "start")), str(Merge.value(rule, "every")), today):
			var id := Recurrence.occurrence_id(rule.id, date)
			if not db.get_entity(id).is_empty():
				continue
			server_write(rule.scope, "expense", id, {
				"fin": fin, "description": Merge.value(rule, "description"), "category": Merge.value(rule, "category"),
				"notes": Merge.value(rule, "notes"), "date": date, "receipt": null, "recurring": rule.id,
				"author": Merge.value(rule, "author"), "deleted": false,
			}, str(actor) if actor is String else "server")
			added += 1
	if not db.commit():
		db.rollback()
		return 0
	return added


## Expenses and payments from before authors were recorded get theirs: the
## member of whoever added them, from the activity log (for a repeating
## expense's, the rule's author). Runs once; returns how many it filled in.
func backfill_authors() -> int:
	if db.get_meta_value("authors_backfilled", "") == "1":
		return 0
	var n := 0
	db.begin()
	for type in ["expense", "settlement"]:
		for row in db.entities_by_type(type):
			if Merge.value(row, "author") != null:
				continue
			var member := db.member_id_of_any(row.scope, db.creator_of(row.id))
			var rule_id: Variant = Merge.value(row, "recurring")
			var rule := db.get_entity(rule_id) if rule_id is String else {}
			if member == "" and not rule.is_empty():
				member = str(Merge.value(rule, "author"))
			if member != "" and not db.get_entity(member).is_empty():
				server_write(row.scope, type, row.id, {"author": member}, "server", true)
				n += 1
	db.set_meta_value("authors_backfilled", "1")
	if not db.commit():
		db.rollback()
		return 0
	return n


## Members invited by email (before usernames) carried the address in their
## record, which everyone in the group receives. It moves out of there; the
## server's own list (member_emails) still links them when they sign in. Runs
## once; returns how many it cleaned.
func hide_member_emails() -> int:
	if db.get_meta_value("member_emails_hidden", "") == "1":
		return 0
	var n := 0
	db.begin()
	for row in db.entities_by_type("member"):
		if Merge.value(row, "email") != null:
			server_write(row.scope, "member", row.id, {"email": null}, "server", true)
			n += 1
	db.set_meta_value("member_emails_hidden", "1")
	if not db.commit():
		db.rollback()
		return 0
	return n


func _members_active(scope: String, ids: Array) -> bool:
	for id in ids:
		var m := db.get_entity(id)
		if m.is_empty() or m.scope != scope or Merge.value(m, "removed"):
			return false
	return true


const DELETED_NAME := "Deleted user"


## An account was deleted: in every group it was in, its member record stays
## (expenses and payments refer to it, so balances still add up) but loses
## the name and email and leaves the group. Call inside a transaction, after
## the users row is gone (else the username would be put back).
func forget_user(uid: String) -> void:
	for m in db.members_of_user(uid):
		var row := db.get_entity(m.member_id)
		if row.is_empty():
			continue
		var set := {"display_name": DELETED_NAME}
		if not Merge.value(row, "removed"):
			set["removed"] = true
		if Merge.value(row, "email") != null:
			set["email"] = null
		db.forget_member_email(row.scope, row.id)
		server_write(row.scope, "member", row.id, set, uid)
		db.forget_member_name(row.id, DELETED_NAME)


## After a username change: shows the new name in every group (call inside a transaction).
func rename_user(uid: String, username: String) -> void:
	for m in db.members_of_user(uid):
		var row := db.get_entity(m.member_id)
		if not row.is_empty() and Merge.value(row, "display_name") != username:
			server_write(row.scope, "member", row.id, {"display_name": username}, uid, true)


## Called at every sign-in: links group members that were invited by this
## email (before usernames existed) to the account (call inside a transaction).
func link_members(uid: String, email: String, display_name: String) -> void:
	for m in db.members_with_email(email):
		var row := db.get_entity(m.member_id)
		if row.is_empty() or Merge.value(row, "removed") or Merge.value(row, "user_id") != null:
			continue
		var set := {"user_id": uid}
		# Replace the "name from email" default with the Google profile name.
		if Merge.value(row, "display_name") == email.get_slice("@", 0) and display_name != "":
			set["display_name"] = display_name
		server_write(row.scope, "member", row.id, set, uid)


func _reject(op_id: String, uid: String, reason: String, record: bool = true) -> Dictionary:
	if record and op_id != "":
		db.record_applied(op_id, uid, Protocol.OP_REJECTED, reason, 0)
	return {"op_id": op_id, "status": Protocol.OP_REJECTED, "reason": reason}


# =============================================================== trusted writes

## A change authored by the server itself (account linking, new profiles).
## Skips client policy; caller is responsible for validity and the transaction.
func server_write(scope: String, type: String, id: String, set: Dictionary, actor: String, quiet: bool = false) -> int:
	if db.scope_creator(scope) == "":
		db.create_scope(scope, actor)
	var existing := db.get_entity(id)
	if not existing.is_empty():
		# Newer than anything already stored, even right after a restart
		# (client clocks may run up to MAX_CLOCK_SKEW_MS ahead of ours).
		clock.observe(Merge.max_stamp(existing))
	var op := {"op_id": Uuid7.generate(), "scope": scope, "type": type, "id": id, "set": set, "hlc": clock.tick()}
	return _write(existing, op, actor, quiet)


# =============================================================== pull

## cursors: {scope: last_seq_seen}. Returns
## {"scopes": [{"scope", "rows", "activity", "cursor"}], "removed": [...],
##  "more": bool, "server_time": int}
func pull(uid: String, cursors: Dictionary) -> Dictionary:
	var active := db.active_scopes_for(uid)
	active.append(Schema.user_scope(uid))
	var removed := []
	for s in cursors:
		if not active.has(s):
			removed.append(s)
	var out := []
	var budget := Protocol.PULL_PAGE
	var more := false
	var head := db.current_seq()
	for scope in active:
		var cur := int(cursors.get(scope, 0))
		if cur >= head:
			continue
		if budget <= 0:
			more = true
			break
		var rows := db.entities_since(scope, cur, budget + 1)
		var upto := head
		if rows.size() > budget:
			rows.resize(budget)
			upto = rows.back().seq
			more = true
		budget -= rows.size()
		out.append({
			"scope": scope, "rows": rows, "cursor": upto,
			"activity": db.activity_between(scope, cur, upto, ACTIVITY_PER_PULL),
		})
	return {"scopes": out, "removed": removed, "more": more, "server_time": HLC.wall_ms()}


func take_notifications() -> Array:
	var n := notifications
	notifications = []
	return n


## Notified scopes since the last call (and clears them).
func take_touched() -> Dictionary:
	var t := touched
	touched = {}
	return t

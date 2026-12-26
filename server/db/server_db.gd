class_name ServerDB
extends RefCounted
## All SQL lives here. Wraps the godot-sqlite GDExtension (server only).
## The SQLite object is created through ClassDB so this file still parses on a
## machine where the extension binary is missing (it then fails at open()).

const Migrations := preload("res://server/db/migrations.gd")

var last_error := ""
var _db: Object
var _seq := 0
var _in_tx := false


const FILE := "boogawise.db"
const OLD_FILE := "splitbooga.db"  # the app's name before


func open(dir: String) -> bool:
	DirAccess.make_dir_recursive_absolute(dir)
	if not ClassDB.class_exists("SQLite"):
		last_error = "godot-sqlite extension is not loaded"
		return false
	if not adopt_old_file(dir):
		last_error = "cannot rename %s to %s (is the old server still running?)" % [OLD_FILE, FILE]
		return false
	_db = ClassDB.instantiate("SQLite")
	_db.path = dir.path_join(FILE)
	_db.verbosity_level = 0
	_db.foreign_keys = true
	if not _db.open_db():
		last_error = str(_db.error_message)
		return false
	rows("PRAGMA journal_mode=WAL")
	exec("PRAGMA synchronous=NORMAL")
	exec("PRAGMA busy_timeout=5000")
	if not _migrate():
		return false
	_seq = int(get_meta_value("seq", "0"))
	if get_meta_value("server_id", "") == "":
		set_meta_value("server_id", Uuid7.generate())
	return true


## A database from before the app was renamed: its file (and the -wal/-shm
## files beside it, which hold its latest changes) get the new name, once.
## The main file goes last, so a failure never leaves it without its log.
static func adopt_old_file(dir: String) -> bool:
	if FileAccess.file_exists(dir.path_join(FILE)) or not FileAccess.file_exists(dir.path_join(OLD_FILE)):
		return true
	for suffix in ["-wal", "-shm", ""]:
		var from := dir.path_join(OLD_FILE + suffix)
		if FileAccess.file_exists(from) and DirAccess.rename_absolute(from, dir.path_join(FILE + suffix)) != OK:
			return false
	return true


## Identifies this database. A wiped or replaced database gets a new id, so
## devices know their sync cursors no longer apply and download everything again.
## (After restoring a backup, set meta 'server_id' to a new value for the same effect.)
func server_id() -> String:
	return get_meta_value("server_id", "")


func close() -> void:
	if _db != null:
		_db.close_db()
		_db = null


# ------------------------------------------------------------- primitives

func exec(sql: String, binds: Array = []) -> bool:
	var ok: bool
	if binds.is_empty():
		ok = _db.query(sql)
	else:
		ok = _db.query_with_bindings(sql, binds)
	if not ok:
		last_error = str(_db.error_message)
		push_error("SQL failed: %s | %s" % [last_error, sql.strip_edges().left(200)])
	return ok


func rows(sql: String, binds: Array = []) -> Array:
	if not exec(sql, binds):
		return []
	return _db.query_result.duplicate(true)


func one(sql: String, binds: Array = []) -> Dictionary:
	var r := rows(sql, binds)
	return r[0] if not r.is_empty() else {}


func begin() -> void:
	exec("BEGIN IMMEDIATE")
	_in_tx = true


func commit() -> bool:
	_in_tx = false
	return exec("COMMIT")


func rollback() -> void:
	_in_tx = false
	exec("ROLLBACK")
	_seq = int(get_meta_value("seq", "0"))


func _migrate() -> bool:
	var version := int(one("PRAGMA user_version").get("user_version", 0))
	for i in range(version, Migrations.MIGRATIONS.size()):
		begin()
		if not exec(Migrations.MIGRATIONS[i]) or not exec("PRAGMA user_version = %d" % (i + 1)):
			rollback()
			return false
		if not commit():
			return false
	return true


# ------------------------------------------------------------- meta / seq

func get_meta_value(key: String, default: String = "") -> String:
	var r := one("SELECT value FROM meta WHERE key = ?", [key])
	return str(r["value"]) if not r.is_empty() else default


func set_meta_value(key: String, value: String) -> void:
	exec("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])


## Allocates the next global change sequence number (call inside a transaction).
func next_seq() -> int:
	_seq += 1
	set_meta_value("seq", str(_seq))
	return _seq


func current_seq() -> int:
	return _seq


# ------------------------------------------------------------- entities

func get_entity(id: String) -> Dictionary:
	var r := one("SELECT id, scope, type, data, clocks, seq FROM entities WHERE id = ?", [id])
	return _entity_from_db(r) if not r.is_empty() else {}


func put_entity(row: Dictionary) -> void:
	exec("""INSERT INTO entities (id, scope, type, data, clocks, seq) VALUES (?, ?, ?, ?, ?, ?)
		ON CONFLICT(id) DO UPDATE SET data = excluded.data, clocks = excluded.clocks, seq = excluded.seq""",
		[row.id, row.scope, row.type, JSON.stringify(row.f), JSON.stringify(row.c), row.seq])


func entities_since(scope: String, after_seq: int, limit: int) -> Array:
	var out := []
	for r in rows("SELECT id, scope, type, data, clocks, seq FROM entities WHERE scope = ? AND seq > ? ORDER BY seq ASC LIMIT ?", [scope, after_seq, limit]):
		out.append(_entity_from_db(r))
	return out


## Every entity of a type, in all scopes (e.g. all repeating expenses).
func entities_by_type(type: String) -> Array:
	var out := []
	for r in rows("SELECT id, scope, type, data, clocks, seq FROM entities WHERE type = ?", [type]):
		out.append(_entity_from_db(r))
	return out


func entities_of_type(scope: String, type: String) -> Array:
	var out := []
	for r in rows("SELECT id, scope, type, data, clocks, seq FROM entities WHERE scope = ? AND type = ?", [scope, type]):
		out.append(_entity_from_db(r))
	return out


func _entity_from_db(r: Dictionary) -> Dictionary:
	return {
		"id": str(r["id"]), "scope": str(r["scope"]), "type": str(r["type"]),
		"f": Protocol.decode(str(r["data"])), "c": Protocol.decode(str(r["clocks"])), "seq": int(r["seq"]),
	}


# ------------------------------------------------------------- scopes / memberships

func scope_creator(scope: String) -> String:
	var r := one("SELECT created_by FROM scopes WHERE scope = ?", [scope])
	return str(r["created_by"]) if not r.is_empty() else ""


func create_scope(scope: String, created_by: String) -> void:
	exec("INSERT OR IGNORE INTO scopes (scope, created_by, created_at) VALUES (?, ?, ?)", [scope, created_by, _now()])


func set_membership(scope: String, member_id: String, user_id: String, active: bool) -> void:
	exec("""INSERT INTO memberships (scope, member_id, user_id, active) VALUES (?, ?, ?, ?)
		ON CONFLICT(scope, member_id) DO UPDATE SET user_id = excluded.user_id, active = excluded.active""",
		[scope, member_id, user_id, 1 if active else 0])


func is_active_member(scope: String, user_id: String) -> bool:
	return not one("SELECT 1 AS x FROM memberships WHERE scope = ? AND user_id = ? AND active = 1 LIMIT 1", [scope, user_id]).is_empty()


func has_any_membership(scope: String, user_id: String) -> bool:
	return not one("SELECT 1 AS x FROM memberships WHERE scope = ? AND user_id = ? LIMIT 1", [scope, user_id]).is_empty()


func member_id_for(scope: String, user_id: String) -> String:
	var r := one("SELECT member_id FROM memberships WHERE scope = ? AND user_id = ? AND active = 1 LIMIT 1", [scope, user_id])
	return str(r["member_id"]) if not r.is_empty() else ""


## The account's member record in a group, also after they left ("" if none).
func member_id_of_any(scope: String, user_id: String) -> String:
	var r := one("SELECT member_id FROM memberships WHERE scope = ? AND user_id = ? ORDER BY active DESC LIMIT 1", [scope, user_id])
	return str(r["member_id"]) if not r.is_empty() else ""


func active_member_count(scope: String) -> int:
	return int(one("SELECT COUNT(*) AS n FROM memberships WHERE scope = ? AND active = 1", [scope]).get("n", 0))


## Groups that had members but have no active one left (everyone left).
func abandoned_scopes() -> Array:
	var out := []
	for r in rows("""SELECT DISTINCT scope FROM memberships m
		WHERE NOT EXISTS (SELECT 1 FROM memberships a WHERE a.scope = m.scope AND a.active = 1)"""):
		out.append(str(r["scope"]))
	return out


func active_scopes_for(user_id: String) -> Array:
	var out := []
	for r in rows("SELECT DISTINCT scope FROM memberships WHERE user_id = ? AND active = 1 ORDER BY scope", [user_id]):
		out.append(str(r["scope"]))
	return out


## Accounts that are active members of the scope.
func active_user_ids(scope: String) -> Array:
	var out := []
	for r in rows("SELECT DISTINCT user_id FROM memberships WHERE scope = ? AND active = 1", [scope]):
		out.append(str(r["user_id"]))
	return out


## Every user who is or was linked to the scope (used for change notifications,
## so removed members also hear about their removal).
func scope_user_ids(scope: String) -> Array:
	var out := []
	for r in rows("SELECT DISTINCT user_id FROM memberships WHERE scope = ?", [scope]):
		out.append(str(r["user_id"]))
	return out


# ------------------------------------------------------------- applied ops / activity

func get_applied(op_id: String) -> Dictionary:
	return one("SELECT status, reason, seq FROM applied_ops WHERE op_id = ?", [op_id])


func record_applied(op_id: String, user_id: String, status: String, reason: String, seq: int) -> void:
	exec("INSERT OR IGNORE INTO applied_ops (op_id, user_id, status, reason, seq, created_at) VALUES (?, ?, ?, ?, ?, ?)",
		[op_id, user_id, status, reason, seq, _now()])


func add_activity(seq: int, scope: String, actor: String, entity_type: String, entity_id: String, kind: String, summary: Dictionary) -> void:
	exec("INSERT INTO activity (seq, scope, actor, entity_type, entity_id, kind, summary, created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
		[seq, scope, actor, entity_type, entity_id, kind, JSON.stringify(summary), _now()])


## Who added an entity (the account behind its "create" activity row), or "".
func creator_of(entity_id: String) -> String:
	var r := one("SELECT actor FROM activity WHERE entity_id = ? AND kind = 'create' ORDER BY seq ASC LIMIT 1", [entity_id])
	return str(r["actor"]) if not r.is_empty() else ""


## Newest `limit` activity rows with after_seq < seq <= upto_seq, oldest first.
func activity_between(scope: String, after_seq: int, upto_seq: int, limit: int) -> Array:
	var out := []
	var sql := """SELECT * FROM (SELECT seq, scope, actor, entity_type, entity_id, kind, summary, created_at FROM activity
		WHERE scope = ? AND seq > ? AND seq <= ? ORDER BY seq DESC LIMIT ?) ORDER BY seq ASC"""
	for r in rows(sql, [scope, after_seq, upto_seq, limit]):
		out.append({
			"seq": int(r["seq"]), "scope": str(r["scope"]), "actor": str(r["actor"]),
			"type": str(r["entity_type"]), "id": str(r["entity_id"]), "kind": str(r["kind"]),
			"summary": Protocol.decode(str(r["summary"])), "at": int(r["created_at"]),
		})
	return out


# ------------------------------------------------------------- users / sessions

func create_user(id: String, google_sub: String, email: String, display_name: String) -> bool:
	return exec("INSERT INTO users (id, google_sub, email, display_name, created_at) VALUES (?, ?, ?, ?, ?)",
		[id, google_sub, email, display_name, _now()])


func update_user(id: String, email: String, display_name: String) -> void:
	exec("UPDATE users SET email = ?, display_name = ? WHERE id = ?", [email, display_name, id])


func user_by_sub(google_sub: String) -> Dictionary:
	return one("SELECT * FROM users WHERE google_sub = ?", [google_sub])


## Removes an account and what is only theirs: sessions and their private
## profile. (Their group records are handled by SyncService.forget_user.)
func delete_user(id: String) -> void:
	exec("DELETE FROM sessions WHERE user_id = ?", [id])
	exec("DELETE FROM invites WHERE invited_by = ? OR email = (SELECT email FROM users WHERE id = ?)", [id, id])
	exec("DELETE FROM passwords WHERE user_id = ?", [id])
	exec("DELETE FROM known_devices WHERE user_id = ?", [id])
	exec("DELETE FROM push_subs WHERE user_id = ?", [id])
	exec("DELETE FROM push_queue WHERE user_id = ?", [id])
	exec("DELETE FROM entities WHERE scope = ?", [Schema.user_scope(id)])
	exec("DELETE FROM activity WHERE scope = ?", [Schema.user_scope(id)])  # (it has their Google name)
	exec("DELETE FROM scopes WHERE scope = ?", [Schema.user_scope(id)])
	exec("DELETE FROM users WHERE id = ?", [id])


## The group history of a deleted account's member record: their name goes.
func forget_member_name(member_id: String, new_name: String) -> void:
	for r in rows("SELECT seq, summary FROM activity WHERE entity_id = ? AND entity_type IN ('member', 'reminder')", [member_id]):
		var s: Variant = Protocol.decode(str(r["summary"]))
		if s is Dictionary:
			s["title"] = new_name
			if s.get("changes") is Dictionary:
				s.changes.erase("display_name")
			exec("UPDATE activity SET summary = ? WHERE seq = ?", [JSON.stringify(s), int(r["seq"])])


func forget_member_email(scope: String, member_id: String) -> void:
	exec("DELETE FROM member_emails WHERE scope = ? AND member_id = ?", [scope, member_id])


func set_username(id: String, username: String) -> bool:
	return exec("UPDATE users SET username = ? WHERE id = ?", [username, id])


func user_by_username(username: String) -> Dictionary:
	return one("SELECT * FROM users WHERE username = ?", [username])


## [{"id", "username"}] whose username starts with `prefix`, alphabetical.
## Usernames only use [a-z0-9._], which all sort below "~", so the prefix
## match is a range scan on the unique index.
func search_usernames(prefix: String, limit: int, exclude_id: String) -> Array:
	var out := []
	for r in rows("SELECT id, username FROM users WHERE username >= ? AND username < ? AND id != ? ORDER BY username LIMIT ?",
			[prefix, prefix + "~", exclude_id, limit]):
		out.append({"id": str(r["id"]), "username": str(r["username"])})
	return out


## [{"scope", "member_id"}] for every group member record linked to this account.
func members_of_user(user_id: String) -> Array:
	var out := []
	for r in rows("SELECT scope, member_id FROM memberships WHERE user_id = ?", [user_id]):
		out.append({"scope": str(r["scope"]), "member_id": str(r["member_id"])})
	return out


## Oldest account using this email (emails are verified by Google).
func user_by_email(email: String) -> Dictionary:
	return one("SELECT * FROM users WHERE email = ? ORDER BY created_at ASC LIMIT 1", [email])


# ------------------------------------------------------------- member emails

func set_member_email(scope: String, member_id: String, email: String) -> void:
	exec("INSERT OR REPLACE INTO member_emails (scope, member_id, email) VALUES (?, ?, ?)", [scope, member_id, email])


## [{"scope", "member_id"}] for every member record carrying this email.
func members_with_email(email: String) -> Array:
	var out := []
	for r in rows("SELECT scope, member_id FROM member_emails WHERE email = ?", [email]):
		out.append({"scope": str(r["scope"]), "member_id": str(r["member_id"])})
	return out


func user_by_id(id: String) -> Dictionary:
	return one("SELECT * FROM users WHERE id = ?", [id])


func create_session(id: String, user_id: String, refresh_hash: String, device_id: String, expires_at: int) -> void:
	exec("INSERT INTO sessions (id, user_id, refresh_hash, prev_hash, device_id, expires_at, created_at) VALUES (?, ?, ?, NULL, ?, ?, ?)",
		[id, user_id, refresh_hash, device_id, expires_at, _now()])


## Finds a session by its current refresh token hash, or by the previous one
## (grace for a client that lost the response to its last refresh).
func session_by_refresh(refresh_hash: String) -> Dictionary:
	var r := one("SELECT * FROM sessions WHERE refresh_hash = ?", [refresh_hash])
	if r.is_empty():
		r = one("SELECT * FROM sessions WHERE prev_hash = ?", [refresh_hash])
	return r


func rotate_session(id: String, new_hash: String, prev_hash: String, expires_at: int) -> void:
	exec("UPDATE sessions SET refresh_hash = ?, prev_hash = ?, expires_at = ? WHERE id = ?", [new_hash, prev_hash, expires_at, id])


func session_exists(id: String) -> bool:
	return not one("SELECT 1 AS x FROM sessions WHERE id = ? AND expires_at > ?", [id, _now()]).is_empty()


func delete_session(id: String) -> void:
	exec("DELETE FROM sessions WHERE id = ?", [id])


# ------------------------------------------------------------- passwords

## The password row for a sign-in address, or {}.
func password_for(email: String) -> Dictionary:
	return one("SELECT * FROM passwords WHERE email = ?", [email])


func has_password(user_id: String) -> bool:
	return not one("SELECT 1 AS x FROM passwords WHERE user_id = ?", [user_id]).is_empty()


## (Replaces the account's earlier one, and any that used this address: it has
## just been proved to be this account's.)
func put_password(user_id: String, email: String, salt: String, hash: String) -> void:
	exec("DELETE FROM passwords WHERE user_id = ? OR email = ?", [user_id, email])
	exec("INSERT INTO passwords (user_id, email, salt, hash, changed_at) VALUES (?, ?, ?, ?, ?)", [user_id, email, salt, hash, _now()])


func remember_device(user_id: String, device_id: String) -> void:
	exec("INSERT OR REPLACE INTO known_devices (user_id, device_id, seen_at) VALUES (?, ?, ?)", [user_id, device_id, _now()])
	exec("""DELETE FROM known_devices WHERE user_id = ? AND device_id NOT IN
		(SELECT device_id FROM known_devices WHERE user_id = ? ORDER BY seen_at DESC LIMIT 20)""", [user_id, user_id])


func is_known_device(user_id: String, device_id: String) -> bool:
	return not one("SELECT 1 AS x FROM known_devices WHERE user_id = ? AND device_id = ?", [user_id, device_id]).is_empty()


func set_google_sub(user_id: String, google_sub: String) -> void:
	exec("UPDATE users SET google_sub = ? WHERE id = ?", [google_sub, user_id])


## Signed out everywhere (and no more notifications there).
func delete_sessions_of(user_id: String) -> void:
	exec("DELETE FROM sessions WHERE user_id = ?", [user_id])
	exec("DELETE FROM push_subs WHERE user_id = ?", [user_id])


# ------------------------------------------------------------- email invites

## Saves the open invite of a member who hasn't joined (replacing an earlier one).
func put_invite(member_id: String, scope: String, token_hash: String, email: String, invited_by: String, expires_at: int) -> void:
	exec("INSERT OR REPLACE INTO invites (member_id, scope, token_hash, email, invited_by, expires_at, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)",
		[member_id, scope, token_hash, email, invited_by, expires_at, _now()])


func delete_invite(member_id: String) -> void:
	exec("DELETE FROM invites WHERE member_id = ?", [member_id])


func invite_by_token(token_hash: String) -> Dictionary:
	return one("SELECT * FROM invites WHERE token_hash = ?", [token_hash])


func invites_to(email: String) -> Array:
	return rows("SELECT * FROM invites WHERE email = ? ORDER BY created_at DESC LIMIT 20", [email])


func invites_in(scope: String) -> Array:
	return rows("SELECT * FROM invites WHERE scope = ?", [scope])


func log_email(kind: String, user_id: String, address: String, scope: String = "") -> int:
	exec("INSERT INTO email_log (kind, user_id, address, scope, sent_at) VALUES (?, ?, ?, ?, ?)", [kind, user_id, address, scope, _now()])
	return int(one("SELECT last_insert_rowid() AS id").get("id", 0))


## One that couldn't be sent doesn't count.
func unlog_email(id: int) -> void:
	exec("DELETE FROM email_log WHERE id = ?", [id])


## How many were sent since then ("" = of any kind, by anyone, to anyone, for any group).
func emails_sent(kind: String, since: int, user_id: String = "", address: String = "", scope: String = "") -> int:
	return int(one("""SELECT COUNT(*) AS n FROM email_log WHERE sent_at > ? AND (? = '' OR kind = ?) AND (? = '' OR user_id = ?)
		AND (? = '' OR address = ?) AND (? = '' OR scope = ?)""", [since, kind, kind, user_id, user_id, address, address, scope, scope]).get("n", 0))


func stop_email(address: String) -> void:
	exec("INSERT OR IGNORE INTO email_stops (address, created_at) VALUES (?, ?)", [address, _now()])


func is_email_stopped(address: String) -> bool:
	return not one("SELECT 1 AS x FROM email_stops WHERE address = ?", [address]).is_empty()


# ------------------------------------------------------------- blobs

func get_blob(sha: String) -> Dictionary:
	return one("SELECT * FROM blobs WHERE sha256 = ?", [sha])


func upsert_pending_blob(sha: String, size: int, mime: String, user_id: String) -> void:
	exec("INSERT OR IGNORE INTO blobs (sha256, size, mime, uploaded_by, complete, created_at) VALUES (?, ?, ?, ?, 0, ?)",
		[sha, size, mime, user_id, _now()])


func complete_blob(sha: String) -> void:
	exec("UPDATE blobs SET complete = 1 WHERE sha256 = ?", [sha])


func delete_blob(sha: String) -> void:
	exec("DELETE FROM blobs WHERE sha256 = ?", [sha])


## The expense's current receipt (or none) replaces whatever it referenced before.
func set_receipt_ref(entity_id: String, scope: String, sha: String) -> void:
	exec("DELETE FROM receipt_refs WHERE entity_id = ?", [entity_id])
	if sha != "":
		exec("INSERT OR IGNORE INTO receipt_refs (sha256, scope, entity_id) VALUES (?, ?, ?)", [sha, scope, entity_id])


func blob_bytes_for(user_id: String) -> int:
	return int(one("SELECT COALESCE(SUM(size), 0) AS n FROM blobs WHERE uploaded_by = ?", [user_id]).get("n", 0))


func pending_blob_count(user_id: String) -> int:
	return int(one("SELECT COUNT(*) AS n FROM blobs WHERE uploaded_by = ? AND complete = 0", [user_id]).get("n", 0))


## Unfinished uploads older than `stale_before`, and finished blobs older than
## `orphan_before` that no expense references.
func stale_blobs(stale_before: int, orphan_before: int) -> Array:
	var out := []
	for r in rows("""SELECT sha256 FROM blobs b WHERE (complete = 0 AND created_at < ?)
		OR (complete = 1 AND created_at < ? AND NOT EXISTS (SELECT 1 FROM receipt_refs r WHERE r.sha256 = b.sha256))""",
		[stale_before, orphan_before]):
		out.append(str(r["sha256"]))
	return out


func blob_visible_to(sha: String, user_id: String) -> bool:
	return not one("""SELECT 1 AS x FROM receipt_refs r JOIN memberships m ON m.scope = r.scope
		WHERE r.sha256 = ? AND m.user_id = ? AND m.active = 1 LIMIT 1""", [sha, user_id]).is_empty()


# ------------------------------------------------------------- push notifications

const PUSH_SUBS_PER_USER := 10


## Saves a device's subscription (keeps each user's newest PUSH_SUBS_PER_USER).
func upsert_push_sub(endpoint: String, user_id: String, auth: String, p256dh: String) -> void:
	exec("""INSERT INTO push_subs (endpoint, user_id, auth, p256dh, last_seen, fails, created_at)
		VALUES (?, ?, ?, ?, (SELECT COALESCE(MAX(id), 0) FROM push_queue), 0, ?)
		ON CONFLICT(endpoint) DO UPDATE SET user_id = excluded.user_id, auth = excluded.auth, p256dh = excluded.p256dh, fails = 0""",
		[endpoint, user_id, auth, p256dh, _now()])
	exec("""DELETE FROM push_subs WHERE user_id = ? AND endpoint NOT IN
		(SELECT endpoint FROM push_subs WHERE user_id = ? ORDER BY created_at DESC LIMIT ?)""", [user_id, user_id, PUSH_SUBS_PER_USER])


func delete_push_sub(endpoint: String) -> void:
	exec("DELETE FROM push_subs WHERE endpoint = ?", [endpoint])


func push_sub(endpoint: String) -> Dictionary:
	return one("SELECT * FROM push_subs WHERE endpoint = ?", [endpoint])


func push_subs_for(user_id: String) -> Array:
	return rows("SELECT * FROM push_subs WHERE user_id = ?", [user_id])


func push_sub_failed(endpoint: String) -> int:
	exec("UPDATE push_subs SET fails = fails + 1 WHERE endpoint = ?", [endpoint])
	return int(push_sub(endpoint).get("fails", 0))


func push_sub_ok(endpoint: String) -> void:
	exec("UPDATE push_subs SET fails = 0 WHERE endpoint = ?", [endpoint])


func queue_push(user_id: String, title: String, body: String, tag: String) -> void:
	exec("INSERT INTO push_queue (user_id, title, body, tag, created_at) VALUES (?, ?, ?, ?, ?)", [user_id, title, body, tag, _now()])


## Messages for a device it hasn't fetched yet (oldest first), marked fetched.
func take_pushes(endpoint: String, limit: int = 10) -> Array:
	var sub := push_sub(endpoint)
	if sub.is_empty():
		return []
	var out := rows("SELECT id, title, body, tag FROM push_queue WHERE user_id = ? AND id > ? ORDER BY id ASC LIMIT ?",
		[str(sub["user_id"]), int(sub["last_seen"]), limit])
	if not out.is_empty():
		exec("UPDATE push_subs SET last_seen = ? WHERE endpoint = ?", [int(out.back()["id"]), endpoint])
	return out


# ------------------------------------------------------------- maintenance

## Drops expired sessions and old op-dedupe records. Re-applying an op whose
## record was pruned is harmless: the merge is idempotent (same stamp, same value).
func prune(op_record_days: int = 30) -> void:
	var now := _now()
	exec("DELETE FROM sessions WHERE expires_at < ?", [now])
	exec("DELETE FROM applied_ops WHERE created_at < ?", [now - op_record_days * 86400])
	exec("DELETE FROM push_queue WHERE created_at < ?", [now - 2 * 86400])
	exec("DELETE FROM invites WHERE expires_at < ?", [now])
	exec("DELETE FROM email_log WHERE sent_at < ?", [now - 2 * 86400])
	exec("DELETE FROM known_devices WHERE seen_at < ?", [now - 365 * 86400])


# ------------------------------------------------------------- backup

## Online backup to a file (used by the nightly backup job).
func backup_to(path: String) -> bool:
	return _db.backup_to(path)


static func _now() -> int:
	return int(Time.get_unix_time_from_system())

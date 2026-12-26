extends RefCounted
## Ordered schema migrations. Each entry is applied once, in a transaction;
## progress is tracked with SQLite's PRAGMA user_version. Never edit an entry
## that has shipped; append a new one instead.

const MIGRATIONS := [
	# 1: initial schema
	"""
	CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
	INSERT INTO meta (key, value) VALUES ('seq', '0');

	CREATE TABLE users (
		id TEXT PRIMARY KEY,
		google_sub TEXT NOT NULL UNIQUE,
		email TEXT NOT NULL,
		display_name TEXT NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX users_email ON users(email);

	CREATE TABLE sessions (
		id TEXT PRIMARY KEY,
		user_id TEXT NOT NULL,
		refresh_hash TEXT NOT NULL UNIQUE,
		prev_hash TEXT,
		device_id TEXT NOT NULL,
		expires_at INTEGER NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX sessions_user ON sessions(user_id);
	CREATE INDEX sessions_prev ON sessions(prev_hash);

	CREATE TABLE scopes (
		scope TEXT PRIMARY KEY,
		created_by TEXT NOT NULL,
		created_at INTEGER NOT NULL
	);

	CREATE TABLE entities (
		id TEXT PRIMARY KEY,
		scope TEXT NOT NULL,
		type TEXT NOT NULL,
		data TEXT NOT NULL,
		clocks TEXT NOT NULL,
		seq INTEGER NOT NULL
	);
	CREATE INDEX entities_scope_seq ON entities(scope, seq);

	CREATE TABLE memberships (
		scope TEXT NOT NULL,
		member_id TEXT NOT NULL,
		user_id TEXT NOT NULL,
		active INTEGER NOT NULL,
		PRIMARY KEY (scope, member_id)
	);
	CREATE INDEX memberships_user ON memberships(user_id, active);

	CREATE TABLE applied_ops (
		op_id TEXT PRIMARY KEY,
		user_id TEXT NOT NULL,
		status TEXT NOT NULL,
		reason TEXT NOT NULL,
		seq INTEGER NOT NULL,
		created_at INTEGER NOT NULL
	);

	CREATE TABLE activity (
		seq INTEGER PRIMARY KEY,
		scope TEXT NOT NULL,
		actor TEXT NOT NULL,
		entity_type TEXT NOT NULL,
		entity_id TEXT NOT NULL,
		kind TEXT NOT NULL,
		summary TEXT NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX activity_scope_seq ON activity(scope, seq);

	CREATE TABLE member_emails (
		scope TEXT NOT NULL,
		member_id TEXT NOT NULL,
		email TEXT NOT NULL,
		PRIMARY KEY (scope, member_id)
	);
	CREATE INDEX member_emails_email ON member_emails(email);

	CREATE TABLE blobs (
		sha256 TEXT PRIMARY KEY,
		size INTEGER NOT NULL,
		mime TEXT NOT NULL,
		uploaded_by TEXT NOT NULL,
		complete INTEGER NOT NULL,
		created_at INTEGER NOT NULL
	);

	CREATE TABLE receipt_refs (
		sha256 TEXT NOT NULL,
		scope TEXT NOT NULL,
		entity_id TEXT NOT NULL,
		PRIMARY KEY (sha256, entity_id)
	);
	CREATE INDEX receipt_refs_scope ON receipt_refs(scope);
	""",

	# 2: usernames (lower-case, unique; NULL until the person picks one)
	"""
	ALTER TABLE users ADD COLUMN username TEXT;
	CREATE UNIQUE INDEX users_username ON users(username);
	""",

	# 3: finding all entities of a type (repeating expenses) without a full scan
	"""
	CREATE INDEX entities_type ON entities(type);
	""",

	# 4: web push notifications: each device's subscription, and the messages
	# waiting for its service worker to fetch (pushes themselves are empty).
	"""
	CREATE TABLE push_subs (
		endpoint TEXT PRIMARY KEY,
		user_id TEXT NOT NULL,
		auth TEXT NOT NULL,
		p256dh TEXT NOT NULL,
		last_seen INTEGER NOT NULL DEFAULT 0,
		fails INTEGER NOT NULL DEFAULT 0,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX push_subs_user ON push_subs(user_id);
	CREATE TABLE push_queue (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		user_id TEXT NOT NULL,
		title TEXT NOT NULL,
		body TEXT NOT NULL,
		tag TEXT NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX push_queue_user ON push_queue(user_id, id);
	""",

	# 5: inviting people to a group by email (see Invites): the open invites,
	# what was sent when (for the limits) and who said "don't email me again".
	# `address` is a keyed hash (Mailer.address_id), not the address.
	"""
	CREATE TABLE invites (
		member_id TEXT PRIMARY KEY,
		scope TEXT NOT NULL,
		token_hash TEXT NOT NULL UNIQUE,
		email TEXT NOT NULL,
		invited_by TEXT NOT NULL,
		expires_at INTEGER NOT NULL,
		created_at INTEGER NOT NULL
	);
	CREATE INDEX invites_email ON invites(email);
	CREATE INDEX invites_scope ON invites(scope);
	CREATE TABLE email_log (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		kind TEXT NOT NULL,
		user_id TEXT NOT NULL,
		address TEXT NOT NULL,
		scope TEXT NOT NULL,
		sent_at INTEGER NOT NULL
	);
	CREATE INDEX email_log_sent ON email_log(sent_at);
	CREATE TABLE email_stops (address TEXT PRIMARY KEY, created_at INTEGER NOT NULL);
	""",

	# 6: signing in with a password (see PasswordAuth): a salted hash of a key
	# the app makes from it, and which devices the account was used on before
	# (so somebody guessing doesn't lock the owner out). An account without
	# Google has "password:<its id>" as google_sub.
	"""
	CREATE TABLE passwords (
		user_id TEXT PRIMARY KEY,
		email TEXT NOT NULL UNIQUE,
		salt TEXT NOT NULL,
		hash TEXT NOT NULL,
		changed_at INTEGER NOT NULL
	);
	CREATE TABLE known_devices (
		user_id TEXT NOT NULL,
		device_id TEXT NOT NULL,
		seen_at INTEGER NOT NULL,
		PRIMARY KEY (user_id, device_id)
	);
	""",
]

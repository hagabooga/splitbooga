class_name Protocol
extends RefCounted
## Wire protocol over WebSocket text frames (JSON).
##   client -> server: {"t":"req", "id":int, "m":method, "p":{...}}
##   server -> client: {"t":"res", "id":int, "ok":true,  "r":{...}}
##                     {"t":"res", "id":int, "ok":false, "e":{"code":..., "msg":...}}
##   server -> client: {"t":"evt", "m":event, "p":{...}}
## Godot's JSON parser returns every number as float, so decode() converts
## integral floats back to int. The protocol never uses fractional numbers.

const VERSION := 1

const PUSH_BATCH := 100
const PULL_PAGE := 500

# Methods
const HELLO := "hello"
const AUTH_GOOGLE_START := "auth.google.start"
const AUTH_GOOGLE_POLL := "auth.google.poll"
const AUTH_DEV := "auth.dev"  # only exists when the server runs with --dev-auth
const PASSWORD_BEGIN := "auth.password.begin"      # {email}: what's needed to seal a password (see PasswordAuth)
const PASSWORD_SIGN_IN := "auth.password.sign_in"  # {email, key_id, sealed}
const PASSWORD_CODE := "auth.password.code"        # {email}: email a code to prove the address
const PASSWORD_SET := "auth.password.set"          # {email, request_id, code, key_id, sealed}: new account or new password
const AUTH_REFRESH := "auth.refresh"
const AUTH_LOGOUT := "auth.logout"
const PROFILE_SET_USERNAME := "profile.set_username"  # online only: usernames are unique
const ACCOUNT_DELETE := "account.delete"              # removes the account and its personal data
const PUSH_SUBSCRIBE := "push.subscribe"              # {endpoint, p256dh, auth}: this device wants notifications
const PUSH_UNSUBSCRIBE := "push.unsubscribe"          # {endpoint}
const REMIND := "group.remind"                        # {scope, member_id}: "please pay me back"
const USERS_SEARCH := "users.search"                  # find people by username prefix
const INVITE := "invite.send"                         # {scope, email, name} or {scope, email, member_id}: email someone an invite to a group
const INVITE_LIST := "invite.list"                    # {token?}: the invites waiting for this account
const INVITE_INFO := "invite.info"                    # {token}: what an invite link is for (no sign-in needed)
const INVITE_ACCEPT := "invite.accept"                # {member_id, token?}
const INVITE_DECLINE := "invite.decline"              # {member_id, token?}
const CLIENT_REPORT := "client.report"                # app errors/steps -> server log (no sign-in needed)
const SYNC_PUSH := "sync.push"
const SYNC_PULL := "sync.pull"
const BLOB_BEGIN := "blob.begin"
const BLOB_CHUNK := "blob.chunk"
const BLOB_END := "blob.end"
const BLOB_GET := "blob.get"

# Events
const EVT_CHANGED := "changed"
const EVT_AUTH_DONE := "auth.done"  # a browser sign-in started on this connection finished
const EVT_INVITES := "invites"      # somebody just invited you: ask for invite.list
const EVT_PROFILE := "profile"      # your account changed on another device: {"user"}

# Per-op push results
const OP_OK := "ok"
const OP_REJECTED := "rejected"
const OP_RETRY := "retry"

const BLOB_CHUNK_BYTES := 48 * 1024


static func encode(msg: Variant) -> String:
	return JSON.stringify(msg)


## Nothing we send nests deeper; a message built to be thousands deep would
## use up the call stack of whoever reads it.
const MAX_DEPTH := 32


## Parses JSON text; returns null on malformed (or absurdly nested) input.
static func decode(text: String, trusted: bool = false) -> Variant:
	if not trusted and _too_deep(text):
		return null
	var json := JSON.new()
	if json.parse(text) != OK:
		return null
	return normalize(json.data)


static func _too_deep(text: String) -> bool:
	if text.count("[") + text.count("{") <= MAX_DEPTH:
		return false
	var depth := 0
	var in_string := false
	var skip := false
	for c in text.to_utf8_buffer():
		if skip:
			skip = false
		elif in_string:
			if c == 0x5C:  # backslash
				skip = true
			elif c == 0x22:
				in_string = false
		elif c == 0x22:  # quote
			in_string = true
		elif c == 0x5B or c == 0x7B:  # [ {
			depth += 1
			if depth > MAX_DEPTH:
				return true
		elif c == 0x5D or c == 0x7D:  # ] }
			depth -= 1
	return false


## Recursively converts integral floats to int (JSON has no int type).
static func normalize(v: Variant) -> Variant:
	match typeof(v):
		TYPE_FLOAT:
			var f: float = v
			if is_finite(f) and f == floorf(f) and absf(f) <= 9007199254740992.0:
				return int(f)
			return f
		TYPE_DICTIONARY:
			var out := {}
			for k in v:
				out[str(k)] = normalize(v[k])
			return out
		TYPE_ARRAY:
			var out := []
			for x in v:
				out.append(normalize(x))
			return out
	return v


## Deterministic string form (sorted keys) for deep equality checks.
static func canonical(v: Variant) -> String:
	return JSON.stringify(v, "", true)


static func req(id: int, method: String, params: Dictionary) -> Dictionary:
	return {"t": "req", "id": id, "m": method, "p": params}


static func ok(id: int, result: Dictionary) -> Dictionary:
	return {"t": "res", "id": id, "ok": true, "r": result}


static func err(id: int, code: String, msg: String = "") -> Dictionary:
	return {"t": "res", "id": id, "ok": false, "e": {"code": code, "msg": msg}}


static func evt(method: String, params: Dictionary) -> Dictionary:
	return {"t": "evt", "m": method, "p": params}

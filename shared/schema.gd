class_name Schema
extends RefCounted
## Entity types, their field groups and value validation. Shared by client and
## server: the client validates before queuing an op, and the server validates
## again (authoritative) before merging it.
##
## Scopes: "g:<group_id>" holds a group and everything in it;
##         "u:<user_id>"  holds that user's private profile.
## Each field listed here is an independent last-writer-wins register.
## An expense's `fin` (amount, currency, payers, split, owed) is ONE register
## so its money can never become internally inconsistent after a merge.

const TYPES := {
	"group": {
		"fields": ["name", "default_currency", "simplify_debts", "deleted"],
		"required": ["name", "default_currency"],
		"immutable": [],
	},
	# People are added by username: a new member names the account (`user_id`,
	# found with users.search), which never changes afterwards. The server keeps
	# `display_name` equal to that person's current username.
	# (`email` only exists on members from before usernames, invited by email.)
	"member": {
		"fields": ["display_name", "email", "user_id", "role", "removed"],
		"required": ["display_name", "user_id"],
		"immutable": ["email", "user_id"],
	},
	# `author`: the member who added it. Only they may change it afterwards
	# (edit, delete, restore), unless they've left the group: see may_change().
	# The server fills it in when a new one comes without; rows from before
	# authors were recorded got theirs from the activity log.
	"expense": {
		"fields": ["fin", "description", "date", "category", "notes", "receipt", "recurring", "author", "deleted"],
		"required": ["fin", "description", "date"],
		"immutable": ["recurring", "author"],
	},
	# A repeating expense: the server adds an expense on every date from
	# `start` (see Recurrence), copying fin/description/category/notes.
	# Changing those affects the ones still to come; `deleted` stops it.
	"recurring": {
		"fields": ["fin", "description", "category", "notes", "every", "start", "author", "deleted"],
		"required": ["fin", "description", "every", "start", "author"],
		"immutable": ["every", "start", "author"],
	},
	"settlement": {
		"fields": ["fin", "date", "notes", "author", "deleted"],
		"required": ["fin", "date"],
		"immutable": ["author"],
	},
	"comment": {
		"fields": ["parent_id", "author", "text", "deleted"],
		"required": ["parent_id", "author", "text"],
		"immutable": ["parent_id", "author"],
	},
	"profile": {
		"fields": ["display_name", "default_currency"],
		"required": ["display_name"],
		"immutable": [],
	},
}

const DEFAULTS := {
	"group": {"simplify_debts": false, "deleted": false},
	"member": {"user_id": null, "role": "member", "removed": false},
	"expense": {"category": "", "notes": "", "receipt": null, "recurring": null, "author": null, "deleted": false},
	"recurring": {"category": "", "notes": "", "deleted": false},
	"settlement": {"notes": "", "author": null, "deleted": false},
	"comment": {"deleted": false},
	"profile": {"default_currency": "USD"},
}

const GROUP_SCOPE_TYPES := ["group", "member", "expense", "settlement", "comment", "recurring"]
const USER_SCOPE_TYPES := ["profile"]
const RECEIPT_MIMES := ["image/jpeg", "image/png", "image/webp"]
const MAX_RECEIPT_BYTES := 5 * 1024 * 1024
const MAX_FIELDS_PER_OP := 16


# ---------------------------------------------------------------- scopes

static func group_scope(group_id: String) -> String:
	return "g:" + group_id


static func user_scope(user_id: String) -> String:
	return "u:" + user_id


static func scope_kind(scope: String) -> String:
	if scope.begins_with("g:"):
		return "g"
	if scope.begins_with("u:"):
		return "u"
	return ""


static func scope_id(scope: String) -> String:
	return scope.substr(2)


static func is_valid_scope(scope: Variant) -> bool:
	return scope is String and scope_kind(scope) != "" and Uuid7.is_valid(scope_id(scope))


static func scope_allows(scope: String, type: String) -> bool:
	match scope_kind(scope):
		"g":
			return GROUP_SCOPE_TYPES.has(type)
		"u":
			return USER_SCOPE_TYPES.has(type)
	return false


# ---------------------------------------------------------------- ops

## Builds an op. `set` maps field -> new value. The caller provides the HLC stamp.
static func make_op(scope: String, type: String, id: String, set: Dictionary, hlc: String) -> Dictionary:
	return {"op_id": Uuid7.generate(), "scope": scope, "type": type, "id": id, "set": set.duplicate(true), "hlc": hlc}


## Structural validation of an op (no database context). "" = valid.
static func validate_op(op: Variant) -> String:
	if not (op is Dictionary):
		return "op_not_object"
	if not Uuid7.is_valid(op.get("op_id")):
		return "bad_op_id"
	if not Uuid7.is_valid(op.get("id")):
		return "bad_entity_id"
	if not is_valid_scope(op.get("scope")):
		return "bad_scope"
	var type: Variant = op.get("type")
	if not (type is String) or not TYPES.has(type):
		return "bad_type"
	if not scope_allows(op.scope, type):
		return "type_not_allowed_in_scope"
	if (type == "group" or type == "profile") and op.id != scope_id(op.scope):
		return "entity_id_must_match_scope"
	if not HLC.is_valid(op.get("hlc")):
		return "bad_hlc"
	var set: Variant = op.get("set")
	if not (set is Dictionary) or set.is_empty() or set.size() > MAX_FIELDS_PER_OP:
		return "bad_set"
	for field in set:
		if not (field is String) or not TYPES[type].fields.has(field):
			return "unknown_field:%s" % str(field)
		var err := validate_field(type, field, set[field])
		if err != "":
			return "%s:%s" % [field, err]
	return ""


# ---------------------------------------------------------------- fields

## Validates a single field value. Returns "" when valid, else an error code.
static func validate_field(type: String, field: String, v: Variant) -> String:
	match type + "." + field:
		"group.name":
			return _str(v, 1, 100)
		"group.default_currency", "profile.default_currency":
			return "" if Currencies.is_valid(v) else "bad_currency"
		"group.simplify_debts", "group.deleted", "member.removed", "expense.deleted", "settlement.deleted", "comment.deleted", "recurring.deleted":
			return "" if v is bool else "not_bool"
		"recurring.fin":
			return validate_expense_fin(v)
		"recurring.description":
			return _str(v, 1, 200)
		"recurring.category":
			return _str(v, 0, 40)
		"recurring.notes":
			return _str(v, 0, 2000)
		"recurring.every":
			return "" if v is String and Recurrence.EVERY.has(v) else "bad_every"
		"recurring.start":
			return "" if is_valid_date(v) else "bad_date"
		"recurring.author", "expense.author", "settlement.author":
			return "" if Uuid7.is_valid(v) else "bad_author"
		"expense.recurring":
			return "" if v == null or Uuid7.is_valid(v) else "bad_recurring"
		"member.display_name", "profile.display_name":
			return _str(v, 1, 60)
		"member.email":
			return "" if v is String and normalize_email(v) == v else "bad_email"
		"member.user_id":
			return "" if v == null or Uuid7.is_valid(v) else "bad_user_id"
		"member.role":
			return "" if v is String and (v == "owner" or v == "member") else "bad_role"
		"expense.fin":
			return validate_expense_fin(v)
		"expense.description":
			return _str(v, 1, 200)
		"expense.date", "settlement.date":
			return "" if is_valid_date(v) else "bad_date"
		"expense.category":
			return _str(v, 0, 40)
		"expense.notes", "settlement.notes":
			return _str(v, 0, 2000)
		"expense.receipt":
			return validate_receipt(v)
		"settlement.fin":
			return validate_settlement_fin(v)
		"comment.parent_id":
			return "" if Uuid7.is_valid(v) else "bad_parent"
		"comment.author":
			return "" if Uuid7.is_valid(v) else "bad_author"
		"comment.text":
			return _str(v, 1, 2000)
	return "unknown_field"


## The fin register must be exactly what SplitCalc.build_fin() would produce
## from its own inputs: canonical ordering and the server-verifiable owed list.
static func validate_expense_fin(v: Variant) -> String:
	if not (v is Dictionary):
		return "not_object"
	if not _has_exact_keys(v, ["amount", "currency", "payers", "split", "owed"]):
		return "bad_keys"
	if not (v.amount is int) or v.amount <= 0 or v.amount > Money.MAX_AMOUNT:
		return "amount_out_of_range"
	if not Currencies.is_valid(v.currency):
		return "bad_currency"
	var perr := SplitCalc.validate_payers(v.amount, v.payers)
	if perr != "":
		return perr
	if not (v.split is Dictionary) or not _has_exact_keys(v.split, ["method", "parts"]):
		return "bad_split"
	var res := SplitCalc.compute(v.amount, v.split)
	if not res.ok:
		return res.error
	var canon := SplitCalc.build_fin(v.amount, v.currency, v.payers, v.split)
	if Protocol.canonical(canon) != Protocol.canonical(v):
		return "fin_not_canonical"
	return ""


static func validate_settlement_fin(v: Variant) -> String:
	if not (v is Dictionary):
		return "not_object"
	if not _has_exact_keys(v, ["from", "to", "amount", "currency"]):
		return "bad_keys"
	if not Uuid7.is_valid(v.from) or not Uuid7.is_valid(v.to) or v.from == v.to:
		return "bad_members"
	if not (v.amount is int) or v.amount <= 0 or v.amount > Money.MAX_AMOUNT:
		return "amount_out_of_range"
	if not Currencies.is_valid(v.currency):
		return "bad_currency"
	return ""


static func validate_receipt(v: Variant) -> String:
	if v == null:
		return ""
	if not (v is Dictionary):
		return "bad_receipt"
	var keys := ["sha256", "mime", "size", "w", "h"]
	if v.has("turns"):
		# How it's shown: quarter turns clockwise (left out when none).
		if not (v.turns is int) or v.turns < 1 or v.turns > 3:
			return "bad_turns"
		keys.append("turns")
	if not _has_exact_keys(v, keys):
		return "bad_receipt"
	if not is_sha256_hex(v.sha256):
		return "bad_sha256"
	if not (v.mime is String) or not RECEIPT_MIMES.has(v.mime):
		return "bad_mime"
	if not (v.size is int) or v.size <= 0 or v.size > MAX_RECEIPT_BYTES:
		return "bad_size"
	if not (v.w is int) or not (v.h is int) or v.w <= 0 or v.h <= 0 or v.w > 10000 or v.h > 10000:
		return "bad_dimensions"
	return ""


## Member ids a field value refers to (must exist in the same scope).
static func member_refs(type: String, field: String, v: Variant) -> Array:
	var out := []
	match type + "." + field:
		"expense.fin", "recurring.fin":
			for p in v.payers:
				out.append(p.m)
			for p in v.split.parts:
				if not out.has(p.m):
					out.append(p.m)
		"settlement.fin":
			out.append(v.from)
			out.append(v.to)
		"comment.author", "recurring.author", "expense.author", "settlement.author":
			out.append(v)
	return out


## Types whose rows only their author may change (`author` field).
const AUTHORED := ["expense", "settlement", "recurring"]


## Whether the member `mine` may change `row` (an expense, payment or
## repeating expense): its author may; anyone in the group may once the
## author has left it (`author_row` is the author's member row, {} if
## unknown), and for rows without an author. Client and server ask the same.
static func may_change(row: Dictionary, mine: String, author_row: Dictionary) -> bool:
	var author: Variant = Merge.value(row, "author")
	if not (author is String) or author == "" or author == mine:
		return true
	return author_row.is_empty() or Merge.value(author_row, "removed") == true


static func required_fields(type: String) -> Array:
	return TYPES[type].required


static func is_immutable(type: String, field: String) -> bool:
	return TYPES[type].immutable.has(field)


static func default_of(type: String, field: String) -> Variant:
	return DEFAULTS.get(type, {}).get(field, null)


# ---------------------------------------------------------------- helpers

static func is_valid_date(v: Variant) -> bool:
	if not (v is String) or v.length() != 10 or v[4] != "-" or v[7] != "-":
		return false
	var y: String = v.substr(0, 4)
	var m: String = v.substr(5, 2)
	var d: String = v.substr(8, 2)
	for c in y + m + d:  # (is_valid_int would let "+1" through)
		if c < "0" or c > "9":
			return false
	var yi := y.to_int()
	var mi := m.to_int()
	var di := d.to_int()
	if yi < 1970 or yi > 2200 or mi < 1 or mi > 12 or di < 1:
		return false
	var days := [31, 29 if _is_leap(yi) else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	return di <= days[mi - 1]


const USERNAME_MIN := 3
const USERNAME_MAX := 20
const USERNAME_RULES := "3-20 characters: letters, numbers, _ or . (start with a letter or number)."


## Lower-cased, trimmed username (a leading "@" is ignored), or "" when it
## breaks the rules: 3-20 of a-z 0-9 _ . starting with a letter or digit,
## no "..", not ending in ".". Usernames are unique ignoring case.
static func normalize_username(v: Variant) -> String:
	var u := username_query(v)
	if u.length() < USERNAME_MIN or u.ends_with(".") or u.contains(".."):
		return ""
	if u[0] == "_" or u[0] == ".":
		return ""
	return u


## A search prefix in username form ("" when it can't match any username).
static func username_query(v: Variant) -> String:
	if not (v is String):
		return ""
	var u: String = v.strip_edges().to_lower().trim_prefix("@")
	if u.is_empty() or u.length() > USERNAME_MAX:
		return ""
	for c in u:
		if not ((c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "_" or c == "."):
			return ""
	return u


## A username made from an email address ("Ann.Lee+x@..." -> "ann.lee"), as a
## first suggestion; "" when nothing usable is left.
static func suggest_username(email: String) -> String:
	var s := ""
	for c in email.get_slice("@", 0).to_lower():
		if (c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "_" or c == ".":
			s += c
		elif c == "+":
			break
	s = s.lstrip("._").left(USERNAME_MAX).rstrip(".")
	while s.contains(".."):
		s = s.replace("..", ".")
	return normalize_username(s)


## Lower-cased, trimmed email, or "" if it does not look like one.
static func normalize_email(email: Variant) -> String:
	if not (email is String):
		return ""
	var e: String = email.strip_edges().to_lower()
	if e.length() < 3 or e.length() > 254 or e.contains(" "):
		return ""
	var at := e.find("@")
	if at <= 0 or at != e.rfind("@") or not e.substr(at + 1).contains(".") or e.ends_with("."):
		return ""
	return e


static func today() -> String:
	return Time.get_date_string_from_system()


static func is_sha256_hex(v: Variant) -> bool:
	if not (v is String) or v.length() != 64:
		return false
	for c in v:
		if not "0123456789abcdef".contains(c):
			return false
	return true


static func _is_leap(y: int) -> bool:
	return (y % 4 == 0 and y % 100 != 0) or y % 400 == 0


static func _str(v: Variant, min_len: int, max_len: int) -> String:
	if not (v is String):
		return "not_string"
	var n: int = v.strip_edges().length()
	if n < min_len:
		return "too_short"
	if v.length() > max_len:
		return "too_long"
	return ""


static func _has_exact_keys(d: Dictionary, keys: Array) -> bool:
	if d.size() != keys.size():
		return false
	for k in keys:
		if not d.has(k):
			return false
	return true

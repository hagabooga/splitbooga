class_name ActivityScreen
extends Screen
## What happened in a group, newest first (from the server's activity log).

var scope := ""
var _list: VBoxContainer


static func make(p_scope: String) -> ActivityScreen:
	var s := ActivityScreen.new()
	s.scope = p_scope
	return s


func build() -> void:
	title = "Activity"
	_list = VBoxContainer.new()
	_list.add_theme_constant_override("separation", 8)
	body.add_child(_list)
	refresh()


func refresh() -> void:
	if not app.is_signed_in():
		return
	rebuild(_list, _fill)


func _fill(list: Container) -> void:
	var items := ledger().activity(scope)
	var shown := 0
	for a in items:
		var text := describe(ledger(), scope, a)
		if text == "":
			continue
		var p := UiKit.panel(12)
		var col := VBoxContainer.new()
		col.add_theme_constant_override("separation", 2)
		p.add_child(col)
		col.add_child(UiKit.label(text, 16))
		col.add_child(UiKit.line(UiKit.format_time(int(a.get("at", 0))), 13))
		list.add_child(p)
		shown += 1
	if shown == 0:
		list.add_child(UiKit.label("Nothing yet. Changes show up here once they've synced.", 16, UiKit.MUTED))
	if ledger().store.pending_count() > 0:
		list.add_child(UiKit.label("%d change(s) of yours will appear after syncing." % ledger().store.pending_count(), 14, UiKit.MUTED))


const SPLIT_WORDS := {"equal": "equally", "exact": "by exact amounts", "percent": "by percentages", "shares": "by shares"}


## One human sentence per activity row ("" = not worth showing). Edits say
## what changed, from what to what (rows from before the server recorded
## that just say what kind of thing changed).
static func describe(l: Ledger, scope: String, a: Dictionary) -> String:
	var actor := l.who_user(scope, str(a.get("actor", "")))
	var s: Dictionary = a.get("summary", {})
	var t := str(s.get("title", ""))
	var fields: Array = s.get("fields", [])
	var changes: Dictionary = s.get("changes", {})
	var money := Money.format(int(s.amount), str(s.currency)) if s.has("amount") and s.has("currency") else ""
	match str(a.get("type")):
		"expense":
			match str(a.get("kind")):
				"create":
					return "%s added \"%s\" (%s%s)." % [actor, t, money, ", repeating" if s.get("repeat", false) else ""]
				"delete":
					return "%s deleted \"%s\" (%s)." % [actor, t, money]
				"restore":
					return "%s restored \"%s\" (%s)." % [actor, t, money]
				_:
					var what := change_list(l, scope, changes)
					if what != "":
						return "%s edited \"%s\": %s." % [actor, t, what]
					if fields.has("fin"):
						return "%s changed the amount or split of \"%s\" (now %s)." % [actor, t, money]
					return "%s edited \"%s\"." % [actor, t]
		"settlement":
			var from_name := l.who(scope, str(s.get("from", "")))
			var to_name := UiKit.obj(l.who(scope, str(s.get("to", ""))))
			var payment := "%s paid %s %s" % [from_name, to_name, money]
			match str(a.get("kind")):
				"create":
					# Someone else may record it (e.g. the one who got the money).
					return payment + ("." if actor == from_name else " (recorded by %s)." % UiKit.obj(actor))
				"delete":
					return "%s deleted a payment (%s)." % [actor, payment]
				"restore":
					return "%s restored a payment (%s)." % [actor, payment]
				_:
					var what := change_list(l, scope, changes)
					return "%s edited a payment (%s)%s." % [actor, payment, ": " + what if what != "" else ""]
		"member":
			match str(a.get("kind")):
				"create":
					# The group creator adding themselves is covered by "created the group".
					var m := l.store.get_row(str(a.get("id", "")))
					if not m.is_empty() and Merge.value(m, "user_id") == a.get("actor"):
						return ""
					return "%s added %s." % [actor, t]
				"delete":
					return "%s removed %s." % [actor, t] if actor != t else "%s left the group." % t
				"restore":
					return "%s added %s back." % [actor, t]
				_:
					if fields.has("user_id"):
						return "%s joined." % t if actor.to_lower() == t.to_lower() else "%s joined (added as %s)." % [actor, t]
					if changes.has("role"):
						return "%s made %s %s." % [actor, UiKit.obj(t), "the group's owner" if changes.role[1] == "owner" else "a member"]
					return ""
		"group":
			match str(a.get("kind")):
				"create":
					return "%s created the group \"%s\"." % [actor, t]
				"delete":
					return "%s deleted the group." % actor
				"restore":
					return "%s restored the group." % actor
				_:
					var parts := []
					if changes.has("name"):
						parts.append("renamed the group from \"%s\" to \"%s\"" % changes.name)
					elif fields.has("name"):
						parts.append("renamed the group to \"%s\"" % t)
					if changes.has("default_currency"):
						parts.append("changed the default currency from %s to %s" % changes.default_currency)
					elif fields.has("default_currency"):
						parts.append("changed the default currency")
					if changes.has("simplify_debts"):
						parts.append("turned simplify debts %s" % ("on" if changes.simplify_debts[1] else "off"))
					elif fields.has("simplify_debts"):
						parts.append("changed the simplify-debts setting")
					return "%s %s." % [actor, _and(parts)] if not parts.is_empty() else ""
		"reminder":
			var whom := l.who(scope, str(s.get("member", "")))
			return "%s reminded %s to pay %s." % [actor, "you" if whom == "You" else whom, s.get("owed", "")]
		"recurring":
			match str(a.get("kind")):
				"create":
					return "%s set up \"%s\" (%s) to repeat every %s." % [actor, t, money, s.get("every", "")]
				"delete":
					return "%s stopped \"%s\" from repeating." % [actor, t]
				"restore":
					return "%s started \"%s\" repeating again." % [actor, t]
				_:
					var what := change_list(l, scope, changes)
					if what != "":
						return "%s changed the repeating \"%s\" from now on: %s." % [actor, t, what]
					return "%s changed the repeating \"%s\" (now %s)." % [actor, t, money]
		"comment":
			var parent := l.store.get_row(str(s.get("parent_id", "")))
			var on := ""
			if not parent.is_empty():
				on = " on \"%s\"" % Merge.value(parent, "description") if parent.type == "expense" else " on a payment"
			match str(a.get("kind")):
				"create":
					return "%s commented%s: \"%s\"" % [actor, on, t]
				"delete":
					return "%s deleted a comment%s." % [actor, on]
				"restore":
					return "%s put back a comment%s." % [actor, on]
				_:
					return "%s edited a comment%s." % [actor, on]
	return ""


## What an edit changed, in words: "amount from $10.00 to $12.00, date from
## Dec 3 to Dec 4, receipt photo added" ("" when there's nothing to say).
## `changes` is the server's {field: [before, after]}.
static func change_list(l: Ledger, scope: String, changes: Dictionary) -> String:
	var parts := []
	for f in ["description", "fin", "date", "category", "notes", "receipt", "text"]:
		if not changes.has(f):
			continue
		var was: Variant = changes[f][0]
		var now: Variant = changes[f][1]
		match f:
			"description":
				parts.append("renamed from \"%s\"" % str(was))
			"fin":
				parts.append_array(_fin_changes(l, scope, was, now))
			"date":
				parts.append("date from %s to %s" % [UiKit.short_date(str(was)), UiKit.short_date(str(now))])
			"category":
				parts.append("category from %s to %s" % [str(was) if str(was) != "" else "none", str(now) if str(now) != "" else "none"])
			"notes":
				parts.append("notes added" if str(was) == "" else ("notes removed" if str(now) == "" else "notes changed"))
			"receipt":
				if was is Dictionary and now is Dictionary and was.get("photo") == now.get("photo"):
					parts.append("receipt photo turned")
				else:  # (older rows say true/false)
					parts.append("receipt photo " + ("replaced" if was and now else ("added" if now else "removed")))
			"text":
				parts.append("text changed")
	return ", ".join(parts)


## "a", "a and b", "a, b and c".
static func _and(parts: Array) -> String:
	if parts.size() <= 1:
		return "".join(parts)
	return ", ".join(parts.slice(0, -1)) + " and " + str(parts.back())


static func _fin_changes(l: Ledger, scope: String, was: Variant, now: Variant) -> Array:
	if not (was is Dictionary and now is Dictionary):
		return ["amount or split"]
	var out := []
	if was.get("amount") != now.get("amount") or was.get("currency") != now.get("currency"):
		out.append("amount from %s to %s" % [Money.format(int(was.amount), str(was.currency)), Money.format(int(now.amount), str(now.currency))])
	if now.has("from") and (was.get("from") != now.from or was.get("to") != now.to):
		out.append("now %s paid %s" % [l.who(scope, str(now.from)), UiKit.obj(l.who(scope, str(now.to)))])
	if now.has("split"):
		if was.get("split") != now.split:
			out.append("split %s instead of %s" % [SPLIT_WORDS.get(now.split, "differently"), SPLIT_WORDS.get(was.get("split"), "before")])
		elif was.get("people") != now.get("people"):
			out.append("shared by %d people instead of %d" % [int(now.people), int(was.get("people", 0))])
		elif out.is_empty():
			out.append("who paid or the shares")
	return out

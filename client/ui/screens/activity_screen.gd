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


## One human sentence per activity row ("" = not worth showing).
static func describe(l: Ledger, scope: String, a: Dictionary) -> String:
	var actor := l.who_user(scope, str(a.get("actor", "")))
	var s: Dictionary = a.get("summary", {})
	var t := str(s.get("title", ""))
	var fields: Array = s.get("fields", [])
	var money := Money.format(int(s.amount), str(s.currency)) if s.has("amount") and s.has("currency") else ""
	match str(a.get("type")):
		"expense":
			match str(a.get("kind")):
				"create":
					return "%s added \"%s\" (%s)." % [actor, t, money]
				"delete":
					return "%s deleted \"%s\"." % [actor, t]
				"restore":
					return "%s restored \"%s\"." % [actor, t]
				_:
					if fields.has("fin"):
						return "%s changed the amount or split of \"%s\" (now %s)." % [actor, t, money]
					return "%s edited \"%s\"." % [actor, t]
		"settlement":
			var from_name := l.who(scope, str(s.get("from", "")))
			var to_name := UiKit.obj(l.who(scope, str(s.get("to", ""))))
			match str(a.get("kind")):
				"create":
					return "%s paid %s %s." % [from_name, to_name, money]
				"delete":
					return "%s deleted a payment (%s paid %s %s)." % [actor, from_name, to_name, money]
			return ""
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
						return "%s joined." % t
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
					if fields.has("name"):
						return "%s renamed the group to \"%s\"." % [actor, t]
					if fields.has("simplify_debts"):
						return "%s changed the simplify-debts setting." % actor
					if fields.has("default_currency"):
						return "%s changed the default currency." % actor
					return ""
		"reminder":
			var whom := l.who(scope, str(s.get("member", "")))
			return "%s reminded %s to pay %s." % [actor, "you" if whom == "You" else whom, s.get("owed", "")]
		"recurring":
			match str(a.get("kind")):
				"create":
					return "%s set up \"%s\" (%s) to repeat every %s." % [actor, t, money, s.get("every", "")]
				"delete":
					return "%s stopped \"%s\" from repeating." % [actor, t]
				_:
					return "%s changed the repeating \"%s\" (now %s)." % [actor, t, money]
		"comment":
			if str(a.get("kind")) == "create":
				var parent := l.store.get_row(str(s.get("parent_id", "")))
				var on := " on \"%s\"" % Merge.value(parent, "description") if not parent.is_empty() and parent.type == "expense" else ""
				return "%s commented%s: \"%s\"" % [actor, on, t]
	return ""

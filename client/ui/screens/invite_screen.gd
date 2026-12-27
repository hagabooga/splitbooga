class_name InviteScreen
extends Screen
## Invites someone to a group by email: a new person (name + address), or one
## who was invited before and hasn't joined (address only). While a group is
## being made it only takes down who to invite (for_new_group).

var scope := ""
var member_id := ""     # "" = someone new
var first_email := ""   # typed in the people search already
var _collect := Callable()  # func(name, email) -> String: "" or what's wrong
var _name: LineEdit
var _email: LineEdit
var _send: Button


static func make(p_scope: String, p_member_id: String = "", p_email: String = "") -> InviteScreen:
	var s := InviteScreen.new()
	s.scope = p_scope
	s.member_id = p_member_id
	s.first_email = p_email
	return s


static func for_new_group(collect: Callable, p_email: String = "") -> InviteScreen:
	var s := make("", "", p_email)
	s._collect = collect
	return s


func is_form() -> bool:
	return true


func build() -> void:
	title = "Invite by email"
	var who := str(Merge.value(ledger().store.get_row(member_id), "display_name")) if member_id != "" else ""
	if member_id == "":
		_name = UiKit.line_edit("e.g. Sam")
		_name.max_length = 60
		body.add_child(UiKit.field("Their name", _name))
	else:
		body.add_child(UiKit.label("Invite %s again. The link in the earlier email stops working." % who, 16))
	_email = UiKit.email_edit("name@example.com")
	_email.text = first_email
	_email.max_length = 254
	_email.text_submitted.connect(func(_t): _go())
	body.add_child(UiKit.field("Their email address", _email))
	if _collect.is_valid():
		body.add_child(UiKit.label("The invite is sent when you create the group.", 16))
	body.add_child(UiKit.label("They get one email from Boogawise with your username, the group's name and a link to join. The group sees the name, never the address.", 14, UiKit.MUTED))
	body.add_child(error_slot())
	_send = UiKit.button("Add" if _collect.is_valid() else "Send invite", true)
	_send.pressed.connect(_go)
	body.add_child(_send)
	if member_id == "":
		body.add_child(UiKit.label("You can add expenses with them right away: what they owe is waiting when they join.", 14, UiKit.MUTED))
	UiKit.autofocus(_name if _name else _email)


## Keeps what was typed when the colours change.
func restyle() -> void:
	var typed := _name.text if _name else ""
	first_email = _email.text
	super()
	if _name:
		_name.text = typed


func refresh() -> void:
	if not _collect.is_valid() and app.is_signed_in() and ledger().group(scope).is_empty():
		nav.pop_to_root.call_deferred()


func _go() -> void:
	if _send.disabled:
		return
	var who := _name.text.strip_edges() if _name else ""
	if _name and who == "":
		show_error("Type their name, so the group knows who it is.")
		return
	if Schema.normalize_email(_email.text) == "":
		show_error(friendly("bad_email"))
		return
	if _collect.is_valid():
		var wrong: String = _collect.call(who, _email.text.strip_edges())
		if wrong != "":
			show_error(friendly(wrong))
		else:
			nav.pop()
		return
	show_error("")
	_send.disabled = true
	_send.text = "Sending…"
	var address := _email.text.strip_edges()
	var r: Dictionary = await app.invite_by_email(scope, address, who, member_id)
	if not is_instance_valid(self) or not is_inside_tree() or nav.current() != self:
		return
	_send.disabled = false
	_send.text = "Send invite"
	if not r.ok:
		show_error(friendly(r.error))
	elif r.sent:
		nav.toast("Invite sent to %s." % address, 5.0, "wave")
		nav.pop()
	else:
		# They're in the group now: trying again is for that same person.
		member_id = r.member_id
		first_email = address
		_name = null
		restyle()
		show_error(friendly(r.problem))

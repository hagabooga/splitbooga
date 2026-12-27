class_name ProfileSetupScreen
extends Screen
## Right after creating an account: pick a username (people find you by it
## when adding you to a group). Shown until the account has one; the shell
## moves on to the groups screen by itself once it's saved.

var _name: LineEdit
var _save: Button


func is_form() -> bool:
	return true


func build() -> void:
	app.trace("ui: building the username screen")
	title = "Your profile"
	body.add_child(UiKit.spacer(8))
	body.add_child(UiKit.label("Choose a username", 26))
	body.add_child(UiKit.label("Friends find you by your username when they add you to a group. You can change it later in Account.", 16, UiKit.MUTED))
	_name = UiKit.username_edit("e.g. alex_k", Schema.suggest_username(str(app.session.user.get("email", ""))))
	_name.text_submitted.connect(func(_t): _submit())
	body.add_child(UiKit.field("Username", _name))
	body.add_child(UiKit.label(Schema.USERNAME_RULES, 14, UiKit.MUTED))
	body.add_child(error_slot())
	_save = UiKit.button("Continue", true)
	_save.pressed.connect(_submit)
	body.add_child(_save)
	body.add_child(UiKit.spacer(24))
	body.add_child(UiKit.line("Signed in as " + str(app.session.user.get("email", "")), 14))
	var out := UiKit.link_button("Use a different account", UiKit.DANGER)
	out.pressed.connect(func(): app.sign_out())
	body.add_child(out)
	_name.caret_column = _name.text.length()
	UiKit.autofocus(_name)
	app.trace("ui: username screen built")


func _submit() -> void:
	if _save.disabled:
		return
	_save.disabled = true
	_save.text = "Saving…"
	show_error("")
	var r: Dictionary = await app.set_username(_name.text)
	if not is_instance_valid(self) or is_queued_for_deletion():
		return  # saved: the shell already moved on
	_save.disabled = false
	_save.text = "Continue"
	if not r.ok:
		show_error(friendly(r.error))

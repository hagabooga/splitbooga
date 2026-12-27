class_name Screen
extends ScrollContainer
## Base for every screen. The shell (app_ui.gd) sets `app` and `nav`, adds
## the screen to the tree, then calls build() once. refresh() runs when local
## data changes (edits, sync) and when the screen is shown again after a pop.

var app: ClientApp
var nav: Node   # the shell: push(), pop(), pop_to_root(), replace(), update_bar()
var title := ""
var body: VBoxContainer
var _error: Label
var _pad: MarginContainer


func _init() -> void:
	horizontal_scroll_mode = SCROLL_MODE_DISABLED
	size_flags_vertical = SIZE_EXPAND_FILL
	size_flags_horizontal = SIZE_EXPAND_FILL
	_pad = MarginContainer.new()
	_pad.size_flags_horizontal = SIZE_EXPAND_FILL
	for side in ["left", "right", "top", "bottom"]:
		_pad.add_theme_constant_override("margin_" + side, 16)
	add_child(_pad)
	body = VBoxContainer.new()
	body.size_flags_horizontal = SIZE_EXPAND_FILL
	body.add_theme_constant_override("separation", 12)
	_pad.add_child(body)


## Build the UI (called once, after app/nav are set and the node is in the tree).
func build() -> void:
	pass


## Local data changed, or the screen became visible again.
func refresh() -> void:
	pass


## Back was pressed on this screen (it's about to go): the moment to hand
## something to the screen below. Not called on sign-out.
func closing() -> void:
	pass


## Whether leaving this screen now would lose something: always for forms (they
## override this), otherwise once something was typed in a field. A new version
## of the web app waits for that before it reloads the page.
func is_form() -> bool:
	return _typed_in(self)


static func _typed_in(n: Node) -> bool:
	if n is LineEdit or n is TextEdit:
		if not n.has_meta("first_text"):
			n.set_meta("first_text", n.text)
		return n.text != n.get_meta("first_text")
	for c in n.get_children():
		if _typed_in(c):
			return true
	return false


## A question (confirm(), alert()...) is open on this screen.
func has_dialog() -> bool:
	return get_children().any(func(n: Node) -> bool: return n is Window and n.visible)


## The colours changed (Account > Theme): builds the screen again in the new
## ones, in place and scrolled where it was. A screen holding typed-in values
## that build() wouldn't bring back keeps them by overriding this.
func restyle() -> void:
	var keep := scroll_vertical
	clear(body)
	_error = null
	build()
	set_deferred("scroll_vertical", keep)


## Optional top-bar button: {"text": String, "fn": Callable}, or {}.
func action() -> Dictionary:
	return {}


func ledger() -> Ledger:
	return app.ledger


## Whether the mascot stays in view on this screen (a full-screen photo: no).
func wants_mascot() -> bool:
	return true


## Extra room at the end, so the last things can be scrolled clear of the mascot.
func set_bottom_room(px: float) -> void:
	_pad.add_theme_constant_override("margin_bottom", 16 + int(px))


## Tells the mascot what just happened: "cheer", "sad", "pout", ... (see Mascot).
func react(mood: String) -> void:
	if nav and is_instance_valid(nav) and nav.has_method("mascot"):
		nav.mascot(mood)


func clear(c: Node) -> void:
	for ch in c.get_children():
		c.remove_child(ch)
		ch.queue_free()


## An error label placed where it's called; show_error() writes to it.
func error_slot() -> Label:
	_error = UiKit.label("", 15, UiKit.DANGER)
	return _error


func show_error(text: String) -> void:
	if _error and is_instance_valid(_error):
		_error.text = text


## Rebuilds `c` with `fill` while keeping the scroll position.
func rebuild(c: Node, fill: Callable) -> void:
	var keep := scroll_vertical
	clear(c)
	fill.call(c)
	set_deferred("scroll_vertical", keep)


func confirm(title_text: String, message: String, ok_text: String, on_ok: Callable) -> void:
	var dlg := ConfirmationDialog.new()
	dlg.title = title_text
	dlg.dialog_text = message
	dlg.ok_button_text = ok_text
	dlg.dialog_autowrap = true
	dlg.min_size = Vector2i(320, 0)
	dlg.confirmed.connect(on_ok)
	dlg.visibility_changed.connect(func():
		if not dlg.visible:
			dlg.queue_free())
	add_child(dlg)
	dlg.popup_centered()


## A message with just an OK button.
func alert(title_text: String, message: String) -> void:
	var dlg := AcceptDialog.new()
	dlg.title = title_text
	dlg.dialog_text = message
	dlg.dialog_autowrap = true
	dlg.min_size = Vector2i(320, 0)
	dlg.visibility_changed.connect(func():
		if not dlg.visible:
			dlg.queue_free())
	add_child(dlg)
	dlg.popup_centered()


## Sends a "please pay me back" for one member and says how it went (toast).
func send_reminder(scope: String, member_id: String) -> void:
	var who_name := ledger().who(scope, member_id)
	var r: Dictionary = await app.remind(scope, member_id)
	if nav and is_instance_valid(nav):
		nav.toast(("Reminded %s (%s)." % [who_name, r.owed]) if r.ok else friendly(r.error), 5.0, "wave" if r.ok else "pout")


## A confirmation that needs `must_type` typed in (ignoring case and spaces
## at the ends) before its button works: for actions that can't be taken back
## lightly, and immune to an accidental double tap.
func confirm_typed(title_text: String, message: String, must_type: String, ok_text: String, on_ok: Callable) -> void:
	var dlg := ConfirmationDialog.new()
	dlg.title = title_text
	dlg.ok_button_text = ok_text
	dlg.min_size = Vector2i(320, 0)
	var col := VBoxContainer.new()
	col.add_theme_constant_override("separation", 10)
	var msg := UiKit.label(message, 16)
	msg.custom_minimum_size.x = 300
	col.add_child(msg)
	var edit := UiKit.line_edit("Type it here")
	col.add_child(edit)
	dlg.add_child(col)
	var ok := dlg.get_ok_button()
	UiKit.style_danger(ok)
	ok.disabled = true
	var wanted := loose_text(must_type)
	UiKit.on_text_change(edit, func(t: String): ok.disabled = loose_text(t) != wanted)
	dlg.confirmed.connect(func():
		if loose_text(edit.text) == wanted:
			on_ok.call())
	dlg.visibility_changed.connect(func():
		if not dlg.visible:
			dlg.queue_free())
	add_child(dlg)
	dlg.popup_centered()


## For comparing typed text: lower case, spaces at the ends dropped, runs of
## spaces (including a phone keyboard's non-breaking ones) as one.
static func loose_text(s: String) -> String:
	var words := s.replace(char(0xA0), " ").to_lower().split(" ", false)
	return " ".join(words)


## Human message for a Ledger/ClientApp error code.
static func friendly(code: String) -> String:
	match code:
		"offline":
			return "You're offline. This needs a connection."
		"bad_email":
			return "That doesn't look like an email address."
		"already_in_group":
			return "That person is already in this group."
		"has_balance":
			return "They still owe or are owed money in this group. Settle up first."
		"google_not_configured":
			return "Google sign-in isn't configured on the server."
		"not_a_member":
			return "You're not a member of this group."
		"bad_members":
			return "Pick two different people."
		"amount_out_of_range":
			return "Enter an amount."
		"group_full":
			return "This group has reached its member limit."
		"quota_exceeded":
			return "You've reached your photo storage limit."
		"rate_limited":
			return "Too many requests. Please wait a moment."
		"forbidden", "unknown_scope":
			return "You no longer have access to that group."
		"unknown_member":
			return "Someone in this change is no longer in the group."
		"bad_username":
			return "That username isn't allowed. " + Schema.USERNAME_RULES
		"username_taken":
			return "That username is taken. Try another one."
		"unknown_user", "bad_user":
			return "That account wasn't found. Search for them again."
		"email_not_supported":
			return "Add people by their username (update the app)."
		"owner_only":
			return "Only the person who created this group can do that."
		"not_author", "author_immutable", "author_must_be_self":
			return "Only the person who added it can change it."
		"invite_gone":
			return "This invite has run out or was already used. Ask for a new one."
		"already_invited":
			return "Somebody in this group already has that address. See People."
		"already_listed":
			return "That address is on the list already."
		"invited_recently":
			return "That address was already invited today. Try again tomorrow."
		"invite_limit":
			return "You've sent today's maximum of invites. Try again tomorrow."
		"invite_limit_all":
			return "Boogawise has sent all the emails it can for today. Try again tomorrow."
		"email_stopped":
			return "That person asked not to get emails from Boogawise. Ask for their username instead."
		"wrong_login":
			return "That email address and password don't match. No password yet? Choose \"Forgot your password?\" to make one, or use Google."
		"too_many_tries":
			return "Too many wrong tries. Wait 15 minutes, or choose \"Forgot your password?\"."
		"too_many_codes":
			return "Too many codes were asked for. Try again later."
		"wrong_code":
			return "That's not the code from the email. Check it and try again."
		"code_expired":
			return "That code doesn't work any more. Send another one."
		"code_not_sent":
			return "The email couldn't be sent. Try again in a moment."
		"passwords_off":
			return "This server only has Google sign-in."
		"try_again":
			return "That didn't work. Please try again."
		"password_too_short":
			return "Use at least %d characters." % PasswordKey.MIN_LENGTH
		"password_too_long":
			return "Use at most %d characters." % PasswordKey.MAX_LENGTH
		"password_too_easy":
			return "That password is easy to guess. Try a few unrelated words."
		"email_not_configured":
			return "This server can't send emails."
		"email_failed":
			return "They're in the group, but the email couldn't be sent. Try again in a moment."
		"not_synced":
			return "This group hasn't synced yet. Try again in a moment."
		"nothing_owed":
			return "They don't owe you anything in this group right now."
		"reminded_recently":
			return "You've already reminded them today."
	if code.begins_with("bad_email:"):
		return "\"%s\" doesn't look like an email address." % code.substr(10)
	if code.begins_with("name:") or code.begins_with("description:"):
		return "Please fill in a name."
	return "Something went wrong (%s)." % code

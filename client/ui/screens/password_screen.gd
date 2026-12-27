class_name PasswordScreen
extends Screen
## Everything with a password: signing in with one, making an account with one,
## choosing a new one ("forgot"), and changing or adding one while signed in.
## All but the first go the same way: a code by email proves the address, then
## the password is chosen.

const IN := "in"
const NEW := "new"
const FORGOT := "forgot"
const CHANGE := "change"

var mode := IN
var request_id := ""      # a code was sent: this is which one
var address := ""         # ...and where to
var _email: LineEdit
var _code: LineEdit
var _password: LineEdit
var _go_button: Button
var _busy := false


static func make(p_mode: String, email: String = "") -> PasswordScreen:
	var s := PasswordScreen.new()
	s.mode = p_mode
	s.address = email
	return s


func is_form() -> bool:
	return true


func build() -> void:
	title = {IN: "Sign in", NEW: "Create an account", FORGOT: "New password", CHANGE: "Password"}[mode]
	_code = null
	_password = null
	if mode == IN:
		_email_field()
		_password_field("Password")
		body.add_child(error_slot())
		_main_button("Sign in", _sign_in)
		var forgot := UiKit.link_button("Forgot your password?")
		forgot.pressed.connect(func(): _switch(FORGOT))
		body.add_child(forgot)
		var fresh := UiKit.link_button("New here? Create an account")
		fresh.pressed.connect(func(): _switch(NEW))
		body.add_child(fresh)
		UiKit.autofocus(_email if address == "" else _password)
	elif request_id == "":
		body.add_child(UiKit.label({
			NEW: "First we check that the address is yours: you get an email with a code.",
			FORGOT: "We email you a code, then you choose a new password. This works too if you've only signed in with Google so far.",
			CHANGE: "We email you a code, then you choose your password. Every other device is signed out."}[mode], 16))
		_email_field()
		_email.editable = mode != CHANGE
		body.add_child(error_slot())
		_main_button("Email me a code", _send_code)
		if mode == NEW:
			var have := UiKit.link_button("I have an account already")
			have.pressed.connect(func(): _switch(IN))
			body.add_child(have)
		UiKit.autofocus(_email if mode != CHANGE else _go_button)
	else:
		body.add_child(UiKit.label("We sent a code to %s. It works for 10 minutes. Nothing there? Look in the spam folder too." % address, 16))
		_code = UiKit.line_edit("1234 5678")
		_code.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_NUMBER
		_code.max_length = 12
		body.add_child(UiKit.field("Code from the email", _code))
		_password_field("Choose a password")
		body.add_child(UiKit.label("At least %d characters. A few unrelated words are easy to remember and hard to guess." % PasswordKey.MIN_LENGTH, 14, UiKit.MUTED))
		body.add_child(error_slot())
		_main_button("Create account" if mode == NEW else "Save password", _set_password)
		var again := UiKit.link_button("Send another code")
		again.pressed.connect(func():
			if not _busy:
				_send_code())
		body.add_child(again)
		if mode != CHANGE:
			var other := UiKit.link_button("Use another address")
			other.pressed.connect(func(): _switch(mode))
			body.add_child(other)
		UiKit.autofocus(_code)
	if _password:
		body.add_child(UiKit.label("Your password stays on this device. Boogawise only gets a scrambled proof of it, so nobody on the way, and not even we, can read it.", 14, UiKit.MUTED))


func _email_field() -> void:
	_email = UiKit.email_edit("name@example.com")
	_email.text = address
	_email.max_length = 254
	_email.text_submitted.connect(func(_t): _go_button.pressed.emit())
	body.add_child(UiKit.field("Your email address", _email))


func _password_field(label: String) -> void:
	_password = UiKit.line_edit("")
	_password.secret = true
	_password.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	_password.max_length = PasswordKey.MAX_LENGTH + 1  # (one more than allowed: "too long" is said, not cut off)
	_password.text_submitted.connect(func(_t): _go_button.pressed.emit())
	body.add_child(UiKit.field(label, _password))
	var show := CheckButton.new()
	show.text = "Show the password"
	show.custom_minimum_size.y = 48
	show.toggled.connect(func(on: bool): _password.secret = not on)
	body.add_child(show)


func _main_button(text: String, fn: Callable) -> void:
	_go_button = UiKit.button(text, true)
	_go_button.pressed.connect(func():
		if not _busy:
			fn.call())
	body.add_child(_go_button)


## Keeps what was typed when the colours change.
func restyle() -> void:
	if request_id == "":
		address = _email.text
	var code := _code.text if _code else ""
	var password := _password.text if _password else ""
	super()
	if _code:
		_code.text = code
	if _password:
		_password.text = password
	if _busy:
		_go_button.disabled = true


func _switch(to: String) -> void:
	if _busy:
		return
	if request_id == "" and _email:
		address = _email.text
	request_id = ""
	mode = to
	_again()


func _again() -> void:
	clear(body)
	_error = null
	build()
	nav.update_bar()


## Runs `fn` with the button saying so. Returns its result, or {} when this
## screen is gone (signed in, or left) by the time it's done.
func _while(text: String, fn: Callable) -> Dictionary:
	show_error("")
	_busy = true
	var before := _go_button.text
	_go_button.disabled = true
	_go_button.text = text
	var r: Dictionary = await fn.call()
	if not is_instance_valid(self) or not is_inside_tree() or is_queued_for_deletion():
		return {}
	_busy = false
	_go_button.disabled = false
	_go_button.text = before
	return r


func _sign_in() -> void:
	address = _email.text.strip_edges()
	if Schema.normalize_email(address) == "":
		show_error(friendly("bad_email"))
		return
	if _password.text == "":
		show_error("Type your password.")
		return
	var typed := _password.text
	var r := await _while("Checking…", func(): return await app.sign_in_with_password(address, typed))
	if not r.is_empty() and not r.ok:
		show_error(friendly(r.error))


func _send_code() -> void:
	if request_id == "":
		address = _email.text.strip_edges()
	if Schema.normalize_email(address) == "":
		show_error(friendly("bad_email"))
		return
	var r := await _while("Sending…", func(): return await app.email_code(address))
	if r.is_empty():
		return
	if not r.ok:
		show_error(friendly(r.error))
		return
	var resent := request_id != ""
	request_id = r.request_id
	if resent:
		_code.text = ""
		nav.toast("Another code is on its way. The earlier one still works too.", 5.0)
	else:
		_again()


func _set_password() -> void:
	var code := ""
	for c in _code.text:
		if c >= "0" and c <= "9":
			code += c
	if code.length() != PasswordKey.CODE_DIGITS:
		show_error("Type the %d digits from the email." % PasswordKey.CODE_DIGITS)
		return
	var problem := PasswordKey.problem(_password.text, address)
	if problem != "":
		show_error(friendly("password_" + problem))
		return
	var typed := _password.text
	var shell := nav  # (this screen is gone once it worked)
	var how := mode
	var r := await _while("Saving…", func():
		var got: Dictionary = await app.set_password(address, request_id, code, typed)
		if got.ok and got.existed:
			shell.toast("There was an account with this address already: you're signed in to it, and the new password works from now on." if how == NEW \
				else "Password saved. Every other device was signed out.", 7.0, "wave")
		return got)
	if not r.is_empty() and not r.ok:
		show_error(friendly(r.error))

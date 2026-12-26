class_name SignInScreen
extends Screen
## Signing in with Google, or with an email address and a password
## (PasswordScreen). Plus a developer sign-in when the server allows it.

var _content: VBoxContainer
var _dev_email: LineEdit
var _dev_name: LineEdit
var _wait_status: Label   # live "checking with the server" line while waiting for Google
var _showing_wait := false


func build() -> void:
	title = "Boogawise"
	_content = VBoxContainer.new()
	_content.add_theme_constant_override("separation", 12)
	body.add_child(_content)
	if not app.sign_in_progress.is_connected(_on_progress):  # (build() runs again on a theme change)
		app.sign_in_progress.connect(_on_progress)
	refresh()


func _process(_delta: float) -> void:
	if not visible or app.is_signed_in():
		return
	if app.sign_in_pending() != _showing_wait:
		refresh()  # picked up from another tab, or finished/dropped without us hearing about it
		return
	if not _showing_wait:
		return
	if _wait_status == null or not is_instance_valid(_wait_status):
		return
	var s := "Connecting to the server…"
	if app.sync.is_online():
		var chk: Dictionary = app.login_check
		if int(chk.at_ms) == 0:
			s = "Connected. Checking…"
		else:
			var ago := (Time.get_ticks_msec() - int(chk.at_ms)) / 1000
			s = "Connected. Checked %ds ago: %s" % [ago, _describe(str(chk.result))]
	if _wait_status.text != s:
		_wait_status.text = s


static func _describe(result: String) -> String:
	match result:
		"pending":
			return "Google hasn't confirmed yet."
		"done":
			return "signed in!"
		"unknown":
			return "this sign-in has expired."
		"failed":
			return "sign-in failed."
	return "no answer (%s), retrying." % result


## A browser sign-in ended without success: back to the button, with the reason.
func _on_progress(state: String) -> void:
	if not state.begins_with("failed:"):
		return
	refresh()
	match state.substr(7):
		"timeout":
			show_error("Signing in took too long. Please try again.")
		"unknown":
			show_error("That sign-in has expired. Please try again.")
		"access_denied":
			show_error("Sign-in was cancelled.")
		var reason:
			show_error("Google sign-in didn't finish (%s). Please try again." % reason)


func refresh() -> void:
	# Keep whatever was typed in the dev fields across rebuilds.
	var typed_email := _dev_email.text if _dev_email and is_instance_valid(_dev_email) else ""
	var typed_name := _dev_name.text if _dev_name and is_instance_valid(_dev_name) else ""
	clear(_content)
	_content.add_child(UiKit.spacer(36))
	var hero := UiKit.label("Split the costs, split the stress.", 26)
	hero.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_content.add_child(hero)
	var sub := UiKit.label("Add what you spent, see who owes whom, settle up in a tap. No signal? Keep going: it all catches up by itself.", 17, UiKit.MUTED)
	sub.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_content.add_child(sub)
	if not app.invite_link.is_empty():
		var p := UiKit.panel(16)
		var text := friendly("invite_gone")
		if not app.invite_link.has("problem"):
			text = "%s invited you to \"%s\". Make an account or sign in to join." % [app.invite_link.by, app.invite_link.group]
		var invited := UiKit.label(text, 18)
		invited.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		p.add_child(invited)
		_content.add_child(p)
	_content.add_child(UiKit.spacer(20))

	var online := app.sync.is_online()
	var google_ok: bool = app.sync.server_info.get("google", false)
	_showing_wait = app.sign_in_pending()
	_wait_status = null
	if _showing_wait:
		var wait := UiKit.label("Finish signing in with Google in your browser, then come back here.", 17)
		wait.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_content.add_child(wait)
		if app.sign_in_code() != "":
			var code := UiKit.label("If it asks for a code: " + app.sign_in_code(), 20)
			code.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			_content.add_child(code)
			var warn := UiKit.label("Don't share this code with anyone.", 14, UiKit.MUTED)
			warn.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
			_content.add_child(warn)
		_wait_status = UiKit.label("", 14, UiKit.MUTED)
		_wait_status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		_content.add_child(_wait_status)
		var cancel := UiKit.button("Cancel")
		cancel.pressed.connect(func():
			app.cancel_sign_in()
			refresh())
		_content.add_child(cancel)
	else:
		var google := UiKit.google_button("Continue with Google")
		google.disabled = not online or not google_ok
		google.pressed.connect(_google)
		_content.add_child(google)
		if online and app.has_passwords():
			var known_email := str(app.session.user.get("email", ""))
			var password := UiKit.button("Sign in with email and password")
			UiKit.set_icon(password, UiKit.ICON_EMAIL, UiKit.TEXT)
			password.pressed.connect(func(): nav.push(PasswordScreen.make(PasswordScreen.IN, known_email)))
			_content.add_child(password)
			var fresh := UiKit.link_button("New here? Create an account")
			fresh.pressed.connect(func(): nav.push(PasswordScreen.make(PasswordScreen.NEW)))
			_content.add_child(fresh)
		if not online:
			_content.add_child(UiKit.label("Can't reach the server. Signing in needs a connection.", 15, UiKit.MUTED))
		elif not google_ok:
			_content.add_child(UiKit.label("Google sign-in isn't configured on this server.", 15, UiKit.MUTED))

	if online and app.sync.server_info.get("dev_auth", false) and OS.is_debug_build():
		_content.add_child(UiKit.spacer(12))
		_content.add_child(UiKit.section("Developer sign-in (server runs with --dev-auth)"))
		_dev_email = UiKit.email_edit("email@example.com")
		_dev_email.text = typed_email
		_content.add_child(_dev_email)
		_dev_name = UiKit.line_edit("Display name (optional)", typed_name)
		_content.add_child(_dev_name)
		var dev := UiKit.button("Dev sign-in")
		dev.pressed.connect(_dev)
		_dev_email.text_submitted.connect(func(_t): _dev())
		_content.add_child(dev)
	_content.add_child(error_slot())
	var privacy := UiKit.link_button("Privacy policy", UiKit.MUTED)
	privacy.pressed.connect(func(): ClientApp.open_external(app.site_url("privacy.html")))
	_content.add_child(privacy)
	_content.add_child(UiKit.label("By signing in you agree to the terms of use.", 13, UiKit.MUTED))
	var terms := UiKit.link_button("Terms of use", UiKit.MUTED)
	terms.pressed.connect(func(): ClientApp.open_external(app.site_url("terms.html")))
	_content.add_child(terms)
	var known := str(app.session.user.get("email", ""))
	if known != "":
		_content.add_child(UiKit.label("Your session ended. Sign in again as %s to pick up where you left off." % known, 15, UiKit.MUTED))

	if OS.is_debug_build():
		# Test builds: point the app at another server (LAN machine, tunnel...).
		_content.add_child(UiKit.spacer(12))
		_content.add_child(UiKit.section("Server (debug builds only)"))
		var url := UiKit.line_edit("wss://your-domain/ws", app.server_url)
		var use := UiKit.button("Use")
		use.custom_minimum_size.x = 84
		use.pressed.connect(func():
			if app.set_server_url(url.text):
				show_error("")
			else:
				show_error("Server address must start with ws:// or wss://"))
		_content.add_child(UiKit.hrow([UiKit.expand(url), use]))


func _google() -> void:
	var r: Dictionary = await app.sign_in_with_google()
	if r.ok:
		refresh()
	else:
		show_error(friendly(r.error))


func _dev() -> void:
	var r: Dictionary = await app.sign_in_dev(_dev_email.text, _dev_name.text)
	if not r.ok and is_instance_valid(self):
		show_error(friendly(r.error))

class_name AccountScreen
extends Screen
## Your profile (username, default currency), sync status, offline mode and sign-out.

var _username: LineEdit
var _currency: OptionButton
var _save: Button
var _sync_info: Label
var _notif_text: Label
var _notif_button: Button
var _notif_state := ""


func build() -> void:
	title = "Account"
	body.add_child(UiKit.section("Profile"))
	_username = UiKit.username_edit("username", app.username())
	body.add_child(UiKit.field("Username (people add you to groups with it)", _username))
	body.add_child(UiKit.label(Schema.USERNAME_RULES + " Changing it needs a connection.", 14, UiKit.MUTED))
	var profile := ledger().profile()
	_currency = UiKit.currency_option(str(Merge.value(profile, "default_currency")) if not profile.is_empty() else "USD")
	body.add_child(UiKit.field("Default currency for new groups", _currency))
	_save = UiKit.button("Save", true)
	_save.pressed.connect(_save_profile)
	body.add_child(_save)
	body.add_child(error_slot())
	var me: Dictionary = app.session.user
	var ways := PackedStringArray()
	if me.get("google", true):
		ways.append("Google")
	if me.get("password", false):
		ways.append("a password")
	body.add_child(UiKit.label("Signed in as %s. This account uses %s." % [me.get("email", ""), " and ".join(ways)], 14))
	if app.has_passwords():
		var password := UiKit.button("Change password" if me.get("password", false) else "Add a password")
		password.name = "Password"
		password.pressed.connect(func(): nav.push(PasswordScreen.make(PasswordScreen.CHANGE, str(me.get("email", "")))))
		body.add_child(password)

	body.add_child(UiKit.section("Appearance"))
	var look := UiKit.card_button(68)
	look.name = "Theme"
	UiKit.card_row(look, "Theme", "Same as this device, dark, light, or your own", Themes.title_of(nav.theme_choice()), UiKit.ACCENT)
	look.pressed.connect(func(): nav.push(ThemesScreen.new()))
	body.add_child(look)
	var buddy := CheckButton.new()
	buddy.text = "Show the mascot"
	buddy.custom_minimum_size.y = 48
	buddy.button_pressed = nav.mascot_enabled()
	buddy.toggled.connect(func(on: bool): nav.set_mascot_enabled(on))
	body.add_child(buddy)
	body.add_child(UiKit.label("She stands in the corner: tap her, or move your finger around.", 14, UiKit.MUTED))
	var credit := UiKit.link_button("Mascot: " + Mascot.CREDIT, UiKit.MUTED)
	credit.add_theme_font_size_override("font_size", 12)
	credit.alignment = HORIZONTAL_ALIGNMENT_LEFT
	credit.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	credit.pressed.connect(func(): ClientApp.open_external(Mascot.CREDIT_URL))
	body.add_child(credit)

	body.add_child(UiKit.section("Notifications"))
	_notif_text = UiKit.label("Checking…", 15)
	body.add_child(_notif_text)
	_notif_button = UiKit.button("Turn on notifications", true)
	_notif_button.visible = false
	_notif_button.pressed.connect(_toggle_notifications)
	body.add_child(_notif_button)
	_load_notifications.call_deferred()

	body.add_child(UiKit.section("Sync"))
	_sync_info = UiKit.label("", 16)
	body.add_child(_sync_info)
	var now := UiKit.button("Sync now")
	now.pressed.connect(func(): app.sync.sync_now())
	body.add_child(now)
	body.add_child(UiKit.label("No connection? Keep going: your changes are saved on this device and sync by themselves once you're back online.", 14, UiKit.MUTED))

	if ClientApp.can_repair():
		body.add_child(UiKit.section("Problems"))
		var again := UiKit.button("Reinstall or repair the app")
		again.pressed.connect(func(): nav.push(ReinstallScreen.new()))
		body.add_child(again)

	body.add_child(UiKit.spacer(12))
	var out := UiKit.link_button("Sign out", UiKit.DANGER)
	out.pressed.connect(_sign_out)
	body.add_child(out)

	body.add_child(UiKit.spacer(12))
	body.add_child(UiKit.section("Delete account"))
	body.add_child(UiKit.label("Removes your account and personal details (email, name, username) from Boogawise. Groups keep the expenses you were part of, shown as \"Deleted user\", so everyone else's balances still add up.", 14, UiKit.MUTED))
	var del := UiKit.danger_button("Delete my account")
	del.pressed.connect(_delete_step_1)
	body.add_child(del)
	var privacy := UiKit.link_button("Privacy policy", UiKit.MUTED)
	privacy.pressed.connect(func(): ClientApp.open_external(app.site_url("privacy.html")))
	body.add_child(privacy)
	var terms := UiKit.link_button("Terms of use", UiKit.MUTED)
	terms.pressed.connect(func(): ClientApp.open_external(app.site_url("terms.html")))
	body.add_child(terms)
	refresh()


## Deleting asks twice: what it means, then type your username.
func _delete_step_1() -> void:
	var owed := ledger().my_totals()
	var msg := "Delete your Boogawise account?\n\nYou'll be removed from all your groups, and your email, name and username are deleted. This can't be undone."
	if not owed.is_empty():
		msg += "\n\nYou're not settled up: " + UiKit.position_text(owed) + ". Those balances stay open in your groups."
	if app.pending_count() > 0:
		msg += "\n\n%d change(s) on this device haven't synced and will be lost." % app.pending_count()
	confirm("Delete account?", msg, "Continue", func(): _delete_step_2.call_deferred())


func _delete_step_2() -> void:
	confirm_typed("Are you sure?", "To delete your account, type your username:\n" + app.username(), app.username(), "Delete my account", func():
		var r: Dictionary = await app.delete_account()
		if not r.ok and is_instance_valid(self):
			show_error(friendly(r.error)))


func _process(_delta: float) -> void:
	if visible and _sync_info:
		var s := "Status: %s" % app.sync.status().replace("_", " ")
		var pending := app.pending_count()
		s += "\nChanges waiting to sync: %d" % pending
		if app.blobs:
			s += "\nPhotos waiting to upload: %d" % app.blobs.pending_count()
		if app.sync.last_sync_ms > 0:
			s += "\nLast synced %ds ago" % ((Time.get_ticks_msec() - app.sync.last_sync_ms) / 1000)
		if _sync_info.text != s:
			_sync_info.text = s


func _show_notifications(state: String) -> void:
	if not is_instance_valid(self) or is_queued_for_deletion():
		return
	_notif_state = state
	var text := ""
	var button := ""
	match state:
		"on":
			text = "On for this device. You're told when someone adds an expense, a payment or a comment, or adds you to a group."
			button = "Turn off"
		"off":
			text = "Get a notification when someone adds an expense, a payment or a comment, or adds you to a group."
			button = "Turn on notifications"
		"denied":
			text = "Notifications are blocked for this site. Allow them in your browser's site settings, then come back here."
		"needs_install":
			text = "On iPhone and iPad: tap Share, then \"Add to Home Screen\". Open Boogawise from your Home Screen and turn notifications on there."
		"unsupported":
			text = "This browser can't show notifications." if OS.has_feature("web") else "Notifications work in the web app for now."
		"not_configured":
			text = "The server isn't set up for notifications yet."
		"offline":
			text = "You're offline. Turning notifications on needs a connection."
		_:
			text = "Notifications didn't work (%s)." % state.trim_prefix("error:")
			button = "Try again"
	_notif_text.text = text
	_notif_button.text = button
	_notif_button.visible = button != ""
	UiKit.set_primary(_notif_button, state != "on")


func _load_notifications() -> void:
	var state: String = await app.notifications_state()
	_show_notifications(state)


func _toggle_notifications() -> void:
	_notif_button.disabled = true
	var state := ""
	if _notif_state == "on":
		state = await app.disable_notifications()
	else:
		state = await app.enable_notifications()
	if is_instance_valid(self) and not is_queued_for_deletion():
		_notif_button.disabled = false
		_show_notifications(state)


func _save_profile() -> void:
	if _save.disabled:
		return
	show_error("")
	var profile := ledger().profile()
	var currency := str(UiKit.selected_meta(_currency))
	if profile.is_empty() or Merge.value(profile, "default_currency") != currency:
		var changes := {"default_currency": currency}
		if profile.is_empty():  # not downloaded yet; a new profile needs a name
			changes["display_name"] = str(app.session.user.get("display_name", "me"))
		var r := ledger().update_profile(changes)
		if not r.ok:
			show_error(friendly(r.error))
			return
	var typed := _username.text.strip_edges().trim_prefix("@").to_lower()
	if typed != app.username():
		_save.disabled = true
		_save.text = "Saving…"
		var u: Dictionary = await app.set_username(typed)
		if not is_instance_valid(self) or is_queued_for_deletion():
			return
		_save.disabled = false
		_save.text = "Save"
		if not u.ok:
			show_error(friendly(u.error))
			return
		_username.text = app.username()
	show_error("Saved.")


func _sign_out() -> void:
	var msg := "Sign out of %s? Data on this device is removed; it stays safe on the server." % app.session.user.get("email", "")
	var pending := app.pending_count()
	if pending > 0:
		msg += "\n\n%d change(s) haven't synced yet and will be lost." % pending
	confirm("Sign out", msg, "Sign out", func(): app.sign_out())

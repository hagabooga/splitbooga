class_name ReinstallScreen
extends Screen
## Installing the web app (again), and repairing it. A website can't remove or
## install itself: the most it can do is open the browser's own install prompt,
## when the browser offers one. Otherwise this says what to do on this device.

const CHECK_MS := 500
var _how := ""        # AppUi.install_state()
var _where := ""      # AppUi.install_where()
var _next_check_ms := 0
var _busy := false


func build() -> void:
	title = "Reinstall"
	_how = nav.install_state()
	_where = nav.install_where()
	var in_app := _where.begins_with("app:")
	body.add_child(UiKit.section("Reinstall" if in_app else "Install"))
	if in_app and app.pending_count() > 0:
		body.add_child(UiKit.label("Wait before removing the app: %d change(s) on this device haven't synced yet." % app.pending_count(), 16, UiKit.DANGER))
	if _how == "prompt":
		body.add_child(UiKit.label("Boogawise isn't installed in this browser. Install it to open it from your home screen or start menu.", 16))
		var go := UiKit.button("Install", true)
		go.pressed.connect(func():
			nav.ask_to_install()
			_next_check_ms = 0)
		body.add_child(go)
	else:
		var list := steps(_where, _how, app.site_url("").trim_prefix("https://").trim_prefix("http://").trim_suffix("/"))
		for i in list.size():
			body.add_child(UiKit.label(("%d. " % (i + 1) if list.size() > 1 else "") + list[i], 16))
		if in_app:
			body.add_child(UiKit.label("Apps like this one can't remove themselves, so this part is up to you.", 14, UiKit.MUTED))

	body.add_child(UiKit.spacer(12))
	body.add_child(UiKit.section("Repair"))
	body.add_child(UiKit.label("Something doesn't work? This downloads all of the app's files again and restarts it. You stay signed in, and your groups, settings and unsynced changes are kept.", 16))
	var again := UiKit.button("Repair the app", _how != "prompt")
	again.disabled = _busy
	again.pressed.connect(func():
		_busy = true
		again.disabled = true
		again.text = "Downloading…"
		app.repair(func():
			_busy = false
			if is_instance_valid(again):
				again.disabled = false
				again.text = "Repair the app"
				nav.toast("Couldn't download it. Check your connection and try again.", 5.0, "pout")))
	body.add_child(again)


## What to do by hand. `where` is "app:<system>" (this is the installed app),
## "tab:<system>" (a browser) or "done:<system>" (installed a moment ago).
static func steps(where: String, how: String, site: String) -> Array:
	var system := where.get_slice(":", 1)
	if where.begins_with("done:"):
		return ["Boogawise is installed. Open it from your home screen or start menu, and close this page."]
	if where.begins_with("app:"):
		match system:
			"ios":
				return ["Hold the Boogawise icon on your Home Screen and remove it.",
					"Open %s in Safari, tap Share, then \"Add to Home Screen\"." % site,
					"Sign in again. (iPhones and iPads delete an app's data along with it. Everything that was synced comes back.)"]
			"android":
				return ["Hold the Boogawise icon on your home screen and choose \"Uninstall\" or \"Remove\".",
					"Open %s in your browser." % site,
					"Tap Install at the top. You're still signed in."]
		return ["Open the menu at the top of this window (the dots) and choose \"Uninstall Boogawise\". If it offers to delete data too, leave that off.",
			"Open %s in the same browser." % site,
			"Press Install at the top. You're still signed in."]
	if how == "ios":
		return ["Tap Share, then \"Add to Home Screen\"."]
	if how == "menu":
		return ["Open your browser's menu, then \"Install\" or \"Add to Home screen\"."]
	return ["This browser isn't offering to install Boogawise. Usually that means it's installed already: look for it on your home screen or in the start menu. To install it again, remove that one first, then come back to this page.",
		"Not installed? Look for \"Install\" or \"Add to Home screen\" in the browser's menu, or open %s in Chrome or Edge." % site]


## The browser may start offering it, or have installed it, while this is open.
func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	if not visible or _busy or now < _next_check_ms:
		return
	_next_check_ms = now + CHECK_MS
	if nav.install_state() != _how or nav.install_where() != _where:
		restyle()

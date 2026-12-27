extends TestCase
## The web app's page and service worker are patched by run.ps1. These rules
## each come from a way the installed app really broke.


func test_service_worker_rules() -> void:
	var t := FileAccess.get_file_as_string("res://run.ps1")
	check(t.contains("all.forEach(reloadWhenFree)") and t.contains("client.navigate(client.url)"), "an update reloads the open pages")
	check(t.contains("client.postMessage('sb-update'") and t.contains("e.data !== 'sb-update'") and t.contains("window.__sbBusy"), "once they say nothing is being typed")
	check(not t.contains("Promise.all(all.map((c) => c.navigate"), "but never waits for that: it would lock up, stuck on the splash")
	check(t.contains("if (isCacheable && response.ok)"), "error pages aren't kept as the app's files")
	check(t.contains("const base = self.registration.scope;"), "files are recognised by address, whatever the Referrer-Policy")


## Every device gets steps that fit it, and only iPhones are told to sign in again.
func test_reinstall_steps() -> void:
	for system in ["ios", "android", "desktop"]:
		var app := "\n".join(ReinstallScreen.steps("app:" + system, "", "boogawise.app"))
		check(app.contains("boogawise.app") and app.contains("emove" if system == "ios" else "Uninstall"), "remove, then install: " + system)
		eq(app.contains("Sign in again"), system == "ios", system)
	check(ReinstallScreen.steps("tab:ios", "ios", "x")[0].contains("Add to Home Screen"))
	check(ReinstallScreen.steps("tab:android", "menu", "x")[0].contains("menu"))
	check(ReinstallScreen.steps("tab:desktop", "", "x")[0].contains("installed already"))
	check(ReinstallScreen.steps("done:desktop", "", "x")[0].contains("is installed"))
	var page := FileAccess.get_file_as_string("res://run.ps1")
	for name in ["window.__sbRepair = ", "where: function", "sbRepaired"]:
		check(page.contains(name), "the page has " + name)


## "Repair" and offline use need the same files as the service worker keeps.
func test_kept_files() -> void:
	var t := FileAccess.get_file_as_string("res://run.ps1")
	var at := t.find("var FILES = [")
	var list := t.substr(at, t.find("]", at) - at)
	for f in ["index.html", "index.js", "index.wasm", "index.pck", "index.offline.html", "index.icon.png",
			"index.apple-touch-icon.png", "index.audio.worklet.js", "index.audio.position.worklet.js"]:
		check(list.contains("'%s'" % f), f)
	for path in ["res://deploy/Caddyfile", "res://deploy/Caddyfile.windows"]:
		check(FileAccess.get_file_as_string(path).contains("worker-src 'self' blob:"), "the watchdog's thread may run")

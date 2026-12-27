class_name SecurityLog
extends RefCounted
## <data_dir>/security.log: sign-ins, and what someone trying to get in leaves
## behind (wrong passwords, refused requests, pages that don't exist), with the
## internet address it came from:
##   [time] 203.0.113.7 | wrong password: account 01a226c9 (conn 12)
## Addresses are in this file only, never on the console (whose copies aren't
## deleted on time). No email addresses, passwords, codes or tokens: whoever
## calls add() leaves those out.

const PER_PLACE := 5             # lines of one kind from one address per window, then only counted
const WINDOW_MS := 600_000
const LINES_PER_WINDOW := 500    # everyone together: a flood can't push out what came before
const MAX_COUNTED := 5000        # addresses and kinds kept count of at a time

## Where Caddy sends requests for pages that don't exist, and ones that didn't
## come through Cloudflare (see deploy/Caddyfile.windows), with the address in
## X-Visitor and what was asked for in X-Asked.
const WEB_PATH := "/blocked"
## Browsers and search engines ask every site for these.
const ORDINARY := ["/favicon.ico", "/robots.txt", "/sitemap.xml", "/ads.txt", "/app-ads.txt", "/manifest.json",
	"/apple-touch-icon.png", "/apple-touch-icon-precomposed.png"]

var file: LogFile  # null: off
var _seen := {}    # "address | kind" -> {"n", "until_ms"}
var _lines := 0
var _left_out := 0
var _window_ends_ms := 0
var _next_tick_ms := 0


func _init(p_file: LogFile) -> void:
	file = p_file


func add(place: String, kind: String, what: String = "") -> void:
	if file == null:
		return
	var now := Time.get_ticks_msec()
	if place.contains(":"):  # (WsServer.visitor: a household's network)
		place += "::/64"
	var key := "%s | %s" % [place if place != "" else "unknown address", kind]
	if not _seen.has(key):
		if _seen.size() >= MAX_COUNTED:
			_left_out += 1
			return
		_seen[key] = {"n": 0, "until_ms": now + WINDOW_MS}
	_seen[key].n += 1
	if _seen[key].n <= PER_PLACE:
		_write(key if what == "" else "%s: %s" % [key, what.left(300)])


## A request passed on by Caddy. `asked`: "GET /wp-login.php?x=y".
func add_web(place: String, asked: String, direct: bool) -> void:
	var path := asked.get_slice("?", 0)  # (what comes after may be somebody's secret)
	if direct:
		add(place, "not through Cloudflare", path)
	elif not is_ordinary(path):
		add(place, "no such page", path)


static func is_ordinary(asked: String) -> bool:
	var path := asked.get_slice(" ", 1)
	return asked.get_slice(" ", 0) in ["GET", "HEAD"] and (path in ORDINARY or path.begins_with("/.well-known/"))


## Call often: writes how much was left out once a window is over.
func tick(force: bool = false) -> void:
	var now := Time.get_ticks_msec()
	if file == null or (now < _next_tick_ms and not force):
		return
	_next_tick_ms = now + 10_000
	if now >= _window_ends_ms or force:
		_window_ends_ms = now + WINDOW_MS
		_lines = 0
	for key in _seen.keys():
		if now >= _seen[key].until_ms or force:
			var more: int = _seen[key].n - PER_PLACE
			_seen.erase(key)
			if more > 0:
				_write("%s: %d more in 10 minutes" % [key, more])
	if _left_out > 0 and _lines < LINES_PER_WINDOW:
		var n := _left_out
		_left_out = 0
		_write("many addresses | too much to list: %d more" % n)


func _write(line: String) -> void:
	if _lines >= LINES_PER_WINDOW:
		_left_out += 1
		return
	_lines += 1
	file.add(line)

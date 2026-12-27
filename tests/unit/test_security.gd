extends TestCase
## Security rules that need no server: what is accepted as input, what ends up
## in files people open, and what the published pages and headers promise.


## A message can't be nested so deep that reading it uses up the call stack.
func test_nested_messages_are_refused() -> void:
	eq(Protocol.decode("[".repeat(5000) + "]".repeat(5000)), null, "5000 deep")
	eq(Protocol.decode("{\"a\":".repeat(600) + "1" + "}".repeat(600)), null, "600 objects deep")
	eq(Protocol.decode("[".repeat(Protocol.MAX_DEPTH) + "]".repeat(Protocol.MAX_DEPTH)) is Array, true, "the limit itself is fine")
	var brackets := {"text": "[{".repeat(500) + "\\\"[["}
	eq(Protocol.decode(Protocol.encode(brackets)), brackets, "brackets in text don't count")
	eq(Protocol.decode("[[1],".repeat(1) + "[2]".repeat(1) + "]"), [[1], [2]], "ordinary lists")
	var wide := []
	for i in 200:
		wide.append([i])
	eq(Protocol.decode(Protocol.encode(wide)), wide, "many, but not deep")


func test_field_values_are_strict() -> void:
	check(Schema.is_valid_date("2026-12-26"), "a date")
	for bad in ["2026-+1-05", "2026--1-05", "2026-1 -05", "+026-01-05", "2026-02-30", "2026-01-05\n", "'; DROP TABLE"]:
		check(not Schema.is_valid_date(bad), "not a date: " + bad.c_escape())
	for bad in ["../../etc/passwd", "A".repeat(64), "a".repeat(63), "a".repeat(63) + "/", 5, null]:
		check(not Schema.is_sha256_hex(bad), "not a photo id: %s" % str(bad))
	for bad in ["al ice", "a<b>c", "ann'--", "ann\"", "a/b/c", "анна", "ab\u202Ecd", "a\nbc"]:
		eq(Schema.normalize_username(bad), "", "not a username: " + bad.c_escape())
	for bad in ["g:../x", "g:' OR 1=1", "x:" + Uuid7.generate(), "g:", 7]:
		check(not Schema.is_valid_scope(bad), "not a scope: %s" % str(bad))


## Text other people typed must not run as a formula in the exported file.
func test_spreadsheet_export_has_no_formulas() -> void:
	for text in ["=HYPERLINK(\"http://evil.example\")", "+1+cmd|' /C calc'!A0", "-2+3", "@SUM(A1)", "\t=1", "\r=1"]:
		var row := Ledger._csv_row([text])
		check(row.trim_prefix("\"").begins_with("'"), "made plain text: " + row.c_escape())
	eq(Ledger._csv_row(["-12.50", "Dinner", "3.00", ""]), "-12.50,Dinner,3.00,", "amounts and words stay as they are")
	eq(Ledger._csv_row(["a,\"b\"\nc"]), "\"a,\"\"b\"\"\nc\"", "can't break out of its cell")


## An upload is what it says it is, and doesn't unpack to a monster.
func test_photo_files_are_checked() -> void:
	var img := Image.create(40, 30, false, Image.FORMAT_RGB8)
	for kind in [["image/jpeg", img.save_jpg_to_buffer()], ["image/png", img.save_png_to_buffer()],
			["image/webp", img.save_webp_to_buffer(true)], ["image/webp", img.save_webp_to_buffer(false)]]:
		eq(ImageInfo.read(kind[1]), {"mime": kind[0], "w": 40, "h": 30}, kind[0])
		check(ImageInfo.is_acceptable(kind[1], kind[0]), kind[0] + " accepted")
	check(not ImageInfo.is_acceptable(img.save_png_to_buffer(), "image/jpeg"), "a PNG called a JPEG")
	for text in ["<svg onload=alert(1)>", "<!doctype html><script>", "MZ", "", "RIFF"]:
		eq(ImageInfo.read(text.to_utf8_buffer()), {}, "not a photo: " + text)
	var bomb := img.save_png_to_buffer()
	for at in [16, 20]:  # width and height: 60000
		bomb[at] = 0
		bomb[at + 1] = 0
		bomb[at + 2] = 0xEA
		bomb[at + 3] = 0x60
	check(not ImageInfo.is_acceptable(bomb, "image/png"), "60000 x 60000 refused")
	var jpg := img.save_jpg_to_buffer()
	for cut in [2, 3, 5, 20, 60]:
		ImageInfo.read(jpg.slice(0, cut))  # (an error here fails the test)


## Photos lose what the camera hid in them (place, time, phone) before upload.
func test_photos_lose_their_hidden_details() -> void:
	var jpg := Image.create(40, 30, false, Image.FORMAT_RGB8).save_jpg_to_buffer()
	var note := "Exif".to_ascii_buffer() + PackedByteArray([0, 0]) + "II*".to_ascii_buffer() + PackedByteArray([0, 8, 0, 0, 0, 0, 0]) + "GPS 51.5007N 0.1246W".to_ascii_buffer()
	var tagged := jpg.slice(0, 2) + PackedByteArray([0xFF, 0xE1, 0, note.size() + 2]) + note + jpg.slice(2)
	check(tagged.get_string_from_ascii() != null and tagged.hex_encode().contains("GPS".to_ascii_buffer().hex_encode()), "the photo has a place in it")
	var r := Receipts.prepare(tagged)
	check(r.ok, "prepared")
	check(not (r.bytes as PackedByteArray).hex_encode().contains("GPS 51".to_ascii_buffer().hex_encode()), "and what's uploaded doesn't")


## The server only calls addresses of real push services, never its own network.
func test_push_addresses() -> void:
	var push := PushService.new(null, null, "", "")
	for good in ["https://fcm.googleapis.com/fcm/send/abc:DEF-1_2", "https://updates.push.services.mozilla.com/wpush/v2/gAAA=",
			"https://web.push.apple.com/QOx", "https://wns2-par02p.notify.windows.com/w/?token=BQY%2b"]:
		check(push.is_push_endpoint(good), good)
	for bad in ["http://fcm.googleapis.com/x", "https://localhost/x", "https://192.168.0.1/admin", "https://127.0.0.1:2019/load",
			"https://fcm.googleapis.com.evil.example/x", "https://evil.example/fcm.googleapis.com/", "https://fcm.googleapis.com@evil.example/x",
			"https://fcm.googleapis.com:8443/x", "https://evilpush.apple.com/x", "https://push.apple.com/x\r\nX-Evil: 1", "https://[::1]/x", "https://push.example.com/x", 5, null, ""]:
		check(not push.is_push_endpoint(bad), "refused: " + str(bad).c_escape())


func test_log_lines_cannot_be_forged() -> void:
	eq(LogFile.one_line("ok\r\n[2026] fake\u001b[2J\u009b1m\u2028x"), "ok  [2026] fake [2J 1m x", "no new lines, no terminal codes")
	eq(LogFile.one_line("Café 👍 déjà"), "Café 👍 déjà", "ordinary text stays")


## The security log: what matters is written, floods are only counted.
func test_security_log() -> void:
	var path := "user://test_security_%d.log" % (randi() % 1_000_000)
	var log := SecurityLog.new(LogFile.new(path))
	for i in 40:
		log.add_web("203.0.113.7", "GET /wp-%d.php?key=secret" % i, false)
	log.add_web("203.0.113.8", "GET /\n[2026] forged", false)
	log.add_web("203.0.113.9", "GET /", true)
	log.add_web("2001:db8:1:2", "GET /x", false)
	for asked in ["GET /favicon.ico", "HEAD /robots.txt", "GET /.well-known/assetlinks.json"]:
		log.add_web("203.0.113.10", asked, false)
	log.add_web("203.0.113.11", "POST /robots.txt", false)
	var t := FileAccess.get_file_as_string(path)
	eq(t.count("203.0.113.7"), SecurityLog.PER_PLACE, "the first few")
	check(t.contains("] 203.0.113.7 | no such page: GET /wp-0.php\n") and not t.contains("secret"), "without what comes after ?")
	check(t.contains("] 203.0.113.8 | no such page: GET / [2026] forged\n"), "one line")
	check(t.contains("] 2001:db8:1:2::/64 | no such page: GET /x"), "an IPv6 network")
	check(t.contains("203.0.113.9 | not through Cloudflare: GET /"), "around Cloudflare")
	check(not t.contains("203.0.113.10") and t.contains("203.0.113.11"), "what every browser asks for isn't news")
	log.tick(true)
	check(FileAccess.get_file_as_string(path).contains("203.0.113.7 | no such page: 35 more in 10 minutes"), "the rest is counted")
	# From very many addresses at once: the file stays small.
	for i in 3000:
		log.add("10.0.%d.%d" % [i / 250, i % 250], "wrong password")
	t = FileAccess.get_file_as_string(path)
	check(t.count("\n") <= SecurityLog.LINES_PER_WINDOW + 20, "a flood")
	log.tick(true)
	check(FileAccess.get_file_as_string(path).contains("too much to list: %d more" % (3000 + 1 - SecurityLog.LINES_PER_WINDOW)), "is counted too")  # (+ 1: the "35 more" line)
	log.file.close()
	DirAccess.remove_absolute(path)
	SecurityLog.new(null).add("203.0.113.7", "logging is off")


## Signed access tokens: nothing in them can be changed, and they run out.
func test_access_tokens() -> void:
	var secret := "0123456789abcdef0123456789abcdef".to_ascii_buffer()
	var later := int(Time.get_unix_time_from_system()) + 60
	var t := Tokens.sign(secret, {"uid": "a", "sid": "s", "exp": later})
	eq(Tokens.verify(secret, t).get("uid"), "a", "valid")
	var other := Tokens.b64url(JSON.stringify({"uid": "b", "sid": "s", "exp": later}).to_utf8_buffer())
	eq(Tokens.verify(secret, other + "." + t.get_slice(".", 1)), {}, "someone else's name, same signature")
	eq(Tokens.verify("another secret".to_ascii_buffer(), t), {}, "another server's secret")
	var old := Tokens.sign(secret, {"uid": "a", "sid": "s", "exp": later - 120})
	eq(Tokens.verify(secret, old), {}, "expired")
	eq([Tokens.is_signed(secret, old), Tokens.is_signed(secret, other + "." + t.get_slice(".", 1))], [true, false], "old isn't forged")
	for junk in ["", ".", "a.b.c", t.get_slice(".", 0) + ".", 5, null]:
		eq(Tokens.verify(secret, junk), {}, "junk: %s" % str(junk))


## What the policy pages promise is what the code does.
func test_policy_pages_match_the_code() -> void:
	var privacy := FileAccess.get_file_as_string("res://deploy/site/privacy.html")
	var terms := FileAccess.get_file_as_string("res://deploy/site/terms.html")
	check(privacy.contains("keeps the newest %d" % Backup.KEEP), "backups kept")
	check(LogFile.KEEP_S * 2 <= 31 * 86400 and privacy.count("about a month at most") == 2, "logs kept")
	check(privacy.contains("internet (IP) address"), "the security log has addresses")
	check(privacy.contains("<b>Resend</b>") and privacy.contains("for %d days at most" % (Invites.TTL_S / 86400)), "email invites")
	check(privacy.contains("password never leaves your device"), "passwords")
	check(privacy.contains("href=\"terms.html\"") and terms.contains("href=\"privacy.html\""), "they link to each other")
	for page in [privacy, terms]:
		check(page.contains("{{CONTACT_EMAIL}}") and page.contains("{{UPDATED}}"), "contact and date")
		check(not page.contains("<script"), "no scripts")


## The site's headers (both ways of hosting), and no secrets in the repository's examples.
func test_site_headers() -> void:
	for path in ["res://deploy/Caddyfile", "res://deploy/Caddyfile.windows"]:
		var t := FileAccess.get_file_as_string(path)
		for h in ["Strict-Transport-Security", "Content-Security-Policy", "frame-ancestors 'none'", "object-src 'none'", "X-Frame-Options \"DENY\"",
				"X-Content-Type-Options \"nosniff\"", "Referrer-Policy", "Permissions-Policy", "-Server"]:
			check(t.contains(h), "%s sends %s" % [path.get_file(), h])
	var windows := FileAccess.get_file_as_string("res://deploy/Caddyfile.windows")
	check(windows.contains("handle @elsewhere {") and windows.contains("handle_response {\n\t\t\t\t\tabort"), "only the allowed addresses (Cloudflare's, while its proxy is on)")
	for path in ["res://deploy/Caddyfile", "res://deploy/Caddyfile.windows"]:
		var t := FileAccess.get_file_as_string(path)
		check(t.contains("rewrite " + SecurityLog.WEB_PATH) and t.count("header_up X-Visitor {client_ip}") == 2, "%s tells the server who asks" % path.get_file())
		check(t.contains("file {path} {path}index.html\n"), "\"/\" is the app, not a page that doesn't exist")
	var ignored := FileAccess.get_file_as_string("res://.gitignore")
	for f in ["/settings.env", "*.pem", "*.key", "client_secret*.json", "*.log"]:
		check(ignored.contains(f), "never committed: " + f)
	var example := FileAccess.get_file_as_string("res://settings.env.example")
	for line in example.split("\n"):
		if line.begins_with("GOOGLE_CLIENT_SECRET=") or line.begins_with("DUCKDNS_TOKEN="):
			check(line.ends_with("=xxxx"), "the example has no real secret")

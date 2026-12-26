class_name PasswordKey
extends RefCounted
## Turns a password into the key that proves it, on the person's own device:
## the password itself never goes anywhere, not even to our server.
##
## The key is PBKDF2-HMAC-SHA256 with ITERATIONS rounds and a salt that differs
## per address, so every guess at a password costs an attacker as much work as
## it costs you to sign in once (OWASP's advice for PBKDF2: at least 600,000).

const ITERATIONS := 600_000
const MAX_ITERATIONS := 5_000_000
const SALT_BYTES := 16
const KEY_BYTES := 32
const MIN_LENGTH := 12
const MAX_LENGTH := 128
const CODE_DIGITS := 8   # of the code that proves an address

const COMMON := ["password", "passwort", "motdepasse", "contrasena", "boogawise", "splitbooga", "qwertyuiop", "qwerty", "azerty", "asdfghjkl", "asdf", "zxcvbnm",
	"letmein", "welcome", "iloveyou", "admin", "monkey", "dragon", "football", "baseball", "sunshine", "princess", "superman", "batman", "trustno1", "abcdefghijkl",
	"abcdef", "abcd", "abc", "1234567890", "123456789", "12345678", "1234567", "123456", "12345", "1234", "123", "0987654321", "987654321", "654321", "321", "secret", "changeme"]


## What's wrong with a new password ("" = fine): "too_short", "too_long" or
## "too_easy" (little left once common words, runs, the address and repeated
## characters are taken out). Length counts, not odd characters.
static func problem(password: String, email: String) -> String:
	if password.length() < MIN_LENGTH:
		return "too_short"
	if password.length() > MAX_LENGTH:
		return "too_long"
	var rest := password.to_lower()
	for word in [email.to_lower(), email.get_slice("@", 0).to_lower()] + COMMON:
		if word.length() >= 3:
			rest = rest.replace(word, "")
	var kinds := {}
	for c in rest:
		kinds[c] = true
	return "too_easy" if rest.length() < 6 or kinds.size() < 5 else ""


## The key for a password (KEY_BYTES long), or empty if it can't be made.
## Takes a moment, on purpose; `host` is any node in the tree.
static func derive(password: String, salt: PackedByteArray, iterations: int, host: Node) -> PackedByteArray:
	var secret := password.to_utf8_buffer()
	if secret.is_empty() or salt.size() != SALT_BYTES or iterations < ITERATIONS or iterations > MAX_ITERATIONS:
		return PackedByteArray()  # (a server asking for fewer rounds than we trust gets nothing)
	if OS.has_feature("web"):
		var got := await _browser(secret, salt, iterations)
		if got.size() == KEY_BYTES:
			return got
	if not OS.has_feature("threads"):
		await host.get_tree().process_frame  # so the screen can say it's busy
		return pbkdf2(secret, salt, iterations)
	var box := [PackedByteArray()]
	var task := WorkerThreadPool.add_task(func(): box[0] = pbkdf2(secret, salt, iterations))
	while not WorkerThreadPool.is_task_completed(task):
		await host.get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	return box[0]


## PBKDF2-HMAC-SHA256 (RFC 8018), one block.
static func pbkdf2(password: PackedByteArray, salt: PackedByteArray, iterations: int) -> PackedByteArray:
	var c := Crypto.new()
	var u := c.hmac_digest(HashingContext.HASH_SHA256, password, salt + PackedByteArray([0, 0, 0, 1]))
	var a := u.decode_s64(0)
	var b := u.decode_s64(8)
	var d := u.decode_s64(16)
	var e := u.decode_s64(24)
	for i in iterations - 1:
		u = c.hmac_digest(HashingContext.HASH_SHA256, password, u)
		a ^= u.decode_s64(0)
		b ^= u.decode_s64(8)
		d ^= u.decode_s64(16)
		e ^= u.decode_s64(24)
	var out := PackedByteArray()
	out.resize(KEY_BYTES)
	out.encode_s64(0, a)
	out.encode_s64(8, b)
	out.encode_s64(16, d)
	out.encode_s64(24, e)
	return out


class Waiter extends RefCounted:
	signal done(hex: String)
	var js = null  # the JS callback (must stay referenced)


## The same by the browser itself (WebCrypto): much faster there than we are.
## Empty when it has none (a page without https).
static func _browser(secret: PackedByteArray, salt: PackedByteArray, iterations: int) -> PackedByteArray:
	JavaScriptBridge.eval("""window.__sbKey = function (pw, salt, n, cb) {
		function bytes(hex) { return new Uint8Array((hex.match(/../g) || []).map(function (h) { return parseInt(h, 16); })); }
		try {
			crypto.subtle.importKey('raw', bytes(pw), 'PBKDF2', false, ['deriveBits']).then(function (k) {
				return crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: bytes(salt), iterations: n }, k, 256);
			}).then(function (b) {
				cb(Array.from(new Uint8Array(b)).map(function (x) { return x.toString(16).padStart(2, '0'); }).join(''));
			}).catch(function () { cb(''); });
		} catch (e) { setTimeout(function () { cb(''); }, 0); }
	};""", true)
	var w := Waiter.new()
	w.js = JavaScriptBridge.create_callback(func(a: Array): w.done.emit(str(a[0]) if a.size() > 0 else ""))
	JavaScriptBridge.get_interface("window").__sbKey(secret.hex_encode(), salt.hex_encode(), iterations, w.js)
	var hex: String = await w.done
	return hex.hex_decode() if hex.length() == KEY_BYTES * 2 else PackedByteArray()

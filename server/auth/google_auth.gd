class_name GoogleAuth
extends RefCounted
## "Sign in with Google" without any native plugin, identical on Android,
## iOS and Web:
##   1. app -> server  auth.google.start       => {login_id, poll_token, url}
##   2. app opens `url` in the system browser (OS.shell_open)
##   3. Google -> server  GET /auth/google/callback?code&state  (HttpServer)
##      server exchanges the code (+PKCE verifier) at Google's token endpoint
##   4. app -> server  auth.google.poll {login_id, poll_token} => session
## `login_id` is the OAuth `state`; it appears in the browser URL, so polling
## also needs `poll_token`, which only the app ever sees.
##
## Between 3 and 4 the browser has to show it belongs to whoever started the
## sign-in. Otherwise someone could start one, send the Google link to another
## person, and be signed in as them once they pick their account (the "remote
## phishing" of RFC 8628 5.4). The result page confirms with either
##   - the poll token, read from this browser's storage: the web app at the
##     same address put it there (nothing for the person to do), or
##   - the short code the app shows, typed in (an installed app whose sign-in
##     opens in another browser),
## plus `page_token`, which only that result page was given.
##
## The ID token is received directly from Google's token endpoint over TLS,
## so per OpenID Connect Core 3.1.3.7 its claims are checked (iss, aud, exp,
## nonce, email_verified) without re-verifying the JWT signature.

const AUTH_URL := "https://accounts.google.com/o/oauth2/v2/auth"
const TOKEN_URL := "https://oauth2.googleapis.com/token"
const ATTEMPT_TTL_MS := 10 * 60 * 1000
const ISSUERS := ["https://accounts.google.com", "accounts.google.com"]

var client_id := ""
var client_secret := ""
var redirect_uri := ""
var host: Node  # parent for HTTPRequest nodes

## func(code: String, verifier: String, nonce: String, redirect_uri: String) -> Dictionary
## returning {"sub", "email", "name", "sure"} or {"error": String}.
## Defaults to the real Google exchange; tests substitute a fake.
var exchange: Callable

var _attempts := {}  # state -> attempt Dictionary


func _init(p_client_id: String, p_client_secret: String, p_redirect_uri: String, p_host: Node) -> void:
	client_id = p_client_id
	client_secret = p_client_secret
	redirect_uri = p_redirect_uri
	host = p_host
	exchange = _google_exchange


func configured() -> bool:
	return client_id != "" and redirect_uri != "" and (client_secret != "" or exchange != _google_exchange)


const MAX_ATTEMPTS := 5000        # pending sign-ins kept in memory, server-wide
const MAX_ATTEMPTS_PER_CONN := 3


## `redirect`: the callback address to use (the site the app was opened at, so
## the result page shares its storage); "" = the usual one.
func start(device_id: String, conn_id: int, return_url: String = "", redirect: String = "") -> Dictionary:
	_expire_old()
	# A connection keeps at most a few pending attempts (oldest dropped).
	var mine := []
	for s in _attempts:
		if _attempts[s].conn_id == conn_id and _attempts[s].status == "pending":
			mine.append(s)
	while mine.size() >= MAX_ATTEMPTS_PER_CONN:
		_attempts.erase(mine.pop_front())
	if _attempts.size() >= MAX_ATTEMPTS:
		return {"error": "busy"}
	var state := Tokens.random_token(24)
	var verifier := Tokens.random_token(48)
	var nonce := Tokens.random_token(16)
	var poll_token := Tokens.random_token(32)
	var user_code := "%04d" % (Crypto.new().generate_random_bytes(4).decode_u32(0) % 10000)
	if redirect == "":
		redirect = redirect_uri
	_attempts[state] = {
		"poll_hash": Tokens.sha256_hex(poll_token), "verifier": verifier, "nonce": nonce,
		"device_id": device_id, "conn_id": conn_id, "return_url": return_url, "created_ms": Time.get_ticks_msec(),
		"status": "pending", "session": {}, "reason": "", "redirect": redirect, "user_code": user_code, "code_tries": 0,
	}
	var params := {
		"client_id": client_id,
		"redirect_uri": redirect,
		"response_type": "code",
		"scope": "openid email profile",
		"state": state,
		"nonce": nonce,
		"code_challenge": Tokens.b64url(Tokens.sha256(verifier.to_ascii_buffer())),
		"code_challenge_method": "S256",
		"prompt": "select_account",
	}
	return {"login_id": state, "poll_token": poll_token, "code": user_code, "url": AUTH_URL + "?" + form_encode(params)}


## Handles Google's redirect. Returns {"ok": true, "state", "email",
## "page_token"} (now confirm() is needed) or {"ok": false, "message"}.
func handle_callback(query: Dictionary) -> Dictionary:
	_expire_old()
	var state := str(query.get("state", ""))
	var a: Variant = _attempts.get(state)
	if a == null or a.status != "pending":
		return {"ok": false, "message": "This sign-in link has expired. Go back to Boogawise and try again."}
	if query.has("error"):
		_fail(state, str(query.error))
		return {"ok": false, "message": "Sign-in was cancelled. Go back to Boogawise to try again."}
	var code := str(query.get("code", ""))
	if code == "":
		_fail(state, "no_code")
		return {"ok": false, "message": "Google did not return a sign-in code."}
	a.status = "exchanging"
	var ident: Dictionary = await exchange.call(code, a.verifier, a.nonce, a.redirect)
	if ident.has("error"):
		_fail(state, str(ident.error))
		return {"ok": false, "message": "Google sign-in could not be verified. Please try again."}
	var page_token := Tokens.random_token(24)
	a.status = "confirm"
	a.identity = ident
	a.page_hash = Tokens.sha256_hex(page_token)
	return {"ok": true, "state": state, "email": str(ident.get("email", "")), "page_token": page_token}


const MAX_CODE_TRIES := 5


## The result page shows it's in the hands of whoever started the sign-in (see
## the top). Returns {"ok": true, "attempt", "identity"} once, or
## {"ok": false, "error": "expired" | "wrong_code"}.
func confirm(state: Variant, page_token: Variant, poll_token: String, user_code: String) -> Dictionary:
	_expire_old()
	var a: Variant = _attempts.get(state) if state is String else null
	if a == null or a.status != "confirm" or not (page_token is String) or not _same(Tokens.sha256_hex(page_token), a.page_hash):
		return {"ok": false, "error": "expired"}
	var proven: bool = poll_token != "" and _same(Tokens.sha256_hex(poll_token), a.poll_hash)
	if not proven:
		a.code_tries += 1
		if not _same(user_code.strip_edges(), a.user_code):
			if a.code_tries >= MAX_CODE_TRIES:
				_fail(state, "wrong_code")
				return {"ok": false, "error": "expired"}
			return {"ok": false, "error": "wrong_code"}
	var ident: Dictionary = a.identity
	a.status = "confirmed"
	a.identity = {}
	return {"ok": true, "attempt": a, "identity": ident}


static func _same(a: String, b: String) -> bool:
	return Tokens.constant_time_equal(a.to_utf8_buffer(), b.to_utf8_buffer())


## Every copy of the app that started this sign-in may finish it, each with
## its own session: on a phone the "Back to Boogawise" link can open a second
## copy in the browser tab, and the copy you started from must not be left out.
const MAX_COLLECTS := 3


## The account signed in: up to MAX_COLLECTS polls with the poll token can now
## collect it, for ATTEMPT_TTL_MS from now. `session` goes to the first one.
func complete(state: String, session: Dictionary) -> void:
	if _attempts.has(state):
		var a: Dictionary = _attempts[state]
		a.status = "done"
		a.session = session
		a.user_id = str(session.user.id)
		a.collected = 0
		a.created_ms = Time.get_ticks_msec()


func _fail(state: String, reason: String) -> void:
	if _attempts.has(state):
		_attempts[state].status = "failed"
		_attempts[state].reason = reason


## Returns {"status": "pending"|"failed"|"unknown"} (+ "reason" when failed), or
## {"status": "done", "user_id", "device_id", "session"?}: the first copy of the
## app gets the session made at sign-in; later ones get none, and the caller
## opens a new session for `user_id`.
func poll(login_id: Variant, poll_token: Variant) -> Dictionary:
	_expire_old()
	if not (login_id is String) or not (poll_token is String):
		return {"status": "unknown"}
	var a: Variant = _attempts.get(login_id)
	if a == null or not Tokens.constant_time_equal(Tokens.sha256_hex(poll_token).to_ascii_buffer(), a.poll_hash.to_ascii_buffer()):
		return {"status": "unknown"}
	match a.status:
		"done":
			a.collected += 1
			var res := {"status": "done", "user_id": a.user_id, "device_id": a.device_id}
			if a.collected == 1:
				res["session"] = a.session
				a.session = {}  # don't keep its tokens around
			if a.collected >= MAX_COLLECTS:
				_attempts.erase(login_id)
			return res
		"failed":
			return {"status": "failed", "reason": a.reason}  # every copy may read it
	return {"status": "pending"}


func return_url_for(state: String) -> String:
	return str(_attempts.get(state, {}).get("return_url", ""))


func attempt_conn_id(state: String) -> int:
	return int(_attempts.get(state, {}).get("conn_id", 0))


func _expire_old() -> void:
	var now := Time.get_ticks_msec()
	for s in _attempts.keys():
		if now - int(_attempts[s].created_ms) > ATTEMPT_TTL_MS:
			_attempts.erase(s)


# ---------------------------------------------------------------- Google

func _google_exchange(code: String, verifier: String, nonce: String, redirect: String) -> Dictionary:
	var req := HTTPRequest.new()
	req.timeout = 15.0
	req.max_redirects = 0  # the client secret goes to Google and nowhere else
	host.add_child(req)
	var body := form_encode({
		"code": code, "client_id": client_id, "client_secret": client_secret,
		"redirect_uri": redirect, "grant_type": "authorization_code", "code_verifier": verifier,
	})
	var err := req.request(TOKEN_URL, ["Content-Type: application/x-www-form-urlencoded"], HTTPClient.METHOD_POST, body)
	if err != OK:
		req.queue_free()
		return {"error": "token_request_failed"}
	var res: Array = await req.request_completed
	req.queue_free()
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		return {"error": "token_exchange_http_%d" % res[1]}
	var data: Variant = Protocol.decode((res[3] as PackedByteArray).get_string_from_utf8())
	if not (data is Dictionary) or not (data.get("id_token") is String):
		return {"error": "no_id_token"}
	return identity_from_id_token(data.id_token, client_id, nonce)


## Checks the claims of an ID token obtained directly from Google.
static func identity_from_id_token(id_token: String, aud: String, nonce: String) -> Dictionary:
	var parts := id_token.split(".")
	if parts.size() != 3:
		return {"error": "malformed_id_token"}
	var claims: Variant = Protocol.decode(Tokens.b64url_decode(parts[1]).get_string_from_utf8())
	if not (claims is Dictionary):
		return {"error": "malformed_id_token"}
	if not ISSUERS.has(claims.get("iss")):
		return {"error": "bad_issuer"}
	if str(claims.get("aud", "")) != aud:
		return {"error": "bad_audience"}
	if not (claims.get("exp") is int) or claims.exp < int(Time.get_unix_time_from_system()):
		return {"error": "expired_id_token"}
	if str(claims.get("nonce", "")) != nonce:
		return {"error": "bad_nonce"}
	var verified: Variant = claims.get("email_verified")
	if not ((verified is bool and verified) or (verified is String and verified == "true")):
		return {"error": "email_not_verified"}
	if not (claims.get("sub") is String) or not (claims.get("email") is String):
		return {"error": "missing_claims"}
	# Google answers for the address itself only when it hosts the mailbox:
	# Gmail, or a Workspace domain ("hd").
	var sure: bool = str(claims.email).to_lower().ends_with("@gmail.com") or str(claims.get("hd", "")) != ""
	return {"sub": "google:" + claims.sub, "email": claims.email, "name": str(claims.get("name", "")), "sure": sure}


static func form_encode(params: Dictionary) -> String:
	var parts := []
	for k in params:
		parts.append(str(k).uri_encode() + "=" + str(params[k]).uri_encode())
	return "&".join(parts)

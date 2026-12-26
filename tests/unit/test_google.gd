extends TestCase
## Google sign-in pieces that talk to real Google: the authorization URL we
## send the browser to, and the checks on the ID token Google returns.

const CLIENT := "123-abc.apps.googleusercontent.com"
const REDIRECT := "http://localhost:8081/auth/google/callback"


func _jwt(claims: Dictionary) -> String:
	return "%s.%s.%s" % [
		Tokens.b64url('{"alg":"RS256","typ":"JWT"}'.to_utf8_buffer()),
		Tokens.b64url(JSON.stringify(claims).to_utf8_buffer()),
		Tokens.b64url("signature".to_utf8_buffer())]


func _claims(overrides: Dictionary = {}) -> Dictionary:
	var c := {
		"iss": "https://accounts.google.com", "aud": CLIENT, "sub": "1098765",
		"email": "Alice@Gmail.com", "email_verified": true, "name": "Alice A",
		"nonce": "n0nce", "exp": int(Time.get_unix_time_from_system()) + 3600,
	}
	c.merge(overrides, true)
	return c


func test_authorization_url() -> void:
	var g := GoogleAuth.new(CLIENT, "secret", REDIRECT, null)
	var r := g.start("device1", 7)
	check(r.url.begins_with("https://accounts.google.com/o/oauth2/v2/auth?"), "google endpoint")
	var q := HttpServer.parse_query(r.url.substr(r.url.find("?") + 1))
	eq(q.client_id, CLIENT)
	eq(q.redirect_uri, REDIRECT, "redirect uri must match the one registered in Google Cloud exactly")
	eq(q.response_type, "code")
	eq(q.scope, "openid email profile")
	eq(q.state, r.login_id, "state = login id")
	eq(q.code_challenge_method, "S256")
	var verifier: String = g._attempts[r.login_id].verifier
	eq(q.code_challenge, Tokens.b64url(Tokens.sha256(verifier.to_ascii_buffer())), "PKCE challenge = S256(verifier)")
	check(verifier.length() >= 43 and verifier.length() <= 128, "PKCE verifier length 43..128")
	eq(q.nonce, g._attempts[r.login_id].nonce, "nonce stored for the token check")
	check(r.url.contains("scope=openid%20email%20profile"), "spaces encoded as %20")


func test_attempt_limits_and_polling() -> void:
	var g := GoogleAuth.new(CLIENT, "secret", REDIRECT, null)
	var first := g.start("d", 1)
	for i in 4:
		g.start("d", 1)
	var pending := 0
	for s in g._attempts:
		if g._attempts[s].conn_id == 1:
			pending += 1
	eq(pending, GoogleAuth.MAX_ATTEMPTS_PER_CONN, "per-connection cap")
	eq(g.poll(first.login_id, first.poll_token).status, "unknown", "oldest attempt was dropped")
	var r := g.start("d", 2)
	eq(g.poll(r.login_id, "wrong-token").status, "unknown", "poll needs the secret poll token")
	eq(g.poll(r.login_id, r.poll_token).status, "pending")

	# Finished: every copy of the app that started it collects a session of its own.
	g.complete(r.login_id, {"ok": true, "user": {"id": "u1"}, "session_id": "s1"})
	var c1 := g.poll(r.login_id, r.poll_token)
	eq(c1.status, "done", "first copy")
	eq(c1.get("session", {}).get("session_id"), "s1", "first copy gets the session made at sign-in")
	var c2 := g.poll(r.login_id, r.poll_token)
	eq([c2.status, c2.get("user_id"), c2.has("session")], ["done", "u1", false], "a later copy gets the account, for a new session")
	eq(g.poll(r.login_id, "wrong-token").status, "unknown", "still needs the poll token")
	for i in GoogleAuth.MAX_COLLECTS - 2:
		eq(g.poll(r.login_id, r.poll_token).status, "done")
	eq(g.poll(r.login_id, r.poll_token).status, "unknown", "at most MAX_COLLECTS copies")

	# A failure stays readable for every copy.
	var f := g.start("d", 3)
	g._fail(f.login_id, "access_denied")
	eq(g.poll(f.login_id, f.poll_token).status, "failed")
	eq(g.poll(f.login_id, f.poll_token).get("reason"), "access_denied", "a second copy sees it too")


func test_id_token_checks() -> void:
	var ok := GoogleAuth.identity_from_id_token(_jwt(_claims()), CLIENT, "n0nce")
	eq(ok, {"sub": "google:1098765", "email": "Alice@Gmail.com", "name": "Alice A", "sure": true}, "valid token")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"iss": "accounts.google.com"})), CLIENT, "n0nce").has("sub"), true, "short issuer form accepted")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"email_verified": "true"})), CLIENT, "n0nce").has("sub"), true, "string 'true' accepted")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"aud": "other-app"})), CLIENT, "n0nce").error, "bad_audience")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"iss": "https://evil.example"})), CLIENT, "n0nce").error, "bad_issuer")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"exp": 1000})), CLIENT, "n0nce").error, "expired_id_token")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"nonce": "replayed"})), CLIENT, "n0nce").error, "bad_nonce")
	eq(GoogleAuth.identity_from_id_token(_jwt(_claims({"email_verified": false})), CLIENT, "n0nce").error, "email_not_verified")
	eq(GoogleAuth.identity_from_id_token("not-a-jwt", CLIENT, "n0nce").error, "malformed_id_token")


## A throwaway P-256 key, for tests only.
const TEST_PUSH_KEY := "LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0tCk1JR0hBZ0VBTUJNR0J5cUdTTTQ5QWdFR0NDcUdTTTQ5QXdFSEJHMHdhd0lCQVFRZ3JaYjNIZzNheWRzRUZiK1MKQ1dWQm9PTkRPSVRYdmFjbUh2cGU0ekdJYWFXaFJBTkNBQVNQVSs0WmJ4cjhQcXd4dGJYL3dSdk9GdHlMcTNiQgo1MUgxaXhLQ1VrcFJEWjhvQ2ZvTkxGUTAzY2ZRb1NLNXVRR1NqY0RQM25FTEVEbGo4N3V0K1YzeAotLS0tLUVORCBQUklWQVRFIEtFWS0tLS0tCg=="


## Web push signing (VAPID, ES256): the format push services expect.
func test_push_signing() -> void:
	var key := CryptoKey.new()
	eq(key.load_from_string(Marshalls.base64_to_utf8(TEST_PUSH_KEY)), OK, "key loads")
	var pub := PushService.raw_public_key(key)
	eq(pub.size(), 65, "uncompressed point")
	eq(pub[0], 4, "starts with 0x04")
	var jwt := PushService.sign_jwt({"aud": "https://push.example.com", "exp": 2000000000, "sub": "https://example.com"}, key)
	var parts := jwt.split(".")
	eq(parts.size(), 3, "header.claims.signature")
	eq(Tokens.b64url_decode(parts[0]).get_string_from_utf8(), '{"typ":"JWT","alg":"ES256"}', "header")
	eq(Tokens.b64url_decode(parts[2]).size(), 64, "signature is r||s, 64 bytes")
	# The raw signature is the DER one, re-encoded: check against Crypto.verify.
	var hash := Tokens.sha256((parts[0] + "." + parts[1]).to_utf8_buffer())
	var der := Crypto.new().sign(HashingContext.HASH_SHA256, hash, key)
	check(Crypto.new().verify(HashingContext.HASH_SHA256, hash, der, key), "DER signature verifies")
	var raw := PushService.der_to_raw(der)
	eq(raw.size(), 64, "DER -> 64 bytes")
	var svc := PushService.new(null, null, TEST_PUSH_KEY, "https://example.com")
	check(svc.configured(), "configured with a key")
	eq(svc.public_key(), PushService._b64url(pub), "public key for apps, base64url")
	check(not PushService.new(null, null, "", "").configured(), "no key: off")


func test_configured_flags() -> void:
	check(not GoogleAuth.new("", "", REDIRECT, null).configured(), "no client id -> off")
	check(not GoogleAuth.new(CLIENT, "", REDIRECT, null).configured(), "no secret -> off")
	check(GoogleAuth.new(CLIENT, "secret", REDIRECT, null).configured(), "id + secret -> on")

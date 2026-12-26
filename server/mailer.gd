class_name Mailer
extends RefCounted
## Sends Boogawise's emails ("ann invited you to a group", and for signing in
## with a password: a code, and a notice when it was changed) through Resend
## (https://resend.com/docs/api-reference/emails/send-email).
## Needs a sending-only API key (settings.env RESEND_API_KEY) and a domain
## that is verified there. Without a key, or without a public https address
## to link to, inviting by email is off.
##
## Addresses are never logged. The opt-out list and the sending limits only
## keep a keyed hash of an address (address_id), not the address.

const URL := "https://api.resend.com/emails"
const TRIES := 3
const STOP_PATH := "/auth/email/stop"

var db: ServerDB
var host: Node           # parent for the HTTPRequest
var from := ""           # "Boogawise <invites@mail.example.com>"
var site := ""           # "https://example.com"
var retry_wait_s := 1.0
## func(headers: PackedStringArray, body: String) -> {"status": int, "body": String}
## (status 0 = no answer). Tests substitute a fake.
var sender: Callable
var logger: Callable = func(_line: String): pass
var _key := ""
var _secret: PackedByteArray


func _init(p_db: ServerDB, p_host: Node, api_key: String, p_from: String, p_site: String) -> void:
	db = p_db
	host = p_host
	from = p_from
	site = p_site.trim_suffix("/")
	sender = _send_http
	_key = api_key.strip_edges()
	var hex := db.get_meta_value("email_secret", "")
	if hex == "":
		hex = Crypto.new().generate_random_bytes(32).hex_encode()
		db.set_meta_value("email_secret", hex)
	_secret = hex.hex_decode()


func configured() -> bool:
	return _key != "" and from != "" and site.begins_with("https://")


# ================================================================ addresses

## An address we're willing to send to, lower-cased, or "". Stricter than
## Schema.normalize_email(): plain ASCII, one recipient, nothing clever.
static func sendable(v: Variant) -> String:
	var e := Schema.normalize_email(v)
	var m := RegEx.create_from_string("^[a-z0-9!#$%&'*+/=?^_`{|}~-]+(\\.[a-z0-9!#$%&'*+/=?^_`{|}~-]+)*@([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)+[a-z][a-z0-9-]*[a-z0-9]$").search(e)
	return e if m != null and m.get_end() == e.length() and e.find("@") <= 64 else ""


## A keyed hash standing for an address: the same one for the ways of writing
## one mailbox ("a.b+x@gmail.com" is "ab@gmail.com"), so limits and "don't
## email me again" can't be got around with those.
func address_id(email: String) -> String:
	var name := email.get_slice("@", 0).get_slice("+", 0)
	var domain := email.get_slice("@", 1)
	if domain in ["gmail.com", "googlemail.com"]:
		name = name.replace(".", "")
		domain = "gmail.com"
	return _mac("address:%s@%s" % [name, domain])


## The secret part of someone's "don't email me again" link.
func stop_token(email: String) -> String:
	var id := address_id(email)
	return id + "." + _mac("stop:" + id)


## Whose link this is (an address_id), or "" for one we didn't make.
func stop_token_address(token: Variant) -> String:
	if not (token is String) or token.length() > 200 or token.count(".") != 1:
		return ""
	var id: String = token.get_slice(".", 0)
	var ok := Tokens.constant_time_equal(token.get_slice(".", 1).to_utf8_buffer(), _mac("stop:" + id).to_utf8_buffer())
	return id if ok else ""


func _mac(text: String) -> String:
	return Tokens.b64url(Crypto.new().hmac_digest(HashingContext.HASH_SHA256, _secret, text.to_utf8_buffer()))


# ================================================================ the email

## Emails an invite. `invite`: {"email", "by" (username), "group", "token",
## "expires_at"}. Trying again with the same `idempotency_key` never sends it
## twice. Returns "" when Resend took it, else an error code.
func send_invite(invite: Dictionary, idempotency_key: String) -> String:
	var stop_url := "%s%s?t=%s" % [site, STOP_PATH, stop_token(invite.email)]
	var mail := compose(invite.by, invite.group, "%s/#join=%s" % [site, invite.token], stop_url, int(invite.expires_at))
	# Mail apps show their own "unsubscribe" button for these (RFC 8058).
	mail["headers"] = {"List-Unsubscribe": "<%s>" % stop_url, "List-Unsubscribe-Post": "List-Unsubscribe=One-Click"}
	return await _deliver(invite.email, mail, idempotency_key)


## The code that proves someone reads this address (to make an account or
## replace a password). Like send_invite().
func send_code(email: String, code: String, idempotency_key: String) -> String:
	return await _deliver(email, _plain_mail("Your Boogawise code", ["Your code is", code.left(4) + " " + code.substr(4),
		"Type it in Boogawise to choose your password. It works for 10 minutes.",
		"Never give this code to anyone: with it, they could get into your account. Didn't ask for it? Ignore this email. Nothing changes without the code."]), idempotency_key)


## Tells the owner their password was changed, in case it wasn't them.
func send_password_changed(email: String, idempotency_key: String) -> String:
	return await _deliver(email, _plain_mail("Your Boogawise account has a new password", ["Your account has a new password", "",
		"It works from now on, and every other device was signed out.",
		"Wasn't this you? Someone can read your email. Secure your mailbox first, then choose \"Forgot your password?\" in Boogawise."]), idempotency_key)


## lines: [heading, something big or "", text, small print]
func _plain_mail(subject: String, lines: Array) -> Dictionary:
	var html := """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Boogawise</title></head>
<body style="margin:0;background:#fff8f8;color:#2a2433;font-family:system-ui,-apple-system,'Segoe UI',Roboto,Arial,sans-serif">
<div style="max-width:480px;margin:0 auto;padding:32px 24px">
<h1 style="font-size:20px;line-height:1.3;margin:0 0 16px">%s</h1>%s
<p style="font-size:16px;line-height:1.5;margin:0 0 24px">%s</p>
<p style="font-size:14px;line-height:1.5;color:#76687a;margin:0;padding-top:16px;border-top:1px solid #efdfe4">%s<br><a href="%s/privacy.html" style="color:#a33656">Privacy and contact</a></p>
</div></body></html>""" % [str(lines[0]).xml_escape(), ("\n<p style=\"font-size:32px;font-weight:bold;letter-spacing:6px;margin:0 0 16px\">%s</p>" % str(lines[1]).xml_escape()) if lines[1] != "" else "",
		str(lines[2]).xml_escape(), str(lines[3]).xml_escape(), site.xml_escape(true)]
	var text := "\n\n".join(lines.filter(func(l): return l != "")) + "\n\nPrivacy and contact: %s/privacy.html\n" % site
	return {"subject": subject, "html": html, "text": text}


## Hands an email to Resend. Returns "" when it took it, else an error code.
func _deliver(to: String, mail: Dictionary, idempotency_key: String) -> String:
	mail["from"] = from
	mail["to"] = [to]
	var body := JSON.stringify(mail)
	var headers := PackedStringArray(["Authorization: Bearer " + _key, "Content-Type: application/json", "Idempotency-Key: " + idempotency_key])
	for i in TRIES:
		if i > 0:
			await host.get_tree().create_timer(retry_wait_s * i).timeout
		var r: Dictionary = await sender.call(headers, body)
		var status := int(r.get("status", 0))
		if status >= 200 and status < 300:
			return ""
		var problem: Variant = JSON.parse_string(str(r.get("body", ""))) if str(r.get("body", "")).begins_with("{") else null
		var why := str(problem.get("name", "")).left(60) if problem is Dictionary else ""
		logger.call("email: Resend answered %d %s" % [status, why])
		if why.contains("quota"):
			return "invite_limit_all"
		if status != 0 and status != 429 and status < 500:
			break  # our mistake (key, domain, address): the same again won't help
	return "email_failed"


## The email's subject, html and text.
func compose(by: String, group: String, join_url: String, stop_url: String, expires_at: int) -> Dictionary:
	var named := presentable(group)
	var d := Time.get_date_dict_from_unix_time(expires_at)
	var until := "%d %s %d" % [d.day, ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][d.month - 1], d.year]
	var what := "\"%s\"" % named if named != "" else "a group"
	var title := "%s invited you to %s" % [no_links(by), no_links(what)]
	var about := "Boogawise keeps track of shared expenses: who paid for what, and who owes whom."
	var how := "You make an account with Google, or with your email address and a password. The link is only for you: it works once, until %s." % until
	var why := "You got this because %s, who uses Boogawise, entered your address to invite you. If you don't know them, ignore this email and nothing happens." % no_links(by)
	var small := "font-size:14px;line-height:1.5;color:#76687a"
	var html := """<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Boogawise</title></head>
<body style="margin:0;background:#fff8f8;color:#2a2433;font-family:system-ui,-apple-system,'Segoe UI',Roboto,Arial,sans-serif">
<div style="max-width:480px;margin:0 auto;padding:32px 24px">
<h1 style="font-size:22px;line-height:1.3;margin:0 0 16px">%s</h1>
<p style="font-size:16px;line-height:1.5;margin:0 0 24px">%s</p>
<p style="margin:0 0 24px"><a href="%s" style="display:inline-block;padding:14px 28px;background:#c4456a;color:#ffffff;border-radius:12px;font-size:16px;text-decoration:none">Join the group</a></p>
<p style="%s;margin:0 0 8px">%s</p>
<p style="%s;margin:0 0 24px;word-break:break-all">If the button doesn't work, open this address: %s</p>
<p style="%s;margin:0;padding-top:16px;border-top:1px solid #efdfe4">%s<br><a href="%s" style="color:#a33656">Don't email me again</a> &middot; <a href="%s/privacy.html" style="color:#a33656">Privacy and contact</a></p>
</div></body></html>""" % [title.xml_escape(), about, join_url.xml_escape(true), small, how.xml_escape(), small, join_url.xml_escape(),
		small, why.xml_escape(), stop_url.xml_escape(true), site.xml_escape(true)]
	var text := "%s\n\n%s\n\nJoin the group: %s\n\n%s\n\n--\n%s\nDon't email me again: %s\nPrivacy and contact: %s/privacy.html\n" % [
		title, about, join_url, how, why, stop_url, site]
	return {"subject": "%s invited you to %s on Boogawise" % [by, what], "html": html, "text": text}


## A group's name as it may appear in an email to a stranger: one short line,
## or "" when it could be bait (a web or email address, or a phone number).
static func presentable(group: String) -> String:
	var s := ServerRoot.one_line(group).strip_edges()
	if RegEx.create_from_string("(?i)(://|www\\.|@|[\\p{L}0-9-]\\.[\\p{L}]{2,})").search(s) != null:
		return ""
	var digits := 0
	for c in s:
		if c >= "0" and c <= "9":
			digits += 1
	return "" if digits >= 7 else (s if s.length() <= 60 else s.left(59) + "…")


## Mail apps turn "ann.lee" into a web link; an invisible joiner after the dot stops that.
static func no_links(s: String) -> String:
	return s.replace(".", "." + char(0x2060))


func _send_http(headers: PackedStringArray, body: String) -> Dictionary:
	var req := HTTPRequest.new()
	req.timeout = 10.0
	req.max_redirects = 0
	host.add_child(req)
	if req.request(URL, headers, HTTPClient.METHOD_POST, body) != OK:
		req.queue_free()
		return {"status": 0}
	var res: Array = await req.request_completed
	req.queue_free()
	if res[0] != HTTPRequest.RESULT_SUCCESS:
		return {"status": 0}
	return {"status": int(res[1]), "body": (res[3] as PackedByteArray).get_string_from_utf8()}

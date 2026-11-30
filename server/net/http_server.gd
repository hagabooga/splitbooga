class_name HttpServer
extends RefCounted
## Minimal HTTP/1.1 responder on TCPServer, used only for the Google OAuth
## redirect (/auth/google/callback) and /healthz. One request per
## connection, GET only, no request bodies. Behind Caddy in production.

const MAX_REQUEST_BYTES := 16 * 1024
const TIMEOUT_MS := 15_000
const REASONS := {200: "OK", 400: "Bad Request", 404: "Not Found", 405: "Method Not Allowed", 431: "Request Header Fields Too Large", 500: "Internal Server Error"}

## func(method: String, path: String, query: Dictionary) -> Dictionary
## {"status": int, "type": String, "body": String}; may be a coroutine.
var handler: Callable

var _tcp := TCPServer.new()
var _clients := []


func listen(port: int, bind: String = "*") -> Error:
	return _tcp.listen(port, bind)


func port() -> int:
	return _tcp.get_local_port()


func stop() -> void:
	for c in _clients:
		c.peer.disconnect_from_host()
	_clients.clear()
	_tcp.stop()


func poll() -> void:
	while _tcp.is_connection_available():
		_clients.append({"peer": _tcp.take_connection(), "buf": PackedByteArray(), "t0": Time.get_ticks_msec(), "busy": false, "close_at": 0})
	var now := Time.get_ticks_msec()
	for c in _clients.duplicate():
		var peer: StreamPeerTCP = c.peer
		peer.poll()
		if c.close_at > 0:
			if now >= c.close_at:
				peer.disconnect_from_host()
				_clients.erase(c)
			continue
		if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_clients.erase(c)
			continue
		if c.busy:
			continue
		if now - c.t0 > TIMEOUT_MS:
			peer.disconnect_from_host()
			_clients.erase(c)
			continue
		var n := peer.get_available_bytes()
		if n > 0:
			var r := peer.get_partial_data(n)
			if r[0] == OK:
				c.buf.append_array(r[1])
		var head: String = c.buf.get_string_from_ascii()
		var end := head.find("\r\n\r\n")
		if end >= 0:
			c.busy = true
			_serve(c, head.substr(0, end))
		elif c.buf.size() > MAX_REQUEST_BYTES:
			c.busy = true
			_send(c, 431, "text/plain", "request too large")


func _serve(c: Dictionary, head: String) -> void:
	var request_line := head.get_slice("\r\n", 0).split(" ")
	if request_line.size() < 3:
		_send(c, 400, "text/plain", "bad request")
		return
	var method := request_line[0]
	var target := request_line[1]
	var path := target
	var query := {}
	var q := target.find("?")
	if q >= 0:
		path = target.substr(0, q)
		query = parse_query(target.substr(q + 1))
	var res: Variant = await handler.call(method, path, query)
	if not (res is Dictionary):
		_send(c, 500, "text/plain", "internal error")
		return
	_send(c, int(res.get("status", 200)), str(res.get("type", "text/plain")), res.get("body", ""))


## body: String (sent as UTF-8 text) or PackedByteArray (sent as-is).
func _send(c: Dictionary, status: int, type: String, body: Variant) -> void:
	var b: PackedByteArray = body if body is PackedByteArray else str(body).to_utf8_buffer()
	var ctype := type + ("; charset=utf-8" if type.begins_with("text/") or type.ends_with("javascript") or type.ends_with("json") else "")
	var head := "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %d\r\nConnection: close\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nX-Content-Type-Options: nosniff\r\n\r\n" % [
		status, REASONS.get(status, "OK"), ctype, b.size()]
	var data := head.to_utf8_buffer()
	data.append_array(b)
	var peer: StreamPeerTCP = c.peer
	if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
		peer.put_data(data)
	c.close_at = Time.get_ticks_msec() + 200  # let the kernel flush before closing


static func parse_query(s: String) -> Dictionary:
	var out := {}
	for pair in s.split("&", false):
		var eq := pair.find("=")
		var k := pair if eq < 0 else pair.substr(0, eq)
		var v := "" if eq < 0 else pair.substr(eq + 1)
		out[k.replace("+", " ").uri_decode()] = v.replace("+", " ").uri_decode()
	return out

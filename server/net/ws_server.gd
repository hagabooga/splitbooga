class_name WsServer
extends RefCounted
## Plain WebSocket server on Godot's TCPServer + WebSocketPeer.accept_stream().
## TLS is terminated in front of it (Caddy), so this listens on plain ws://.
## Call poll() every frame.

const HANDSHAKE_TIMEOUT_MS := 10_000
const INBOUND_BUFFER := 1 << 18   # 256 KiB: largest accepted message
const OUTBOUND_BUFFER := 1 << 22  # 4 MiB


class Conn extends RefCounted:
	var id: int
	var ws: WebSocketPeer
	var ip: String
	## Whose limits this counts for: the visitor's internet address (behind
	## Caddy, which passes it on as /ws?ip=...; for IPv6 the network it's in).
	var place := ""
	var opened_ms: int
	var open := false
	var closed := false
	var user_id := ""
	var session_id := ""
	var device_id := ""
	var tokens := -1.0      # request rate-limit bucket (-1 = not started)
	var refill_ms := 0

	## Token bucket: true if a request may proceed now.
	func take_token(rate_per_s: float, burst: float) -> bool:
		var now := Time.get_ticks_msec()
		if tokens < 0.0:
			tokens = burst
			refill_ms = now
		tokens = minf(burst, tokens + (now - refill_ms) / 1000.0 * rate_per_s)
		refill_ms = now
		if tokens < 1.0:
			return false
		tokens -= 1.0
		return true


var on_open: Callable      # func(conn)
var on_message: Callable   # func(conn, text: String)
var on_close: Callable     # func(conn)

var _tcp := TCPServer.new()
var _conns := {}  # id -> Conn
var _next_id := 1


func listen(port: int, bind: String = "*") -> Error:
	return _tcp.listen(port, bind)


func port() -> int:
	return _tcp.get_local_port()


func connection_count() -> int:
	return _conns.size()


func get_conn(id: int) -> Conn:
	return _conns.get(id)


## Connections beyond this are refused at accept time.
var max_connections := 5000


func connections() -> Array:
	return _conns.values()


func poll() -> void:
	while _tcp.is_connection_available():
		var stream := _tcp.take_connection()
		if _conns.size() >= max_connections:
			stream.disconnect_from_host()
			continue
		var ws := WebSocketPeer.new()
		ws.inbound_buffer_size = INBOUND_BUFFER
		ws.outbound_buffer_size = OUTBOUND_BUFFER
		ws.max_queued_packets = 4096
		ws.heartbeat_interval = 30.0  # notices dead phones; keeps a proxy (Cloudflare: 100 s) from closing quiet ones
		if ws.accept_stream(stream) != OK:
			continue
		var c := Conn.new()
		c.id = _next_id
		_next_id += 1
		c.ws = ws
		c.ip = stream.get_connected_host()
		c.opened_ms = Time.get_ticks_msec()
		_conns[c.id] = c

	for id in _conns.keys():
		var c: Conn = _conns[id]
		c.ws.poll()
		match c.ws.get_ready_state():
			WebSocketPeer.STATE_CONNECTING:
				if Time.get_ticks_msec() - c.opened_ms > HANDSHAKE_TIMEOUT_MS:
					_drop(c)
			WebSocketPeer.STATE_OPEN:
				if not c.open:
					c.open = true
					c.place = place_of(c.ws.get_requested_url(), c.ip)
					if on_open.is_valid():
						on_open.call(c)
				while c.ws.get_available_packet_count() > 0:
					var pkt := c.ws.get_packet()
					if c.ws.was_string_packet() and on_message.is_valid():
						on_message.call(c, pkt.get_string_from_utf8())
			WebSocketPeer.STATE_CLOSED:
				_drop(c)


static func place_of(url: String, peer: String) -> String:
	return visitor(url.get_slice("?ip=", 1).uri_decode() if url.contains("?ip=") else "", peer)


## The same for an address that Caddy passed on ("" = it didn't).
static func visitor(ip: String, peer: String) -> String:
	if not ip.is_valid_ip_address() or not ["127.0.0.1", "::1", "0:0:0:0:0:0:0:1"].has(peer):  # (only Caddy may say so)
		ip = peer
	if not ip.contains(":"):
		return ip
	# One IPv6 household has 2^64 addresses: count its network (the first 4 groups).
	var head := ip.get_slice("::", 0).split(":", false)
	while head.size() < 4 and ip.contains("::"):
		head.append("0")
	return ":".join(head.slice(0, 4)).to_lower()


func send(c: Conn, text: String) -> void:
	if c.open and not c.closed and c.ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
		c.ws.send_text(text)


func close(c: Conn, code: int = 1000, reason: String = "") -> void:
	c.ws.close(code, reason)


func stop() -> void:
	for id in _conns.keys():
		var c: Conn = _conns[id]
		c.ws.close(1001, "server shutdown")
		_drop(c)
	_tcp.stop()


func _drop(c: Conn) -> void:
	if c.closed:
		return
	c.closed = true
	_conns.erase(c.id)
	if c.open and on_close.is_valid():
		on_close.call(c)

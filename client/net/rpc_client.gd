class_name RpcClient
extends Node
## WebSocket JSON-RPC client. `await request(...)` returns
## {"ok": true, "r": {...}} or {"ok": false, "e": {"code": ..., "msg": ...}}.

signal opened
signal closed(code: int, reason: String)
signal event(method: String, params: Dictionary)


class Pending extends RefCounted:
	signal done(res: Dictionary)
	var deadline_ms: int
	var quiet := false


## Requests the person isn't waiting for (background reports): not "busy".
const QUIET := [Protocol.CLIENT_REPORT]


var url := ""
var _ws: WebSocketPeer
var _is_open := false
var _next_id := 1
var _pending := {}  # id -> Pending


func open(p_url: String) -> Error:
	close_now()
	url = p_url
	_ws = WebSocketPeer.new()
	_ws.inbound_buffer_size = 1 << 22   # pull pages can be large
	_ws.outbound_buffer_size = 1 << 21
	_ws.max_queued_packets = 4096
	var err := _ws.connect_to_url(url)
	if err != OK:
		_ws = null
	return err


func is_open() -> bool:
	return _is_open


func is_connecting() -> bool:
	return _ws != null and not _is_open


func close_now() -> void:
	if _ws == null:
		return
	_ws.close()
	_ws = null
	var was_open := _is_open
	_is_open = false
	_fail_all("disconnected")
	if was_open:
		closed.emit(1000, "closed by client")


func request(method: String, params: Dictionary = {}, timeout_s: float = 20.0) -> Dictionary:
	if not _is_open:
		return {"ok": false, "e": {"code": "offline", "msg": ""}}
	var id := _next_id
	_next_id += 1
	var p := Pending.new()
	p.deadline_ms = Time.get_ticks_msec() + int(timeout_s * 1000.0)
	p.quiet = method in QUIET
	_pending[id] = p
	var err := _ws.send_text(Protocol.encode(Protocol.req(id, method, params)))
	if err != OK:
		_pending.erase(id)
		return {"ok": false, "e": {"code": "send_failed", "msg": str(err)}}
	var res: Dictionary = await p.done
	return res


## Waiting for the server to answer something (the loading bar shows).
func busy() -> bool:
	for p: Pending in _pending.values():
		if not p.quiet:
			return true
	return false


func _process(_delta: float) -> void:
	if _ws == null:
		return
	_ws.poll()
	var st := _ws.get_ready_state()
	if st == WebSocketPeer.STATE_OPEN:
		if not _is_open:
			_is_open = true
			opened.emit()
		while _ws != null and _ws.get_available_packet_count() > 0:
			_handle(_ws.get_packet().get_string_from_utf8())
	elif st == WebSocketPeer.STATE_CLOSED:
		var code := _ws.get_close_code()
		var reason := _ws.get_close_reason()
		_ws = null
		_is_open = false
		_fail_all("disconnected")
		closed.emit(code, reason)
		return
	if not _pending.is_empty():
		var now := Time.get_ticks_msec()
		for id in _pending.keys():
			var p: Pending = _pending[id]
			if now > p.deadline_ms:
				_pending.erase(id)
				p.done.emit({"ok": false, "e": {"code": "timeout", "msg": ""}})


func _handle(text: String) -> void:
	var msg: Variant = Protocol.decode(text, true)  # from our own server, and can be big
	if not (msg is Dictionary):
		return
	match msg.get("t"):
		"res":
			var id: Variant = msg.get("id")
			if not _pending.has(id):
				return
			var p: Pending = _pending[id]
			_pending.erase(id)
			if msg.get("ok", false):
				p.done.emit({"ok": true, "r": msg.get("r", {})})
			else:
				p.done.emit({"ok": false, "e": msg.get("e", {"code": "error", "msg": ""})})
		"evt":
			var params: Variant = msg.get("p", {})
			event.emit(str(msg.get("m", "")), params if params is Dictionary else {})


func _fail_all(code: String) -> void:
	var pend := _pending
	_pending = {}
	for id in pend:
		pend[id].done.emit({"ok": false, "e": {"code": code, "msg": ""}})

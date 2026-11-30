class_name SyncEngine
extends Node
## Keeps one WebSocket to the server and replicates the local store.
##   OFFLINE -> CONNECTING -> (hello) -> ANON (connected, not signed in)
##                                    -> SYNCING -> LIVE
## In SYNCING the outbox is pushed first, then every scope is pulled, so the
## pull already contains the server's merge of our own ops. In LIVE it syncs
## again whenever a local op is queued, the server says "changed", or every
## 60 s. Reconnects with exponential backoff (1 s .. 60 s, jittered).

signal status_changed(status: String)
signal synced
signal op_rejected(op: Dictionary, reason: String)
signal auth_lost
signal server_event(method: String, params: Dictionary)

enum State { OFFLINE, CONNECTING, ANON, SYNCING, LIVE }
const STATUS_NAMES := ["offline", "connecting", "signed_out", "syncing", "online"]
const PERIODIC_MS := 60_000

var url := ""
var session: Session
var store: LocalStore   # null while signed out
var hlc: HLC            # null while signed out
var rpc: RpcClient
var enabled := true     # false = stay offline (airplane-mode toggle, tests)
var state := State.OFFLINE
var server_info := {}   # last hello result (google/dev_auth flags, ...)
var last_sync_ms := 0
var last_error := ""

var _backoff_s := 1.0
var _next_attempt_ms := 0
var _dirty := true
var _busy := false


func _ready() -> void:
	rpc = RpcClient.new()
	rpc.name = "Rpc"
	add_child(rpc)
	rpc.opened.connect(_on_opened)
	rpc.closed.connect(_on_closed)
	rpc.event.connect(_on_event)


func status() -> String:
	return STATUS_NAMES[state]


func is_online() -> bool:
	return state == State.ANON or state == State.SYNCING or state == State.LIVE


## Sync soon (after a local change, on app resume, pull-to-refresh...).
func sync_now() -> void:
	_dirty = true
	if state == State.OFFLINE:
		_next_attempt_ms = 0
		_backoff_s = 1.0


## Drops the connection and connects again right away (e.g. new server URL).
func reconnect() -> void:
	rpc.close_now()
	server_info = {}
	_set_state(State.OFFLINE)
	_next_attempt_ms = 0
	_backoff_s = 1.0


func set_enabled(on: bool) -> void:
	enabled = on
	if not on:
		rpc.close_now()
		_set_state(State.OFFLINE)
	else:
		sync_now()


## Called once sign-in succeeded on the current connection.
func begin_authed() -> void:
	if rpc.is_open() and store != null:
		_dirty = true
		_set_state(State.SYNCING)
		_sync()


## Called on sign-out: keep the connection, stop syncing.
func end_authed() -> void:
	store = null
	hlc = null
	if rpc.is_open():
		_set_state(State.ANON)


func _process(_delta: float) -> void:
	if not enabled:
		return
	var now := Time.get_ticks_msec()
	match state:
		State.OFFLINE:
			if now >= _next_attempt_ms:
				_set_state(State.CONNECTING)
				if rpc.open(url) != OK:
					_set_state(State.OFFLINE)
					_schedule_retry()
		State.LIVE:
			if not _busy and (_dirty or now - last_sync_ms > PERIODIC_MS):
				_set_state(State.SYNCING)
				_sync()


func _on_opened() -> void:
	var p := {"proto": Protocol.VERSION, "device_id": session.device_id}
	if session.access != "":
		p["access"] = session.access
	var r := await rpc.request(Protocol.HELLO, p)
	if not r.ok:
		last_error = str(r.e.get("code", ""))
		rpc.close_now()
		return
	server_info = r.r
	if store != null:
		store.bind_server(str(r.r.get("server_id", "")))
	if hlc != null:
		hlc.offset_ms = int(r.r.server_time) - HLC.wall_ms()
	_backoff_s = 1.0
	if r.r.authed:
		if r.r.get("user") is Dictionary:
			session.set_user(r.r.user)
		_start_sync_if_ready()
		return
	if session.refresh != "":
		var rr := await rpc.request(Protocol.AUTH_REFRESH, {"refresh": session.refresh})
		if rr.ok:
			session.set_tokens(rr.r.access, rr.r.refresh, rr.r.user)
			_start_sync_if_ready()
			return
		if rr.e.get("code") == "bad_refresh":
			# Signed out elsewhere or expired: local data stays, sign in again.
			session.clear_tokens()
			auth_lost.emit()
		else:
			last_error = str(rr.e.get("code", ""))
			rpc.close_now()
			return
	_set_state(State.ANON)


func _start_sync_if_ready() -> void:
	if store == null:
		_set_state(State.ANON)
		return
	_dirty = true
	_set_state(State.SYNCING)
	_sync()


func _sync() -> void:
	if _busy or store == null:
		return
	_busy = true
	_dirty = false
	last_error = ""
	var ok := await _push_all()
	if ok:
		ok = await _pull_all()
	_busy = false
	if ok and state == State.SYNCING:
		last_sync_ms = Time.get_ticks_msec()
		_set_state(State.LIVE)
		synced.emit()
	elif not ok and state == State.SYNCING:
		if last_error == "timeout":
			rpc.close_now()  # no answer: a dead connection (phone woke up), connect again
		elif last_error != "":
			_set_state(State.LIVE)  # server said no: try again at the next periodic sync


func _push_all() -> bool:
	var rounds := 0
	while store != null and not store.outbox.is_empty() and rounds < 1000:
		rounds += 1
		var batch: Array = store.outbox.slice(0, Protocol.PUSH_BATCH)
		var r := await rpc.request(Protocol.SYNC_PUSH, {"ops": batch})
		if not r.ok:
			last_error = str(r.e.get("code", ""))
			return false
		if store == null:
			return false
		if hlc != null:
			hlc.offset_ms = int(r.r.server_time) - HLC.wall_ms()
		var by_id := {}
		for op in batch:
			by_id[op.op_id] = op
		var acked := []
		var rejected := []
		var retried := 0
		for res in r.r.results:
			match res.get("status"):
				Protocol.OP_OK:
					acked.append(res.op_id)
				Protocol.OP_REJECTED:
					rejected.append(res.op_id)
					if by_id.has(res.op_id):
						op_rejected.emit(by_id[res.op_id], str(res.get("reason", "")))
				Protocol.OP_RETRY:
					retried += 1
					store.restamp(res.op_id, hlc.tick())
		store.ack(acked)
		store.reject(rejected)
		if retried > 0 and acked.is_empty() and rejected.is_empty():
			_dirty = true  # try those again on the next round
			break
	return true


func _pull_all() -> bool:
	for page in 1000:
		if store == null:
			return false
		var r := await rpc.request(Protocol.SYNC_PULL, {"cursors": store.cursors.duplicate()})
		if not r.ok:
			last_error = str(r.e.get("code", ""))
			return false
		if store == null:
			return false
		for s in r.r.removed:
			store.remove_scope(s)
		for chunk in r.r.scopes:
			if hlc != null:
				for row in chunk.rows:
					hlc.observe(Merge.max_stamp(row))
			store.apply_pull(chunk.scope, chunk.rows, chunk.activity, int(chunk.cursor))
		if not r.r.more:
			return true
	return true


## Connected and signed in (requests that need an account will work).
func is_authed() -> bool:
	return state == State.SYNCING or state == State.LIVE


func _on_event(method: String, params: Dictionary) -> void:
	if method == Protocol.EVT_CHANGED:
		_dirty = true
	elif method == Protocol.EVT_PROFILE and params.get("user") is Dictionary:
		session.set_user(params.user)
	server_event.emit(method, params)


func _on_closed(_code: int, _reason: String) -> void:
	_busy = false
	_set_state(State.OFFLINE)
	_schedule_retry()


func _schedule_retry() -> void:
	_next_attempt_ms = Time.get_ticks_msec() + int(_backoff_s * 1000.0 * randf_range(0.8, 1.2))
	_backoff_s = minf(_backoff_s * 2.0, 60.0)


func _set_state(s: State) -> void:
	if state != s:
		state = s
		status_changed.emit(status())

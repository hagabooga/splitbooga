class_name HLC
extends RefCounted
## Hybrid logical clock. Stamps look like "0001732800000000-00ff-<node>":
## 16-digit unix ms, 4-hex counter, node id. Because the first two parts are
## fixed width, plain String comparison gives a total order (ms, counter, node).
##
## `offset_ms` is (server time - local time) learned at connect, so a device
## with a wrong wall clock does not win (or lose) every conflict.

const MAX_COUNTER := 0xFFFF

var node_id: String
var offset_ms: int = 0
var last_ms: int = 0
var counter: int = 0


func _init(p_node_id: String) -> void:
	node_id = p_node_id


static func wall_ms() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)


func now_ms() -> int:
	return wall_ms() + offset_ms


## Returns a new stamp strictly greater than every stamp produced or observed so far.
func tick() -> String:
	var pt := now_ms()
	if pt > last_ms:
		last_ms = pt
		counter = 0
	else:
		counter += 1
		if counter > MAX_COUNTER:
			last_ms += 1
			counter = 0
	return make(last_ms, counter, node_id)


## Merges a remote stamp so later local stamps sort after it.
func observe(stamp: String) -> void:
	var p := parse(stamp)
	if p.is_empty():
		return
	var pt := now_ms()
	var rm: int = p.ms
	var rc: int = p.c
	var m: int = maxi(pt, maxi(last_ms, rm))
	if m == last_ms and m == rm:
		counter = maxi(counter, rc) + 1
	elif m == last_ms:
		counter += 1
	elif m == rm:
		counter = rc + 1
	else:
		counter = 0
	last_ms = m
	if counter > MAX_COUNTER:
		last_ms += 1
		counter = 0


static func make(ms: int, c: int, node: String) -> String:
	return "%016d-%04x-%s" % [ms, c, node]


static func parse(stamp: Variant) -> Dictionary:
	if not (stamp is String) or stamp.length() < 23 or stamp[16] != "-" or stamp[21] != "-":
		return {}
	var ms_s: String = stamp.substr(0, 16)
	var c_s: String = stamp.substr(17, 4)
	if not ms_s.is_valid_int() or not c_s.is_valid_hex_number():
		return {}
	return {"ms": ms_s.to_int(), "c": c_s.hex_to_int(), "node": stamp.substr(22)}


static func is_valid(stamp: Variant) -> bool:
	return not parse(stamp).is_empty()


static func physical_ms(stamp: String) -> int:
	var p := parse(stamp)
	return p.ms if not p.is_empty() else 0

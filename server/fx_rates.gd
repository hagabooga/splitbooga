class_name FxRates
extends RefCounted
## Keeps the day's exchange rates (European Central Bank reference rates via
## frankfurter.dev; free, no key, nothing about anyone is sent) in the
## database, refreshed twice a day. Apps receive them with every hello.

const URL := "https://api.frankfurter.dev/v1/latest?base=EUR"
const MAX_AGE_S := 12 * 3600

var db: ServerDB
var host: Node   # parent for the HTTPRequest
## func() -> Dictionary: the fetched rates or {}. Tests substitute a fake.
var fetch: Callable
var _busy := false


func _init(p_db: ServerDB, p_host: Node) -> void:
	db = p_db
	host = p_host
	fetch = _fetch_from_web


## {"date", "base", "rates"} or {} before the first fetch.
func current() -> Dictionary:
	var v: Variant = Protocol.decode(db.get_meta_value("fx", "{}"))
	return v if v is Dictionary else {}


## Fetches new rates when the stored ones are older than MAX_AGE_S.
func refresh_if_old() -> void:
	if _busy:
		return
	var age := int(Time.get_unix_time_from_system()) - int(db.get_meta_value("fx_fetched_unix", "0"))
	if age < MAX_AGE_S and not current().is_empty():
		return
	_busy = true
	var fx: Dictionary = await fetch.call()
	_busy = false
	if _valid(fx):
		db.set_meta_value("fx", JSON.stringify({"date": fx.date, "base": fx.base, "rates": fx.rates}))
		db.set_meta_value("fx_fetched_unix", str(int(Time.get_unix_time_from_system())))


func _fetch_from_web() -> Dictionary:
	var req := HTTPRequest.new()
	req.timeout = 20.0
	host.add_child(req)
	if req.request(URL) != OK:
		req.queue_free()
		return {}
	var res: Array = await req.request_completed
	req.queue_free()
	if res[0] != HTTPRequest.RESULT_SUCCESS or res[1] != 200:
		return {}
	var data: Variant = JSON.parse_string((res[3] as PackedByteArray).get_string_from_utf8())  # floats kept (rates)
	return data if data is Dictionary else {}


static func _valid(fx: Variant) -> bool:
	return fx is Dictionary and fx.get("base") is String and Schema.is_valid_date(fx.get("date")) \
		and fx.get("rates") is Dictionary and not fx.rates.is_empty()

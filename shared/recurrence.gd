class_name Recurrence
extends RefCounted
## Dates of a repeating expense, shared by app and server so both agree.
## A rule starting on the 31st falls on the last day of shorter months; one
## starting on 29 February falls on the 28th in other years.
## Each occurrence's expense id is derived from the rule id and the date, so
## the app and the server (or two devices) always create the SAME expense:
## a repeat can never be added twice.

const EVERY := ["week", "month", "year"]
const MAX_PER_RUN := 60   # catching up a rule that started long ago: at most this many at once


## The k-th date (k = 0 is `start`).
static func occurrence(start: String, every: String, k: int) -> String:
	var y := start.substr(0, 4).to_int()
	var m := start.substr(5, 2).to_int()
	var d := start.substr(8, 2).to_int()
	match every:
		"week":
			var unix := Time.get_unix_time_from_datetime_string(start + "T12:00:00") + k * 7 * 86400
			return Time.get_date_string_from_unix_time(unix)
		"month":
			var months := (m - 1) + k
			@warning_ignore("integer_division")
			y += months / 12
			m = months % 12 + 1
		"year":
			y += k
	return "%04d-%02d-%02d" % [y, m, mini(d, days_in_month(y, m))]


## Every date from `start` up to and including `until`, at most `limit`.
static func dates_until(start: String, every: String, until: String, limit: int = MAX_PER_RUN) -> Array:
	var out := []
	var k := 0
	while out.size() < limit:
		var date := occurrence(start, every, k)
		if date > until:
			break
		out.append(date)
		k += 1
	return out


## The first date after `after` (the next one to come).
static func next_after(start: String, every: String, after: String) -> String:
	var k := 0
	while k < 100000:
		var date := occurrence(start, every, k)
		if date > after:
			return date
		k += 1
	return ""


static func occurrence_id(rule_id: String, date: String) -> String:
	return Uuid7.from_name("recurring:%s:%s" % [rule_id, date])


static func days_in_month(y: int, m: int) -> int:
	if m == 2:
		return 29 if (y % 4 == 0 and y % 100 != 0) or y % 400 == 0 else 28
	return 30 if m in [4, 6, 9, 11] else 31


## "every month" etc.
static func describe(every: String) -> String:
	return "every " + every

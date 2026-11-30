class_name TestCase
extends RefCounted
## Base class for tests. Methods named test_* are run by tests/run_tests.gd
## (they may be coroutines). Any engine/script error logged while a test runs
## also fails that test.

var failures: Array = []
var tree: SceneTree


func check(cond: bool, msg: String = "check failed") -> void:
	if not cond:
		failures.append(msg)


func eq(actual: Variant, expected: Variant, msg: String = "") -> void:
	var same := false
	if (actual is Dictionary or actual is Array) and (expected is Dictionary or expected is Array):
		same = Protocol.canonical(actual) == Protocol.canonical(expected)
	else:
		same = typeof(actual) == typeof(expected) and actual == expected
	if not same:
		failures.append("%s expected <%s> got <%s>" % [msg, str(expected), str(actual)])


## Waits (frame by frame) until cond.call() is true. Returns false on timeout.
func wait_until(cond: Callable, timeout_s: float = 10.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while not cond.call():
		if Time.get_ticks_msec() > deadline:
			return false
		await tree.process_frame
	return true


func frames(n: int) -> void:
	for i in n:
		await tree.process_frame


## Real time passes (so HLC wall-clock parts differ between edits).
func sleep_ms(ms: int) -> void:
	await tree.create_timer(ms / 1000.0).timeout

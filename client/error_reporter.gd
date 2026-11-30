class_name ErrorReporter
extends Logger
## Collects the app's engine/script errors, plus a few "trace" lines about
## what the app was doing, so ClientApp can send them to the server's log:
## a phone's browser has no console anyone can read. Called from any thread.

const MAX_QUEUED := 40

var _mutex := Mutex.new()
var _lines: Array[String] = []
var _dropped := 0


func _log_error(function: String, file: String, line: int, code: String, rationale: String,
		_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
	if error_type == ERROR_TYPE_WARNING:
		return
	var text := "ERROR %s (%s:%d %s)" % [rationale if rationale != "" else code, file.get_file(), line, function]
	for bt in script_backtraces:
		for i in mini(bt.get_frame_count(), 4):
			text += " <- %s %s:%d" % [bt.get_frame_function(i), bt.get_frame_file(i).get_file(), bt.get_frame_line(i)]
	add(text)


## A step worth knowing about when something goes wrong later.
func add(text: String) -> void:
	_mutex.lock()
	if _lines.size() < MAX_QUEUED:
		_lines.append(text.left(800))
	else:
		_dropped += 1
	_mutex.unlock()


## Everything collected since the last call.
func take() -> Array:
	_mutex.lock()
	var out: Array = _lines.duplicate()
	if _dropped > 0:
		out.append("(%d more lines dropped)" % _dropped)
	_lines.clear()
	_dropped = 0
	_mutex.unlock()
	return out

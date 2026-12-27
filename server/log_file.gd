class_name LogFile
extends RefCounted
## A text file with one "[time] ..." line per event. The file before is kept as
## <path>.1; lines are gone after a limited time, as the privacy policy says.

const MAX_BYTES := 5 * 1024 * 1024
const KEEP_S := 14 * 86400

var path: String
var _file: FileAccess


func _init(p_path: String) -> void:
	path = p_path


## Appends the line (after the time) and returns it as written.
func add(line: String) -> String:
	var text := "[%s] %s" % [Time.get_datetime_string_from_system(true), one_line(line)]
	if _file != null and _file.get_length() > MAX_BYTES:
		_set_aside()
	if _file == null:
		if FileAccess.file_exists(path):
			_file = FileAccess.open(path, FileAccess.READ_WRITE)
			if _file != null and _file.get_length() > MAX_BYTES:
				_set_aside()
		if _file == null:
			_file = FileAccess.open(path, FileAccess.WRITE)
		if _file == null:
			return text
		_file.seek_end()
	_file.store_line(text)
	_file.flush()
	return text


## A file whose first line is older than KEEP_S is set aside; one set aside
## goes once its last line is that old. So nothing is older than twice KEEP_S.
func age() -> void:
	var before := path + ".1"
	var now := Time.get_unix_time_from_system()
	if FileAccess.file_exists(before) and now - FileAccess.get_modified_time(before) > KEEP_S:
		DirAccess.remove_absolute(before)
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	var first := f.get_line() if f else ""
	f = null
	var since := Time.get_unix_time_from_datetime_string(first.substr(1, 19)) if first.begins_with("[2") else 0
	if since > 0 and now - since >= KEEP_S:
		_set_aside()


func close() -> void:
	_file = null


func _set_aside() -> void:
	_file = null
	DirAccess.remove_absolute(path + ".1")
	DirAccess.rename_absolute(path, path + ".1")


## Text from outside can't start a new log line or control the terminal it's
## shown in: control characters become spaces.
static func one_line(s: String) -> String:
	var out := s
	for i in s.length():
		var u := s.unicode_at(i)
		if u < 32 or (u >= 127 and u < 160) or u == 0x2028 or u == 0x2029:
			out[i] = " "
	return out

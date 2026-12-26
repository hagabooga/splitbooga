extends SceneTree
## Headless test runner (no addons needed):
##   godot --headless --path . -s res://tests/run_tests.gd [-- --only=<file-substring>] [--part=1/3]
## --part=k/n runs every n-th test starting at the k-th, so n processes can share the work.
## Runs every test_* method in tests/unit/*.gd and tests/integration/*.gd.
## Exit code 0 = all passed.

class ErrorCatcher extends Logger:
	var errors: Array = []
	var mutex := Mutex.new()

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, _script_backtraces: Array[ScriptBacktrace]) -> void:
		if error_type == ERROR_TYPE_WARNING:
			return
		mutex.lock()
		errors.append("%s (%s:%d %s)" % [rationale if rationale != "" else code, file, line, function])
		mutex.unlock()

	func take() -> Array:
		mutex.lock()
		var out := errors.duplicate()
		errors.clear()
		mutex.unlock()
		return out


var _catcher := ErrorCatcher.new()


func _initialize() -> void:
	OS.add_logger(_catcher)
	_run()


func _run() -> void:
	var only := ""
	var part := 0
	var parts := 1
	var index := -1
	for a in OS.get_cmdline_user_args():
		if a.begins_with("--only="):
			only = a.substr(7)
		elif a.begins_with("--part="):
			part = a.substr(7).get_slice("/", 0).to_int() - 1
			parts = maxi(1, a.get_slice("/", 1).to_int())
	var files := []
	for dir in ["res://tests/unit", "res://tests/integration"]:
		for f in DirAccess.get_files_at(dir):
			if f.ends_with(".gd") and f.begins_with("test_") and (only == "" or f.contains(only)):
				files.append(dir + "/" + f)
	var passed := 0
	var failed := 0
	await process_frame  # nodes only count as in the tree once it runs
	var t_start := Time.get_ticks_msec()
	for path in files:
		_catcher.take()
		var script: GDScript = load(path)
		var load_errors := _catcher.take()
		# A script that doesn't compile (itself or a script it uses) still loads
		# as an object, with no methods: count it, or its tests silently vanish.
		if script == null or not script.can_instantiate() or not load_errors.is_empty():
			print("FAIL  %s  (could not load script)" % path)
			for e in load_errors:
				print("        - " + str(e))
			failed += 1
			continue
		for m in script.get_script_method_list():
			var name: String = m.name
			if not name.begins_with("test_"):
				continue
			index += 1
			if index % parts != part:
				continue
			var inst: TestCase = script.new()
			inst.tree = self
			_catcher.take()
			var t0 := Time.get_ticks_msec()
			await inst.call(name)
			var errs := _catcher.take()
			var problems: Array = inst.failures + errs.map(func(e): return "engine error: " + e)
			var label := "%s::%s" % [path.get_file().get_basename(), name]
			if problems.is_empty():
				passed += 1
				print("ok    %s  (%d ms)" % [label, Time.get_ticks_msec() - t0])
			else:
				failed += 1
				print("FAIL  %s" % label)
				for p in problems:
					print("        - " + str(p))
			if inst.has_method("cleanup"):
				await inst.call("cleanup")
	print("\n%d passed, %d failed  (%.1f s)" % [passed, failed, (Time.get_ticks_msec() - t_start) / 1000.0])
	OS.remove_logger(_catcher)
	quit(0 if failed == 0 and passed > 0 else 1)

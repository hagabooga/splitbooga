class_name ImagePicker
extends Node
## Lets the user choose a photo, per platform, without native plugins:
##   Web      <input type=file accept=image/*> through JavaScriptBridge
##            (on phones the browser offers the camera too)
##   Android  the system file picker (DisplayServer native dialog, Android 10+)
##   Desktop  native dialog, or Godot's FileDialog as a fallback
##   iOS      Godot has no native picker there yet: is_supported() is false,
##            receipts can still be viewed.
## Emits `picked(bytes)` or `cancelled`.

signal picked(bytes: PackedByteArray)
signal cancelled

var _js_callback = null  # JavaScriptObject; must stay referenced while the dialog is open


static func is_supported() -> bool:
	if OS.has_feature("web"):
		return true
	if DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		return true
	return not OS.has_feature("mobile")


func pick() -> void:
	if OS.has_feature("web"):
		_pick_web()
	elif DisplayServer.has_feature(DisplayServer.FEATURE_NATIVE_DIALOG_FILE):
		DisplayServer.file_dialog_show("Choose a receipt photo", "", "", false,
			DisplayServer.FILE_DIALOG_MODE_OPEN_FILE,
			PackedStringArray(["*.jpg, *.jpeg, *.png, *.webp ; Images"]), _on_native)
	else:
		_pick_fallback()


func _on_native(status: bool, paths: PackedStringArray, _filter: int) -> void:
	if not status or paths.is_empty():
		cancelled.emit.call_deferred()
		return
	var bytes := FileAccess.get_file_as_bytes(paths[0])
	if bytes.is_empty():
		cancelled.emit.call_deferred()
	else:
		picked.emit.call_deferred(bytes)


func _pick_fallback() -> void:
	var fd := FileDialog.new()
	fd.access = FileDialog.ACCESS_FILESYSTEM
	fd.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	fd.filters = PackedStringArray(["*.jpg, *.jpeg, *.png, *.webp ; Images"])
	fd.title = "Choose a receipt photo"
	fd.file_selected.connect(func(path: String):
		var bytes := FileAccess.get_file_as_bytes(path)
		if bytes.is_empty():
			cancelled.emit()
		else:
			picked.emit(bytes))
	fd.canceled.connect(func(): cancelled.emit())
	fd.visibility_changed.connect(func():
		if not fd.visible:
			fd.queue_free())
	add_child(fd)
	fd.popup_centered_ratio(0.9)


func _pick_web() -> void:
	_js_callback = JavaScriptBridge.create_callback(_on_web_file)
	var window = JavaScriptBridge.get_interface("window")
	window.splitboogaPicked = _js_callback
	JavaScriptBridge.eval("""
	(function () {
		var input = document.createElement('input');
		input.type = 'file';
		input.accept = 'image/*';
		var done = false;
		function finish(v) { if (!done) { done = true; window.splitboogaPicked(v); } }
		input.addEventListener('cancel', function () { finish(''); });
		input.onchange = function () {
			var f = input.files && input.files[0];
			if (!f) { finish(''); return; }
			var reader = new FileReader();
			reader.onload = function () {
				var s = String(reader.result);
				finish(s.substring(s.indexOf(',') + 1));
			};
			reader.onerror = function () { finish(''); };
			reader.readAsDataURL(f);
		};
		input.click();
	})();
	""", true)


func _on_web_file(args: Array) -> void:
	var b64 := str(args[0]) if args.size() > 0 else ""
	if b64 == "":
		cancelled.emit()
	else:
		picked.emit(Marshalls.base64_to_raw(b64))

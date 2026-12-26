class_name SyncBar
extends Control
## The app's loading bar, thin, under the top bar: shown while it syncs or
## waits for the server (see AppUI._update_status). A stripe slides across, as
## how long it takes isn't known up front. Hidden otherwise, and it only draws
## while it shows.

const HEIGHT := 3.0
const DELAY_MS := 250      # quicker than this: no bar at all
const LINGER_MS := 600     # once shown, it doesn't just flicker
const LOOP_S := 1.1        # one pass of the stripe

var color := Color("#89d8df")
var _on := false
var _since_ms := 0         # when the current wait began
var _until_ms := 0
var _alpha := 0.0
var _t := 0.0


func _init() -> void:
	custom_minimum_size.y = HEIGHT
	mouse_filter = MOUSE_FILTER_IGNORE


## Whether the app is busy now (called every frame by the shell).
func set_running(on: bool) -> void:
	var now := Time.get_ticks_msec()
	if on and not _on:
		_since_ms = now
	_on = on
	if on and now - _since_ms >= DELAY_MS:
		_until_ms = now + LINGER_MS


func _process(delta: float) -> void:
	var now := Time.get_ticks_msec()
	var showing := (_on and now - _since_ms >= DELAY_MS) or now < _until_ms
	if not showing and _alpha <= 0.0:
		return
	_alpha = move_toward(_alpha, 1.0 if showing else 0.0, delta * 6.0)
	_t = fmod(_t + delta / LOOP_S, 1.0)
	queue_redraw()


func _draw() -> void:
	if _alpha <= 0.0:
		return
	var w := size.x
	draw_rect(Rect2(0, 0, w, size.y), Color(color, 0.25 * _alpha))
	var seg := w * 0.35
	var x := -seg + ease(_t, -2.0) * (w + seg)  # quick through the middle
	draw_rect(Rect2(x, 0, seg, size.y), Color(color, _alpha))

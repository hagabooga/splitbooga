class_name Themes
extends RefCounted
## Which colours the app uses: this device's choice (the default: dark or
## light, whichever the device is set to), dark, light, or one of up to MAX_CUSTOM themes people make themselves, with
## every palette colour picked by hand (Account > Theme). Kept on this device
## (user://settings.cfg, section "ui").

const DEFAULT := "system"  # until someone picks one
const MAX_CUSTOM := 5
const NAME_MAX := 30
static var file := "user://settings.cfg"  # (tests point it elsewhere)


## "dark", "light", "system" or "custom:<id>" (one that still exists).
static func choice() -> String:
	var c := str(_load().get_value("ui", "theme", DEFAULT))
	if c.begins_with("custom:"):
		return c if not find(c.trim_prefix("custom:")).is_empty() else DEFAULT
	return c if c in ["dark", "light", "system"] else DEFAULT


static func set_choice(c: String) -> void:
	var cfg := _load()
	cfg.set_value("ui", "theme", c)
	cfg.save(file)


## The themes made on this device, oldest first: [{id, name, colors}], with
## colors {KEY: "#rrggbb"} (KEY from UiKit.COLOR_INFO).
static func custom() -> Array:
	var v: Variant = _load().get_value("ui", "custom_themes", [])
	var out := []
	if v is Array:
		for t in v:
			if t is Dictionary and str(t.get("id", "")) != "" and t.get("colors") is Dictionary:
				out.append({"id": str(t.id), "name": str(t.get("name", "Theme")), "colors": _clean(t.colors)})
	return out


static func find(id: String) -> Dictionary:
	for t in custom():
		if t.id == id:
			return t
	return {}


## The name a choice shows as: "Dark", "Light", "Same as this device" or the
## theme's own.
static func title_of(c: String) -> String:
	match c:
		"dark":
			return "Dark"
		"light":
			return "Light"
		"system":
			return "Same as this device"
	var t := find(c.trim_prefix("custom:"))
	return str(t.name) if not t.is_empty() else "Dark"


## Adds a theme (no id, or one not kept yet) or changes one. Returns
## {"ok": true, "id"} or {"ok": false, "error": "no_name" | "too_many"}.
static func save(t: Dictionary) -> Dictionary:
	var name := str(t.get("name", "")).strip_edges().left(NAME_MAX)
	if name == "":
		return {"ok": false, "error": "no_name"}
	var list := custom()
	var id := str(t.get("id", ""))
	var at := -1
	for i in list.size():
		if list[i].id == id:
			at = i
	var entry := {"id": id, "name": name, "colors": _clean(t.get("colors", {}))}
	if at >= 0:
		list[at] = entry
	else:
		if list.size() >= MAX_CUSTOM:
			return {"ok": false, "error": "too_many"}
		entry.id = _new_id(list)
		list.append(entry)
	_store(list)
	return {"ok": true, "id": entry.id}


## Removes a theme; if it was in use, back to the default.
static func delete(id: String) -> void:
	var was_used := str(_load().get_value("ui", "theme", "")) == "custom:" + id
	_store(custom().filter(func(t: Dictionary): return t.id != id))
	if was_used:
		set_choice(DEFAULT)


## The colours of a choice, every key: {KEY: Color}. `system_dark`: whether
## this device prefers dark (for "system").
static func palette(c: String, system_dark: bool) -> Dictionary:
	match c:
		"light":
			return _colors(UiKit.LIGHT)
		"system":
			return _colors(UiKit.DARK if system_dark else UiKit.LIGHT)
		"dark":
			return _colors(UiKit.DARK)
	var t := find(c.trim_prefix("custom:"))
	if t.is_empty():
		return _colors(UiKit.DARK)
	return _colors(t.colors)


## A full palette from `colors` ({KEY: "#rrggbb" or Color}); keys it lacks
## (colours added to the app after the theme was made) come from dark or
## light, whichever its background is nearer.
static func _colors(colors: Dictionary) -> Dictionary:
	var bg: Variant = colors.get("BG", UiKit.DARK.BG)
	var base: Dictionary = UiKit.DARK if Color(bg).get_luminance() < 0.5 else UiKit.LIGHT
	var out := {}
	for k in base:
		out[k] = Color(colors[k]) if colors.has(k) else Color(base[k])
	return out


## Only colours the app has, as "#rrggbb".
static func _clean(colors: Variant) -> Dictionary:
	var out := {}
	if colors is Dictionary:
		for k in colors:
			var v: Variant = colors[k]
			var c: Variant = v if v is Color else (Color(str(v)) if Color.html_is_valid(str(v)) else null)
			if UiKit.DARK.has(str(k)) and c != null:
				out[str(k)] = "#" + (c as Color).to_html(false)
	return out


static func _new_id(list: Array) -> String:
	var taken := list.map(func(t: Dictionary): return t.id)
	var crypto := Crypto.new()
	while true:
		var id := crypto.generate_random_bytes(4).hex_encode()
		if not taken.has(id):
			return id
	return ""


static func _load() -> ConfigFile:
	var cfg := ConfigFile.new()
	cfg.load(file)
	return cfg


static func _store(list: Array) -> void:
	var cfg := _load()
	cfg.set_value("ui", "custom_themes", list)
	cfg.save(file)

class_name ThemesScreen
extends Screen
## The app's colours: this device's choice, dark, light, or a theme of your
## own (up to Themes.MAX_CUSTOM, each colour picked by hand). Tapping one
## uses it at once, right here.


func build() -> void:
	title = "Theme"
	var now: String = nav.theme_choice()
	body.add_child(UiKit.section("Built in"))
	for c in ["system", "dark", "light"]:
		body.add_child(_choice_card(c, now))

	var mine := Themes.custom()
	body.add_child(UiKit.section("Your themes (%d of %d)" % [mine.size(), Themes.MAX_CUSTOM]))
	if mine.is_empty():
		body.add_child(UiKit.label("Make your own: pick a colour for everything, then use it.", 15, UiKit.MUTED))
	for t in mine:
		var id: String = t.id
		var edit := UiKit.button("Edit")
		edit.custom_minimum_size.x = 84
		edit.pressed.connect(func(): nav.push(ThemeEditScreen.make(id)))
		body.add_child(UiKit.hrow([UiKit.expand(_choice_card("custom:" + id, now)), edit]))
	var add := UiKit.button("Make a new theme", true)
	add.disabled = mine.size() >= Themes.MAX_CUSTOM
	add.pressed.connect(func(): nav.push(ThemeEditScreen.make()))
	body.add_child(add)
	if add.disabled:
		body.add_child(UiKit.label("That's the most you can keep. Delete one (Edit, then Delete) to make another.", 14, UiKit.MUTED))
	body.add_child(UiKit.label("Themes are kept on this device.", 14, UiKit.MUTED))


## A theme to tap: its name, whether it's in use, and a strip of its colours.
func _choice_card(c: String, now: String) -> Button:
	var used := c == now
	var card := UiKit.card_button(72)
	if used:
		card.add_theme_stylebox_override("normal", UiKit.box(UiKit.CARD, 12, 14, UiKit.ACCENT))
	var row := HBoxContainer.new()
	row.mouse_filter = MOUSE_FILTER_IGNORE
	row.add_theme_constant_override("separation", 12)
	var words := VBoxContainer.new()
	words.mouse_filter = MOUSE_FILTER_IGNORE
	words.size_flags_horizontal = SIZE_EXPAND_FILL
	words.add_theme_constant_override("separation", 2)
	var name_label := UiKit.line(Themes.title_of(c), 18, UiKit.TEXT)
	name_label.mouse_filter = MOUSE_FILTER_IGNORE
	words.add_child(name_label)
	var sub := UiKit.line("In use" if used else "Tap to use", 14, UiKit.ACCENT if used else UiKit.MUTED)
	sub.mouse_filter = MOUSE_FILTER_IGNORE
	words.add_child(sub)
	row.add_child(words)
	row.add_child(swatches(Themes.palette(c, nav.system_dark())))
	(card.get_meta("body") as VBoxContainer).add_child(row)
	card.pressed.connect(func():
		if not used:
			nav.set_theme_choice.call_deferred(c))  # (this screen is rebuilt: not mid-press)
	return card


## A few of a palette's colours side by side (background, cards, accent,
## text, owed, owe).
static func swatches(p: Dictionary) -> HBoxContainer:
	var strip := HBoxContainer.new()
	strip.mouse_filter = MOUSE_FILTER_IGNORE
	strip.add_theme_constant_override("separation", 4)
	strip.size_flags_vertical = SIZE_SHRINK_CENTER
	for k in ["BG", "CARD", "ACCENT", "TEXT", "OWED", "OWE"]:
		var dot := Panel.new()
		dot.custom_minimum_size = Vector2(16, 16)
		dot.mouse_filter = MOUSE_FILTER_IGNORE
		dot.add_theme_stylebox_override("panel", UiKit.box(p[k], 4, 0, Color(0.5, 0.5, 0.5, 0.5)))
		strip.add_child(dot)
	return strip

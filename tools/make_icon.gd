extends SceneTree
## Makes the app icons from the mascot: her face, split down the middle (the
## two halves slide apart, over two of her colours).
##
##   godot --path . -s res://tools/make_icon.gd      (not --headless: it renders)
##
## Writes icon.png (project / desktop / browser tab icon, rounded corners),
## client/ui/icons/pwa_*.png (installed web app; square, the phone rounds
## them) and client/ui/icons/splash.png (the loading screen: the icon and
## "Boogawise" on the boot splash colour; the web app shows it while loading).

const RENDER := 1024
const BG_LEFT := Color("#93dae0")    # her skirt
const BG_RIGHT := Color("#ffe3ad")   # her sleeve cuffs
const GAP := 0.045                   # gap between the halves (share of the width)
const SLIDE := 0.035                 # left half up, right half down
const FACE := {"fun": 0.85}          # a smile with her eyes open (if she has the shape)


func _initialize() -> void:
	_run()


func _run() -> void:
	OS.low_processor_usage_mode = false
	var face := await _render_face()
	var icon := _compose(face)
	for size in [144, 180, 512]:
		var img := icon.duplicate() as Image
		img.resize(size, size, Image.INTERPOLATE_LANCZOS)
		img.save_png("res://client/ui/icons/pwa_%d.png" % size)
	var round := _rounded(icon, 512, 0.22)
	round.save_png("res://icon.png")
	(await _splash(icon)).save_png("res://client/ui/icons/splash.png")
	print("icons written")
	quit()


## The loading screen: the rounded icon with the app's name under it, on the
## boot splash colour (so it blends into the screen around it).
func _splash(icon: Image) -> Image:
	var w := 720
	var h := 860
	var vp := SubViewport.new()
	vp.size = Vector2i(w, h)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	var bg := ColorRect.new()
	bg.color = ProjectSettings.get_setting("application/boot_splash/bg_color", Color("#c4456a"))
	bg.size = Vector2(w, h)
	vp.add_child(bg)
	var pic := TextureRect.new()
	pic.texture = ImageTexture.create_from_image(_rounded(icon, 512, 0.22))
	pic.position = Vector2((w - 512) / 2.0, 40)
	pic.size = Vector2(512, 512)
	vp.add_child(pic)
	var bold := FontVariation.new()
	bold.base_font = ThemeDB.fallback_font
	bold.variation_embolden = 0.9
	var name := Label.new()
	name.text = "Boogawise"
	name.add_theme_font_override("font", bold)
	name.add_theme_font_size_override("font_size", 128)
	name.add_theme_color_override("font_color", Color.WHITE)
	name.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	name.position = Vector2(0, 590)
	name.size = Vector2(w, 200)
	vp.add_child(name)
	for _i in 3:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	vp.queue_free()
	img.resize(w / 2, h / 2, Image.INTERPOLATE_LANCZOS)
	return img


## Her head and shoulders, front on, on a transparent background.
func _render_face() -> Image:
	var rig := MascotRig.open(Mascot.MODEL)
	if rig == null:
		push_error("can't load " + Mascot.MODEL)
		quit(1)
		return null
	var vp := SubViewport.new()
	vp.size = Vector2i(RENDER, RENDER)
	vp.transparent_bg = true
	vp.own_world_3d = true
	vp.msaa_3d = Viewport.MSAA_8X
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(vp)
	vp.add_child(rig.root)
	var env := WorldEnvironment.new()
	env.environment = Environment.new()
	env.environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.environment.ambient_light_color = Color.WHITE
	env.environment.ambient_light_energy = 0.7
	vp.add_child(env)
	var sun := DirectionalLight3D.new()
	sun.rotation_degrees = Vector3(-35, 25, 0)
	sun.light_energy = 0.6
	vp.add_child(sun)
	await process_frame  # the skeleton takes poses once it's ready
	rig.pose(Mascot.IDLE)  # arms down
	rig.set_face(FACE if rig.shapes.has("fun") else {})
	rig.smooth_textures()

	# From just below her chin to just above her hair.
	var top := rig.bottom + rig.height * 1.02
	var head_y := rig.head_position().y
	var bottom := head_y - (top - head_y) * 0.38
	var cam := Camera3D.new()
	cam.fov = 20.0
	var half := (top - bottom) / 2.0
	cam.position = Vector3(0, bottom + half, half / tan(deg_to_rad(cam.fov / 2.0)))
	vp.add_child(cam)
	for _i in 4:
		await process_frame
	await RenderingServer.frame_post_draw
	var img := vp.get_texture().get_image()
	vp.queue_free()
	return img


## The background halves, and the face cut in two and pulled apart.
func _compose(face: Image) -> Image:
	var s := RENDER
	var out := Image.create_empty(s, s, false, Image.FORMAT_RGBA8)
	out.fill_rect(Rect2i(0, 0, s / 2, s), BG_LEFT)
	out.fill_rect(Rect2i(s / 2, 0, s - s / 2, s), BG_RIGHT)
	face.convert(Image.FORMAT_RGBA8)
	var gap := int(s * GAP / 2.0)
	var slide := int(s * SLIDE)
	# Scaled a little so the slid halves stay inside the square.
	var scaled := face.duplicate() as Image
	var fs := int(s * 0.9)
	scaled.resize(fs, fs, Image.INTERPOLATE_LANCZOS)
	var margin := (s - fs) / 2
	var left := scaled.get_region(Rect2i(0, 0, fs / 2, fs))
	var right := scaled.get_region(Rect2i(fs / 2, 0, fs - fs / 2, fs))
	out.blend_rect(left, Rect2i(Vector2i.ZERO, left.get_size()), Vector2i(margin - gap, margin - slide + s / 40))
	out.blend_rect(right, Rect2i(Vector2i.ZERO, right.get_size()), Vector2i(margin + fs / 2 + gap, margin + slide + s / 40))
	return out


## Scaled to `size`, with rounded (transparent) corners.
func _rounded(src: Image, size: int, radius_share: float) -> Image:
	var img := src.duplicate() as Image
	img.resize(size, size, Image.INTERPOLATE_LANCZOS)
	var r := size * radius_share
	for y in size:
		for x in size:
			# Distance outside the rounded square, for a soft (anti-aliased) edge.
			var cx := clampf(x + 0.5, r, size - r)
			var cy := clampf(y + 0.5, r, size - r)
			var d := Vector2(x + 0.5 - cx, y + 0.5 - cy).length() - r
			if d > -1.0:
				var c := img.get_pixel(x, y)
				c.a *= clampf(-d, 0.0, 1.0) if d < 0.0 else 0.0
				img.set_pixel(x, y, c)
	return img

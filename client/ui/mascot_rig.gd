class_name MascotRig
extends RefCounted
## A humanoid avatar (a .glb made by tools/slim_avatar.js) and how to pose it.
## Poses are angles per humanoid bone in one shared frame (see Mascot), so
## they work whatever the rig: its bone axes, the way it faces, and whether it
## rests in a T-pose or an A-pose. Used by Mascot and tools/make_icon.gd.

const DEG := PI / 180.0

## Add to a 3D world: she faces +Z, centred on x = 0, her feet at y = bottom.
var root: Node3D
var skeleton: Skeleton3D
var meshes: Array = []      # MeshInstance3D
var bones := {}             # humanoid bone -> bone index
var shapes := {}            # blend shape name -> [[MeshInstance3D, index], ...]
var height := 1.0
var bottom := 0.0
var extras := {}            # asset.extras: title, license, author, source, humanoid

var _rest := {}             # bone index -> rest rotation (local)
var _g := {}                # bone index -> rest rotation in skeleton space
var _a := {}                # bone index -> rotation from its T-pose to its rest pose
var _a_up := {}             # bone index -> the same for the humanoid bone above it
var _eyes := {}             # eye bone index -> its scale for a closed eye
var _lids := {}             # eye bone index -> the eyelid drawn over it (closed / happy)
var _lid_closed: Texture2D
var _lid_happy: Texture2D
var _lids_building := false
var _left := Vector3.LEFT   # her axes in skeleton space
var _up := Vector3.UP
var _fwd := Vector3.FORWARD
var _c := Quaternion.IDENTITY    # pose frame -> skeleton space
var _ci := Quaternion.IDENTITY
var _hips_rest := Vector3.ZERO
var _lift := Vector3.ZERO   # hips offset (parent space) for lift 1.0 (her height)
var _skel_xf := Transform3D.IDENTITY  # skeleton -> root


## The avatar in `path`, or null if it can't be read or has no skeleton.
static func open(path: String) -> MascotRig:
	var bytes := FileAccess.get_file_as_bytes(path)
	if bytes.is_empty():
		return null
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_buffer(bytes, "", state) != OK:
		return null
	var scene := doc.generate_scene(state) as Node3D
	if scene == null:
		return null
	var rig := MascotRig.new()
	var asset: Dictionary = state.json.get("asset", {})
	if not rig._setup(scene, asset.get("extras", {})):
		scene.free()
		return null
	return rig


func _setup(scene: Node3D, ex: Dictionary) -> bool:
	extras = ex
	var skels := scene.find_children("*", "Skeleton3D", true, false)
	meshes = scene.find_children("*", "MeshInstance3D", true, false)
	if skels.is_empty() or meshes.is_empty():
		return false
	skeleton = skels[0]
	var humanoid: Dictionary = ex.get("humanoid", {})
	for b in humanoid:
		var name := str(humanoid[b])
		var i := skeleton.find_bone(name)
		if i < 0:  # Godot renames bones with ":" or "/" in them (Mixamo's "mixamorig:Hips")
			i = skeleton.find_bone(name.replace(":", "_").replace("/", "_"))
		if i < 0:
			i = skeleton.find_bone(name.validate_node_name())
		if i >= 0:
			bones[str(b)] = i
	for m: MeshInstance3D in meshes:
		if m.mesh == null:
			continue
		for i in m.mesh.get_blend_shape_count():
			var n := str(m.mesh.get_blend_shape_name(i))
			if not shapes.has(n):
				shapes[n] = []
			shapes[n].append([m, i])
	for b in bones:
		var i: int = bones[b]
		_rest[i] = skeleton.get_bone_rest(i).basis.get_rotation_quaternion()
		_g[i] = skeleton.get_bone_global_rest(i).basis.get_rotation_quaternion()

	# Her own frame, in skeleton space: left (from her right arm to her left),
	# up (hips to head), forward.
	var left := _between("rightUpperArm", "leftUpperArm")
	if left == Vector3.ZERO:
		left = _between("rightUpperLeg", "leftUpperLeg")
	if left == Vector3.ZERO:
		left = Vector3.RIGHT
	var up := _between("hips", "head")
	if up == Vector3.ZERO:
		up = Vector3.UP
	var fwd := left.cross(up).normalized()
	up = fwd.cross(left).normalized()
	left = up.cross(fwd).normalized()
	_left = left
	_up = up
	_fwd = fwd
	# Pose frame: she faces -Z with her left at -X (as VRM 0.x avatars rest).
	_c = Basis(-left, up, -fwd).get_rotation_quaternion()
	_ci = _c.inverse()

	# Turn the whole avatar to face +Z (the camera), head up.
	_skel_xf = _to_scene(skeleton, scene)
	var sb := _skel_xf.basis
	var turn := Basis((sb * left).normalized(), (sb * up).normalized(), (sb * fwd).normalized()).orthonormalized().inverse()
	root = Node3D.new()
	root.add_child(scene)
	var box := AABB()
	var first := true
	for m: MeshInstance3D in meshes:
		var mb := _skinned_box(m, Transform3D(turn, Vector3.ZERO) * _to_scene(m, scene))
		box = mb if first else box.merge(mb)
		first = false
	height = maxf(box.size.y, 0.01)
	bottom = box.position.y
	var centre := box.get_center()
	root.transform = Transform3D(turn, Vector3(-centre.x, 0, -centre.z))

	# Lifting the hips by her height, in the space of the hips' parent.
	if bones.has("hips"):
		var h: int = bones.hips
		_hips_rest = skeleton.get_bone_rest(h).origin
		var unit := (sb * up).length()  # skeleton units -> root units
		var v := up * (height / maxf(unit, 0.0001))
		var parent := skeleton.get_bone_parent(h)
		_lift = skeleton.get_bone_global_rest(parent).basis.inverse() * v if parent >= 0 else v

	# Limbs resting other than in a T-pose (arms in an A-pose, a bent elbow or
	# wrist): poses are written for a T-pose, so each arm and leg bone gets its
	# rest bend undone. Joint by joint (shoulder, elbow, wrist), each relative
	# to the bone before it, so a bent elbow unbends around its own hinge and
	# the forearm doesn't end up twisted.
	# A hand has no bone after it to aim by: a clearly bent (or turned) wrist
	# at rest, like a hand holding something, is undone whole, so the hand
	# lines up with its forearm.
	for side in ["left", "right"]:
		var out_dir := _c * (Vector3.LEFT if side == "left" else Vector3.RIGHT)
		for chain in [[[side + "UpperArm", side + "LowerArm", side + "Hand"], out_dir],
				[[side + "UpperLeg", side + "LowerLeg", side + "Foot"], _c * Vector3.DOWN]]:
			var names: Array = chain[0]
			var prev_dir: Vector3 = chain[1]
			var prev_a := Quaternion.IDENTITY
			for k in names.size():
				if not bones.has(names[k]):
					break
				var g := skeleton.get_bone_global_rest(bones[names[k]])
				if names[k].ends_with("Hand") and k > 0:
					var wrist: Quaternion = _g[bones[names[k]]] * _g[bones[names[k - 1]]].inverse()
					if wrist.get_angle() > deg_to_rad(15.0):
						_a[bones[names[k]]] = wrist * prev_a
					break
				var dir := Vector3.ZERO
				if k + 1 < names.size() and bones.has(names[k + 1]):
					dir = (skeleton.get_bone_global_rest(bones[names[k + 1]]).origin - g.origin).normalized()
				if dir == Vector3.ZERO:
					break
				var a := Quaternion(prev_dir, dir) * prev_a
				if a.get_angle() > 0.03:
					_a[bones[names[k]]] = a
				prev_dir = dir
				prev_a = a
	# Bones without their own take the one of the humanoid bone above them.
	for b in bones:
		_resolve_a_up(bones[b])

	# Eyes without blink shapes close by squashing the eye bones, along the
	# axis that points up her face.
	if not (shapes.has("blink") or shapes.has("blink_l")):
		for b in ["leftEye", "rightEye"]:
			if bones.has(b):
				var i: int = bones[b]
				var local_up := skeleton.get_bone_global_rest(i).basis.inverse() * (_c * Vector3.UP)
				var ax := local_up.abs().max_axis_index()
				var sc := Vector3.ONE
				sc[ax] = 0.08
				_eyes[i] = sc
		# Often only the irises are separate meshes and the eye whites and
		# lashes are painted on the face: squashing the iris alone looks odd,
		# so closed (and happy) eyes get an eyelid drawn over them (made by
		# build_eyelids()).
	return true


## Poses her: `angles` is humanoid bone -> Vector3 degrees in the pose frame
## (bones not listed stand as in a T-pose), `lift` raises her by a share of
## her height.
func pose(angles: Dictionary, lift: float = 0.0) -> void:
	for b in bones:
		var i: int = bones[b]
		var e: Vector3 = angles.get(b, Vector3.ZERO)
		var d := _c * Quaternion.from_euler(e * DEG) * _ci
		# T-pose-relative: undo the rest pose's own bend (see _setup).
		d = _a_up[i] * d * _effective_a(i).inverse()
		var g: Quaternion = _g[i]
		skeleton.set_bone_pose_rotation(i, _rest[i] * (g.inverse() * d * g))
	if bones.has("hips"):
		skeleton.set_bone_pose_position(bones.hips, _hips_rest + _lift * lift)


## Expression weights, e.g. {"joy": 1.0, "blink": 0.4}; the rest go to 0.
## Works with whichever of the standard names the avatar has.
func set_face(weights: Dictionary) -> void:
	var out := {}
	for k in weights:
		for n in _shape_names(str(k)):
			out[n] = maxf(float(out.get(n, 0.0)), float(weights[k]))
	for n in shapes:
		var v := clampf(float(out.get(n, 0.0)), 0.0, 1.0)
		for s in shapes[n]:
			s[0].set_blend_shape_value(s[1], v)
	if not _eyes.is_empty():
		var blink := float(weights.get("blink", 0.0))
		var happy := float(weights.get("joy", 0.0)) > 0.5
		for b in ["leftEye", "rightEye"]:
			if not bones.has(b) or not _eyes.has(bones[b]):
				continue
			var i: int = bones[b]
			var shut := maxf(blink, float(weights.get("wink", 0.0)) if b == "rightEye" else 0.0)
			var lid: MeshInstance3D = _lids.get(i)
			if lid == null and _lids_building:
				continue  # eyelids not ready yet: no blinking
			if lid == null:  # no eyelid: squash the eye
				skeleton.set_bone_pose_scale(i, Vector3.ONE.lerp(_eyes[i], clampf(maxf(shut, 0.6 if happy else 0.0), 0.0, 1.0)))
				continue
			# Eyes snap shut, like a drawn blink: the eyelid, the iris tucked away.
			var closed := shut > 0.5 or happy
			lid.visible = closed
			if closed:
				(lid.material_override as StandardMaterial3D).albedo_texture = _lid_closed if shut > 0.5 else _lid_happy
			skeleton.set_bone_pose_scale(i, _eyes[i] if closed else Vector3.ONE)


## Builds the eyelids, a few thousand vertices a frame. Each is shaped on her
## face around the eye (the skin under it, not her bangs: the deepest surface
## there), so it sits on the skin from any angle instead of poking out. Call
## once she's in the tree; she doesn't blink until it's done.
func build_eyelids() -> void:
	if _eyes.is_empty() or not bones.has("head") or _lids_building or not _lids.is_empty():
		return
	_lids_building = true
	@warning_ignore("unused_variable")
	var keep := self  # the work below spans frames: stay alive until it's done, also when the screen closes
	var tree := Engine.get_main_loop() as SceneTree
	var head: int = bones.head
	var eye_of := {}
	for b in ["leftEye", "rightEye"]:
		if bones.has(b):
			eye_of[bones[b]] = b
	# 1. The head's vertices in her frame (left, up, forward), and the eyes' extents.
	var lo := {}
	var hi := {}
	var surfaces := []   # [luf per vertex, on-head flags, indices]
	var budget := 0
	for m: MeshInstance3D in meshes:
		if m.mesh == null or m.skin == null:
			continue
		var bind_bone := PackedInt32Array()
		var binds: Array[Transform3D] = []
		for i in m.skin.get_bind_count():
			var bb := m.skin.get_bind_bone(i)
			if bb < 0:
				bb = skeleton.find_bone(m.skin.get_bind_name(i))
			bind_bone.append(bb)
			binds.append(skeleton.get_bone_global_rest(bb) * m.skin.get_bind_pose(i) if bb >= 0 else Transform3D.IDENTITY)
		for s in m.mesh.get_surface_count():
			var arr := m.mesh.surface_get_arrays(s)
			var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
			var bw = arr[Mesh.ARRAY_BONES]
			var ww = arr[Mesh.ARRAY_WEIGHTS]
			if verts.is_empty() or bw == null or ww == null or bw.is_empty():
				continue
			var per: int = bw.size() / verts.size()
			var luf := PackedVector3Array()
			luf.resize(verts.size())
			var on_head := PackedByteArray()
			on_head.resize(verts.size())
			for v in verts.size():
				var best := 0
				for k in per:
					if ww[v * per + k] > ww[v * per + best]:
						best = k
				var bi: int = bw[v * per + best]
				var bone: int = bind_bone[bi] if bi < bind_bone.size() else -1
				if bone == head or eye_of.has(bone):
					var p := binds[bi] * verts[v]
					var q := Vector3(p.dot(_left), p.dot(_up), p.dot(_fwd))
					if bone == head:
						luf[v] = q
						on_head[v] = 1
					else:
						lo[bone] = q if not lo.has(bone) else (lo[bone] as Vector3).min(q)
						hi[bone] = q if not hi.has(bone) else (hi[bone] as Vector3).max(q)
				budget += 1
				if budget >= 4000:
					budget = 0
					await tree.process_frame
					if not is_instance_valid(skeleton):
						return
			var idx = arr[Mesh.ARRAY_INDEX]
			surfaces.append([luf, on_head, idx if idx != null else PackedInt32Array()])
	# 2. Each eye's eyelid area (bigger than the iris: the whites and lashes
	# are painted around it), and the face triangles under it.
	var areas := {}
	for e in eye_of:
		if not lo.has(e):
			continue
		var a: Vector3 = lo[e]
		var b: Vector3 = hi[e]
		var w := (b.x - a.x) * 2.05
		var h := (b.y - a.y) * 1.6
		var centre := Vector2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5 + (b.y - a.y) * 0.1)
		areas[e] = {"rect": Rect2(centre - Vector2(w, h) * 0.5, Vector2(w, h)), "front": b.z, "h": h, "tris": []}
	for sf in surfaces:
		var luf: PackedVector3Array = sf[0]
		var on_head: PackedByteArray = sf[1]
		var idx: PackedInt32Array = sf[2]
		var n := idx.size() / 3 if not idx.is_empty() else luf.size() / 3
		for t in n:
			var i0 := idx[t * 3] if not idx.is_empty() else t * 3
			var i1 := idx[t * 3 + 1] if not idx.is_empty() else t * 3 + 1
			var i2 := idx[t * 3 + 2] if not idx.is_empty() else t * 3 + 2
			if on_head[i0] and on_head[i1] and on_head[i2]:
				var p0 := luf[i0]
				var p1 := luf[i1]
				var p2 := luf[i2]
				var box := Rect2(Vector2(p0.x, p0.y), Vector2.ZERO).expand(Vector2(p1.x, p1.y)).expand(Vector2(p2.x, p2.y))
				for e in areas:
					if (areas[e].rect as Rect2).grow(areas[e].h * 0.1).intersects(box, true):
						areas[e].tris.append([p0, p1, p2])
			budget += 1
			if budget >= 6000:
				budget = 0
				await tree.process_frame
				if not is_instance_valid(skeleton):
					return
	# 3. The eyelids: a grid laid on that skin, a hair in front of it.
	var skin := Color(str(extras.get("skin", "#fff3eb")))
	var lash := Color(str(extras.get("lash", "#3d2433")))
	_lid_closed = _lid_texture(skin, lash, false)
	_lid_happy = _lid_texture(skin, lash, true)
	var att := BoneAttachment3D.new()
	att.bone_name = skeleton.get_bone_name(head)
	skeleton.add_child(att)
	var to_head := skeleton.get_bone_global_rest(head).affine_inverse()
	for e in areas:
		var ar: Dictionary = areas[e]
		var rect: Rect2 = ar.rect
		var front: float = ar.front
		var h: float = ar.h
		var cols := 12
		var rows := 7
		var depth := PackedFloat32Array()
		for r in rows:
			for c in cols:
				var p := Vector2(rect.position.x + rect.size.x * c / (cols - 1), rect.end.y - rect.size.y * r / (rows - 1))
				depth.append(_skin_depth(ar.tris, p, front - h * 1.5, front + h * 0.5))
		for i in depth.size():  # no skin there (past her face): the nearest that has
			if is_inf(depth[i]):
				var best := INF
				var best_d := INF
				for j in depth.size():
					if not is_inf(depth[j]):
						var d := Vector2(i % cols - j % cols, i / cols - j / cols).length()
						if d < best_d:
							best_d = d
							best = depth[j]
				depth[i] = best if not is_inf(best) else front
		var st := SurfaceTool.new()
		st.begin(Mesh.PRIMITIVE_TRIANGLES)
		for r in rows:
			for c in cols:
				var lu := Vector2(rect.position.x + rect.size.x * c / (cols - 1), rect.end.y - rect.size.y * r / (rows - 1))
				st.set_uv(Vector2(float(c) / (cols - 1), float(r) / (rows - 1)))
				st.add_vertex(to_head * (_left * lu.x + _up * lu.y + _fwd * (depth[r * cols + c] + h * 0.025)))
		for r in rows - 1:
			for c in cols - 1:
				var i := r * cols + c
				st.add_index(i)
				st.add_index(i + 1)
				st.add_index(i + cols)
				st.add_index(i + 1)
				st.add_index(i + cols + 1)
				st.add_index(i + cols)
		var mat := StandardMaterial3D.new()
		mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.cull_mode = BaseMaterial3D.CULL_DISABLED
		mat.albedo_texture = _lid_closed
		var mi := MeshInstance3D.new()
		mi.mesh = st.commit()
		mi.material_override = mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mi.visible = false
		att.add_child(mi)
		_lids[e] = mi
	_lids_building = false


## The deepest (furthest back) surface at `p` (her left/up coordinates)
## between `lo_f` and `hi_f` forward, among triangles `tris`: the skin
## rather than hair over it. INF if none.
static func _skin_depth(tris: Array, p: Vector2, lo_f: float, hi_f: float) -> float:
	var best := INF
	for t in tris:
		var a: Vector3 = t[0]
		var b: Vector3 = t[1]
		var c: Vector3 = t[2]
		var v0 := Vector2(b.x - a.x, b.y - a.y)
		var v1 := Vector2(c.x - a.x, c.y - a.y)
		var v2 := Vector2(p.x - a.x, p.y - a.y)
		var den := v0.x * v1.y - v1.x * v0.y
		if absf(den) < 1e-12:
			continue
		var s := (v2.x * v1.y - v1.x * v2.y) / den
		var u := (v0.x * v2.y - v2.x * v0.y) / den
		if s < -0.001 or u < -0.001 or s + u > 1.002:
			continue
		var f := a.z + s * (b.z - a.z) + u * (c.z - a.z)
		if f >= lo_f and f <= hi_f and f < best:
			best = f
	return best


## A soft skin-coloured oval with the line of a closed eye: `◡`, or `◠` for a
## happy one.
static func _lid_texture(skin: Color, lash: Color, happy: bool) -> ImageTexture:
	var w := 128
	var h := 80
	var img := Image.create_empty(w, h, false, Image.FORMAT_RGBA8)
	for y in h:
		for x in w:
			var u := (x + 0.5) / w * 2.0 - 1.0
			var v := (y + 0.5) / h * 2.0 - 1.0  # down
			var a := clampf((1.0 - sqrt(u * u + v * v)) / 0.16, 0.0, 1.0)
			var c := Color(skin, a)
			if absf(u) < 0.84:
				var bend := 1.0 - (u / 0.84) * (u / 0.84)
				var line_v := 0.3 - 0.4 * bend if happy else 0.08 + 0.26 * bend
				var thick := 0.045 + 0.075 * bend
				var la := clampf((thick - absf(v - line_v)) / 0.035 + 0.5, 0.0, 1.0)
				if la > 0.0:
					c = Color(c.lerp(lash, la), maxf(a, la))
			img.set_pixel(x, y, c)
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


## Whether her mouth can move (has mouth shapes).
func can_talk() -> bool:
	return shapes.has("a") or shapes.has("o")


func _effective_a(i: int) -> Quaternion:
	if _a.has(i):
		return _a[i]
	return _resolve_a_up(i)


## The T-pose correction of the nearest humanoid bone above `i` (cached).
func _resolve_a_up(i: int) -> Quaternion:
	if _a_up.has(i):
		return _a_up[i]
	var up_a := Quaternion.IDENTITY
	var humans := bones.values()
	var p := skeleton.get_bone_parent(i)
	while p >= 0:
		if p in humans:
			up_a = _effective_a(p)
			break
		p = skeleton.get_bone_parent(p)
	_a_up[i] = up_a
	return up_a


func _shape_names(expr: String) -> Array:
	match expr:
		"blink":
			return ["blink"] if shapes.has("blink") else ["blink_l", "blink_r"]
		"wink":
			return ["blink_r"] if shapes.has("blink_r") else ["blink"]
		"fun":
			return ["fun"] if shapes.has("fun") else ["joy"]
		"joy":
			return ["joy"] if shapes.has("joy") else ["fun"]
		"e":
			return ["e"] if shapes.has("e") else ["a"]
	return [expr]


## Where a humanoid bone is now (posed), in root's parent space.
func bone_position(bone: String) -> Vector3:
	if not bones.has(bone):
		return Vector3.ZERO
	return root.transform * _skel_xf * skeleton.get_bone_global_pose(bones[bone]).origin


## Where her head is (its base), in root's parent space.
func head_position() -> Vector3:
	if not bones.has("head"):
		return Vector3(0, bottom + height * 0.8, 0)
	return root.transform * _skel_xf * skeleton.get_bone_global_rest(bones.head).origin


## Mipmaps for the colour textures: she's drawn much smaller than they are.
func smooth_textures() -> void:
	for m: MeshInstance3D in meshes:
		if m.mesh == null:
			continue
		for s in m.mesh.get_surface_count():
			var mat := m.get_active_material(s) as BaseMaterial3D
			if mat == null:
				continue
			mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
			if mat.albedo_texture:
				var img := mat.albedo_texture.get_image()
				if img and not img.has_mipmaps():
					img.generate_mipmaps()
					mat.albedo_texture = ImageTexture.create_from_image(img)


## The mesh's bounds as skinned in the rest pose, through `xf`. (Its own
## bounds can be in other units: rigs often scale in the skin.)
func _skinned_box(m: MeshInstance3D, xf: Transform3D) -> AABB:
	if m.mesh == null:
		return AABB()
	var skin := m.skin
	if skin == null:
		return xf * m.get_aabb()
	var binds: Array[Transform3D] = []
	for i in skin.get_bind_count():
		var bone := skin.get_bind_bone(i)
		if bone < 0:
			bone = skeleton.find_bone(skin.get_bind_name(i))
		binds.append(skeleton.get_bone_global_rest(bone) * skin.get_bind_pose(i) if bone >= 0 else Transform3D.IDENTITY)
	var box := AABB()
	var first := true
	for s in m.mesh.get_surface_count():
		var arr := m.mesh.surface_get_arrays(s)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var bw = arr[Mesh.ARRAY_BONES]
		var ww = arr[Mesh.ARRAY_WEIGHTS]
		if verts.is_empty() or bw == null or ww == null or bw.is_empty():
			continue
		var per: int = bw.size() / verts.size()
		var step := maxi(1, verts.size() / 2500)  # a sample is plenty for framing
		for v in range(0, verts.size(), step):
			var p := Vector3.ZERO
			for k in per:
				var w: float = ww[v * per + k]
				var bi: int = bw[v * per + k]
				if w > 0.0 and bi < binds.size():
					p += (binds[bi] * verts[v]) * w
			p = xf * p
			if first:
				box = AABB(p, Vector3.ZERO)
				first = false
			else:
				box = box.expand(p)
	return xf * m.get_aabb() if first else box


func _between(from_bone: String, to_bone: String) -> Vector3:
	if not bones.has(from_bone) or not bones.has(to_bone):
		return Vector3.ZERO
	var d := skeleton.get_bone_global_rest(bones[to_bone]).origin - skeleton.get_bone_global_rest(bones[from_bone]).origin
	return d.normalized() if d.length() > 0.00001 else Vector3.ZERO


## `node`'s transform relative to the scene's parent (works outside the tree).
static func _to_scene(node: Node3D, scene: Node3D) -> Transform3D:
	var t := Transform3D.IDENTITY
	var n: Node = node
	while n != null:
		if n is Node3D:
			t = (n as Node3D).transform * t
		if n == scene:
			break
		n = n.get_parent()
	return t

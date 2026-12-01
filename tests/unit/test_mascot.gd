extends TestCase
## The mascot model the app ships, and posing it.

## The model, in the tree and ready (posed bones update from then on);
## free it with _close().
func _open() -> MascotRig:
	var rig := MascotRig.open(Mascot.MODEL)
	if rig:
		tree.root.add_child(rig.root)
		await tree.process_frame
	return rig


func _close(rig: MascotRig) -> void:
	if rig:
		rig.root.free()


func test_mascot_model_has_what_the_poses_use() -> void:
	var rig: MascotRig = await _open()
	check(rig != null, "mascot model loads: " + Mascot.MODEL)
	if rig == null:
		return
	for b in ["hips", "spine", "neck", "head", "leftUpperArm", "rightUpperArm", "leftLowerArm", "rightLowerArm",
			"leftUpperLeg", "rightUpperLeg", "leftLowerLeg", "rightLowerLeg"]:
		check(rig.bones.has(b), "humanoid bone " + b)
	check(rig.height > 0.0, "has a size")
	# Blinks with shapes, or by squashing her eye bones.
	var has_blink := rig.shapes.has("blink") or (rig.shapes.has("blink_l") and rig.shapes.has("blink_r")) 		or (rig.bones.has("leftEye") and rig.bones.has("rightEye"))
	check(has_blink, "can blink: shapes %s" % [rig.shapes.keys()])
	var title := str(rig.extras.get("title", ""))
	check(title == "" or Mascot.CREDIT.contains(title.get_slice(" (", 0)), "credit names the model: %s / %s" % [Mascot.CREDIT, title])
	check(str(rig.extras.get("license", "")) != "", "the model's license is recorded")
	_close(rig)


func test_mascot_poses_point_the_right_way() -> void:
	var rig: MascotRig = await _open()
	if rig == null:
		return
	# Standing: arms down, her left hand on her left (+X: she faces +Z).
	rig.pose(Mascot.IDLE)
	var shoulder_l := rig.bone_position("leftUpperArm")
	var hand_l := rig.bone_position("leftHand") if rig.bones.has("leftHand") else rig.bone_position("leftLowerArm")
	var hand_r := rig.bone_position("rightHand") if rig.bones.has("rightHand") else rig.bone_position("rightLowerArm")
	check(hand_l.y < shoulder_l.y, "standing: left arm hangs down")
	check(hand_l.x > 0.0 and hand_r.x < 0.0, "her left hand is on her left: %s %s" % [hand_l, hand_r])
	check(rig.head_position().y > shoulder_l.y, "head above the shoulders")
	# Every pose plays without errors; cheering raises the arms.
	var clips := Mascot._make_clips()
	for c in clips:
		for f in clips[c]:
			var angles := {}
			for k in f[1]:
				if not str(k).begins_with("face:") and k != "lift" and k != "spin" and k != "hold":
					angles[k] = f[1][k]
			rig.pose(angles, float(f[1].get("lift", 0.0)))
	rig.pose(clips.cheer[1][1], float(clips.cheer[1][1].lift))
	var up_l := rig.bone_position("leftHand") if rig.bones.has("leftHand") else rig.bone_position("leftLowerArm")
	check(up_l.y > rig.bone_position("leftUpperArm").y, "cheering: hands up")
	_close(rig)

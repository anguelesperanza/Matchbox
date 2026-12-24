#+build windows

package matchbox

import "core:encoding/json"
import "core:fmt"
import "core:math/linalg"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"

import gltf "./gltf2"

/*
	VRM files, made here from the repository's own test rig with a VRM block written into its JSON, since a real one is
	10 MB and somebody's character. The two block shapes and the 0.0 thumb names are copied from VRoid Studio exports
*/

@(private = "file")
ARM_V0 :: `"VRM":{"exporterVersion":"test","humanoid":{"humanBones":[{"bone":"hips","node":2,"useDefaultValues":true},{"bone":"leftThumbProximal","node":3},{"bone":"leftThumbIntermediate","node":4},{"bone":"head","node":99},{"bone":"tail","node":1}]}}`

@(private = "file")
ARM_V1 :: `"VRMC_vrm":{"specVersion":"1.0","humanoid":{"humanBones":{"hips":{"node":2},"leftThumbMetacarpal":{"node":3},"leftThumbProximal":{"node":4},"head":{"node":99},"tail":{"node":1}}}}`

// A copy of a test model as a .vrm holding `block`, in the temporary folder. The caller removes it
@(private = "file")
write_vrm :: proc(t:^testing.T, name, source, block:string) -> (path:string, ok:bool) {
	bytes, read_error := os.read_entire_file(source, context.temp_allocator)
	if testing.expectf(t, read_error == nil, "%s did not read", source) == false do return "", false
	json_length := int((cast(^u32le)&bytes[12])^)
	text := strings.trim_right_space(string(bytes[20:20 + json_length]))
	if testing.expect(t, strings.contains(text, `"extensions"`) == false, "the test model already has extensions") == false do return "", false

	out := make([dynamic]u8, context.temp_allocator)
	document := fmt.tprintf(`{{"extensions":{{%s}},%s`, block, text[1:])
	for len(document) % 4 != 0 do document = fmt.tprintf("%s ", document)
	total, length := u32le(20 + len(document) + len(bytes) - 20 - json_length), u32le(len(document))
	append(&out, ..bytes[:8])
	append(&out, ..(cast([^]u8)&total)[:4])
	append(&out, ..(cast([^]u8)&length)[:4])
	append(&out, ..bytes[16:20])
	append(&out, document)
	append(&out, ..bytes[20 + json_length:])

	directory, directory_error := os.temp_directory(context.temp_allocator)
	if testing.expect(t, directory_error == nil, "no temporary folder") == false do return "", false
	path, _ = filepath.join([]string{directory, name}, context.temp_allocator)
	return path, testing.expect(t, os.write_entire_file(path, out[:]) == nil, "the .vrm was not written")
}

@(private = "file")
borrow_model :: proc(data:Model_Data) -> Model {
	parts := make([]Model_Part, len(data.parts), context.temp_allocator)
	for part, index in data.parts {
		parts[index] = Model_Part{mesh = Mesh{skinned = len(part.skinned_vertices) > 0}, skin = part.skin, mesh_node = part.mesh_node, joint_map = part.joint_map}
	}
	return Model{parts = parts, skeleton = data.skeleton, animations = data.animations, morphs = data.morphs[:], expressions = data.expressions}
}

@(private = "file")
expect_half_turn :: proc(t:^testing.T, label:string, turned, original:[3]f32) {
	want := [3]f32{-original.x, original.y, -original.z}
	testing.expectf(t, linalg.length(turned - want) < 1e-5, "%s: %v, not %v", label, turned, want)
}

@(test)
both_vrm_versions_say_which_node_plays_which_role :: proc(t:^testing.T) {
	Case :: struct {
		name, block:string,
	}
	for test_case in ([]Case{{"matchbox_roles_v0.vrm", ARM_V0}, {"matchbox_roles_v1.vrm", ARM_V1}}) {
		path := write_vrm(t, test_case.name, "development/testdata/models/test_arm.glb", test_case.block) or_continue
		defer os.remove(path)
		data, ok := read_gltf_model(path)
		if testing.expectf(t, ok, "%s did not read", test_case.name) == false do continue
		defer destroy_model_data(data)

		// No names given: the default table fits none of J0, J1, J2. A role on a node the file lacks, and one VRM does not have, are skipped
		humanoid, mapped := map_humanoid_bones(borrow_model(data))
		testing.expectf(t, mapped == 3, "%s mapped %v", test_case.name, mapped)
		testing.expect_value(t, humanoid.nodes[.HIPS], 2)
		testing.expect_value(t, humanoid.nodes[.LEFT_THUMB_METACARPAL], 3) // the base joint, whatever the version calls it
		testing.expect_value(t, humanoid.nodes[.LEFT_THUMB_PROXIMAL], 4)
		testing.expect_value(t, humanoid.nodes[.HEAD], nil)

		// A table fills only what the file left open
		humanoid, mapped = map_humanoid_bones(borrow_model(data), {{"J2", .HIPS}, {"J0", .SPINE}})
		testing.expect_value(t, mapped, 4)
		testing.expect_value(t, humanoid.nodes[.HIPS], 2)
		testing.expect_value(t, humanoid.nodes[.SPINE], 2)

		// The same file as the source of clips has its roles too
		source, source_ok := load_animation_source(path)
		if testing.expect(t, source_ok, "not read as a source") == false do continue
		defer destroy_animation_source(source)
		testing.expect_value(t, source.skeleton.roles[2], Humanoid_Bone.HIPS)
	}
}

/*
	A VRM 0.0 model is the original turned half way round, wherever it is looked at: each vertex as stored (what a draw without
	an animator shows) and as skinned at three times through "Wave", which turns, moves and scales. The rig's mesh hangs off
	a root of its own, as VRoid's do, which is what a turn of the roots alone fails on
*/
@(test)
a_vrm_0_model_is_turned_half_way_round_and_a_vrm_1_model_is_not :: proc(t:^testing.T) {
	original, original_ok := read_gltf_model("development/testdata/models/test_arm.glb")
	if testing.expect(t, original_ok, "the test rig did not read") == false do return
	defer destroy_model_data(original)
	testing.expect_value(t, original.skeleton.parents[original.parts[0].mesh_node], -1)

	path_v0, wrote_v0 := write_vrm(t, "matchbox_turn_v0.vrm", "development/testdata/models/test_arm.glb", ARM_V0)
	if wrote_v0 == false do return
	defer os.remove(path_v0)
	path_v1, wrote_v1 := write_vrm(t, "matchbox_turn_v1.vrm", "development/testdata/models/test_arm.glb", ARM_V1)
	if wrote_v1 == false do return
	defer os.remove(path_v1)
	v0, v0_ok := read_gltf_model(path_v0)
	v1, v1_ok := read_gltf_model(path_v1)
	defer destroy_model_data(v0)
	defer destroy_model_data(v1)
	if testing.expect(t, v0_ok && v1_ok, "a .vrm did not read") == false do return

	expect_half_turn(t, "bounds", v0.bounds_min, {original.bounds_max.x, original.bounds_min.y, original.bounds_max.z})
	expect_half_turn(t, "bounds", v0.bounds_max, {original.bounds_min.x, original.bounds_max.y, original.bounds_min.z})
	testing.expect_value(t, v1.bounds_min, original.bounds_min)

	models := [3]Model{borrow_model(original), borrow_model(v0), borrow_model(v1)}
	animators:[3]Animator
	for model, index in models do animators[index] = create_animator(model)
	defer for &animator in animators do destroy_animator(&animator)

	moved:f32
	for time in ([]f32{0, 0.4, 1.3}) {
		posed:[3][dynamic][3]f32
		for data, index in ([3]Model_Data{original, v0, v1}) {
			posed[index] = make([dynamic][3]f32, context.temp_allocator)
			play_animation(&animators[index], models[index], "Wave")
			animators[index].time = time
			animators[index].blend.active = false
			update_animator(&animators[index], models[index], 0)
			for vertex in data.parts[0].skinned_vertices {
				position:[4]f32
				for slot in 0 ..< 4 {
					palette := animators[index].pose.palettes[0][vertex.joints[slot]]
					position += palette * [4]f32{vertex.position.x, vertex.position.y, vertex.position.z, 1} * f32(vertex.weights[slot]) / 255
				}
				append(&posed[index], position.xyz)
			}
		}
		for vertex, index in original.parts[0].skinned_vertices {
			expect_half_turn(t, "stored position", v0.parts[0].skinned_vertices[index].position, vertex.position)
			expect_half_turn(t, "stored normal", v0.parts[0].skinned_vertices[index].normal, vertex.normal)
			expect_half_turn(t, "posed position", posed[1][index], posed[0][index])
			testing.expect_value(t, posed[2][index], posed[0][index])
			moved = max(moved, linalg.length(posed[0][index] - vertex.position))
		}
	}
	testing.expectf(t, moved > 0.5, "the clip moved nothing (%v), so this proved nothing", moved)
}

/*An unskinned VRM 0.0 file (a hat, an avatar's prop) turns as well, and has no skeleton to give roles to*/
@(test)
an_unskinned_vrm_0_model_turns_too :: proc(t:^testing.T) {
	original, original_ok := read_gltf_model("development/testdata/models/test_crate.glb")
	if testing.expect(t, original_ok, "the crate did not read") == false do return
	defer destroy_model_data(original)
	path, wrote := write_vrm(t, "matchbox_crate_v0.vrm", "development/testdata/models/test_crate.glb", ARM_V0)
	if wrote == false do return
	defer os.remove(path)
	turned, turned_ok := read_gltf_model(path)
	if testing.expect(t, turned_ok, "the .vrm did not read") == false do return
	defer destroy_model_data(turned)

	testing.expect(t, turned.skeleton.roles == nil, "roles without a skeleton")
	for part, part_index in original.parts {
		for vertex, index in part.vertices {
			expect_half_turn(t, "position", turned.parts[part_index].vertices[index].position, vertex.position)
			expect_half_turn(t, "normal", turned.parts[part_index].vertices[index].normal, vertex.normal)
		}
	}
}

/*Every name in the two specs' lists has a role: a misspelt enum value would drop one quietly*/
@(test)
every_vrm_bone_name_has_a_role :: proc(t:^testing.T) {
	seen:[Humanoid_Bone]bool
	check :: proc(t:^testing.T, seen:^[Humanoid_Bone]bool, name:string, version:Vrm_Version) {
		bone := get_vrm_bone(name, version)
		testing.expectf(t, bone != .NONE, "%v %s has no role", version, name)
		seen[bone] = true
	}
	for version in ([]Vrm_Version{.V0, .V1}) {
		seen = {}
		for name in ([]string{"hips", "spine", "chest", "upperChest", "neck", "head", "leftEye", "rightEye", "jaw"}) do check(t, &seen, name, version)
		for side in ([]string{"left", "right"}) {
			for bone in ([]string{"UpperLeg", "LowerLeg", "Foot", "Toes", "Shoulder", "UpperArm", "LowerArm", "Hand"}) do check(t, &seen, fmt.tprintf("%s%s", side, bone), version)
			for finger in ([]string{"Thumb", "Index", "Middle", "Ring", "Little"}) {
				joints := []string{"Proximal", "Intermediate", "Distal"}
				if finger == "Thumb" && version == .V1 do joints = {"Metacarpal", "Proximal", "Distal"}
				for joint in joints do check(t, &seen, fmt.tprintf("%s%s%s", side, finger, joint), version)
			}
		}
		for was_seen, bone in seen do testing.expectf(t, was_seen || bone == .NONE, "no %v name gives %v", version, bone)
	}
	testing.expect_value(t, get_vrm_bone("none", .V1), Humanoid_Bone.NONE)
}

@(test)
a_file_without_a_vrm_block_is_not_a_vrm :: proc(t:^testing.T) {
	context.allocator = context.temp_allocator
	for text in ([]string{`{}`, `{"KHR_lights_punctual":{}}`, `{"VRM":3}`}) {
		value, _ := json.parse_string(text)
		version, _ := get_vrm_block(value)
		testing.expectf(t, version == .NONE, "%s read as %v", text, version)
	}
	// A block with no bones in it gives no roles, not a table of nothing
	value, _ := json.parse_string(`{"humanoid":{"humanBones":[]}}`)
	testing.expect(t, create_vrm_roles(value.(json.Object), .V0, 4) == nil)
}

/*
	The same springs written both ways: J0 (node 2) and J1 (node 3) sway, J2 (node 4) is the end, and a ball sits on the armature (node 1).
	0.0 keeps one set of settings for a root and what is under it, swaps the ball's z, and gives J2 an end of its own
*/
@(test)
both_vrm_versions_give_the_same_springs :: proc(t:^testing.T) {
	block_v0 := `"VRM":{"secondaryAnimation":{"boneGroups":[{"stiffiness":0.7,"gravityPower":0.5,"gravityDir":{"x":0,"y":-1,"z":0},"dragForce":0.4,"center":0,"hitRadius":0.02,"bones":[2],"colliderGroups":[0]}],"colliderGroups":[{"node":1,"colliders":[{"offset":{"x":0.1,"y":0.2,"z":0.3},"radius":0.05}]}]}}`
	block_v1 := `"VRMC_vrm":{},"VRMC_springBone":{"colliders":[{"node":1,"shape":{"plane":{}}},{"node":1,"shape":{"sphere":{"offset":[-0.1,0.2,0.3],"radius":0.05}}},{"node":1,"shape":{"capsule":{"offset":[0,0,0],"tail":[0,1,0],"radius":0.1}}}],"colliderGroups":[{"colliders":[1]}],"springs":[{"center":0,"colliderGroups":[0],"joints":[{"node":2,"stiffness":0.7,"gravityPower":0.5,"dragForce":0.4,"hitRadius":0.02},{"node":3,"stiffness":0.7,"gravityPower":0.5,"dragForce":0.4,"hitRadius":0.02},{"node":4}]}]}`

	datas:[2]Model_Data
	for block, index in ([2]string{block_v0, block_v1}) {
		path, wrote := write_vrm(t, fmt.tprintf("matchbox_springs_%d.vrm", index), "development/testdata/models/test_arm.glb", block)
		if wrote == false do return
		defer os.remove(path)
		ok:bool
		datas[index], ok = read_gltf_model(path)
		if testing.expect(t, ok, "a .vrm did not read") == false do return
	}
	defer for data in datas do destroy_model_data(data)
	v0, v1 := datas[0].skeleton.springs, datas[1].skeleton.springs

	if testing.expect_value(t, len(v0.joints), 3) == false || testing.expect_value(t, len(v1.joints), 2) == false do return
	for joint, index in v1.joints {
		other := v0.joints[index]
		testing.expect_value(t, joint.node, u32(index + 2))
		expect_half_turn(t, "far end", other.tail, joint.tail)
		testing.expect(t, linalg.length(joint.tail) > 0.1, "a far end on top of its own bone")
		other.tail = joint.tail
		testing.expect_value(t, other, joint)
	}
	testing.expectf(t, abs(linalg.length(v0.joints[2].tail) - 0.07) < 1e-6, "the last bone's end is %v away", linalg.length(v0.joints[2].tail))

	testing.expect_value(t, v0.springs[0].center, 0)
	testing.expect_value(t, v1.springs[0].center, 0)
	if testing.expect_value(t, len(v1.springs[0].colliders), 1) == false || testing.expect_value(t, len(v0.springs[0].colliders), 1) == false do return
	// The unknown shape kept its number, so the group still names the ball
	testing.expect_value(t, v1.colliders[v1.springs[0].colliders[0]], v0.colliders[v0.springs[0].colliders[0]])
	testing.expect_value(t, v1.colliders[2].tail, [3]f32{0, 1, 0})
}

/*
	Expressions both ways, on test_morph.glb's face (morphs 0 Smile and 1 Blink on node 0, which wears mesh 0; the file starts Blink at 0.25)
	and teeth (morph 2 on node 5, mesh 1). "Joy" and "happy" are one expression, 0.0's "Surprised" is the preset 1.0 has, and a morph or
	mesh the file does not have is passed over
*/
@(test)
both_vrm_versions_give_the_same_expressions :: proc(t:^testing.T) {
	block_v0 := `"VRM":{"blendShapeMaster":{"blendShapeGroups":[{"name":"Joy","presetName":"joy","isBinary":false,"binds":[{"mesh":0,"index":0,"weight":100},{"mesh":1,"index":0,"weight":50},{"mesh":0,"index":2,"weight":100},{"mesh":9,"index":0,"weight":100}]},{"name":"Blink","presetName":"blink","binds":[{"mesh":0,"index":1,"weight":75}]},{"name":"Surprised","presetName":"unknown","isBinary":true,"binds":[{"mesh":0,"index":0,"weight":20}]},{"name":"Smirk","presetName":"unknown","binds":[{"mesh":0,"index":0,"weight":40}]}]}}`
	block_v1 := `"VRMC_vrm":{"expressions":{"preset":{"happy":{"isBinary":false,"morphTargetBinds":[{"node":0,"index":0,"weight":1},{"node":5,"index":0,"weight":0.5},{"node":0,"index":2,"weight":1},{"node":2,"index":0,"weight":1}]},"blink":{"morphTargetBinds":[{"node":0,"index":1,"weight":0.75}]},"surprised":{"isBinary":true,"overrideBlink":"block","morphTargetBinds":[{"node":0,"index":0,"weight":0.2}]}},"custom":{"Smirk":{"overrideBlink":"blend","morphTargetBinds":[{"node":0,"index":0,"weight":0.4}]}}}}`
	for block, version in ([2]string{block_v0, block_v1}) {
		path, wrote := write_vrm(t, fmt.tprintf("matchbox_expressions_%d.vrm", version), "development/testdata/models/test_morph.glb", block)
		if wrote == false do return
		defer os.remove(path)
		data, ok := read_gltf_model(path)
		if testing.expect(t, ok, "a .vrm did not read") == false do return
		defer destroy_model_data(data)
		model := borrow_model(data)
		animator := create_animator(model)
		defer destroy_animator(&animator)
		expect_face :: proc(t:^testing.T, label:string, version:int, animator:Animator, want:[3]f32) {
			got := [3]f32{get_morph_weight(animator, 0), get_morph_weight(animator, 1), get_morph_weight(animator, 2)}
			testing.expectf(t, linalg.length(got - want) < 1e-5, "%d.0, %s: %v, not %v", version, label, got, want)
		}

		testing.expect_value(t, len(model.expressions), 4)
		testing.expect(t, set_expression_weight(&animator, model, .HAPPY, 1))
		expect_face(t, "happy", version, animator, {1, 0.25, 1})
		testing.expect(t, set_expression_weight(&animator, model, .BLINK, 1))
		expect_face(t, "happy and blinking", version, animator, {1, 1, 1})
		update_animator(&animator, model, 0.1)
		expect_face(t, "after an update", version, animator, {1, 1, 1})
		set_morph_weight(&animator, model, "Smile", 0.25)
		expect_face(t, "over a set morph", version, animator, {1.25, 1, 0.75})
		set_morph_weight(&animator, model, "Smile", 0)
		set_expression_weight(&animator, model, .HAPPY, 0)

		// The author's own, by name. 1.0 has it turn a blink down by as much
		testing.expect(t, set_expression_weight(&animator, model, "Smirk", 0.5))
		expect_face(t, "half a smirk", version, animator, {0.2, 1 if version == 0 else 0.625, 0})
		testing.expect_value(t, get_expression_weight(animator, model, "Smirk"), 0.5)
		set_expression_weight(&animator, model, "Smirk", 0)
		// A binary one is on past half, and in 1.0 stops the blink altogether
		set_expression_weight(&animator, model, .SURPRISED, 0.4)
		expect_face(t, "not yet surprised", version, animator, {0, 1, 0})
		set_expression_weight(&animator, model, .SURPRISED, 0.6)
		expect_face(t, "surprised", version, animator, {0.2, 1 if version == 0 else 0.25, 0})

		testing.expect(t, set_expression_weight(&animator, model, .SAD, 1) == false, "an expression the file lacks was found")
		testing.expect(t, set_expression_weight(&animator, model, .NONE, 1) == false, "NONE is not an expression")
	}
}

// The arm as a VRM Animation: its clip moves J0 as a bone, and J1 and J2 are taken for two expressions
@(private = "file")
ARM_ANIMATION :: `"VRMC_vrm_animation":{"specVersion":"1.0","humanoid":{"humanBones":{"hips":{"node":2},"leftThumbMetacarpal":{"node":3},"head":{"node":99}}},"expressions":{"preset":{"blinkLeft":{"node":3},"happy":{"node":99}},"custom":{"Smirk":{"node":4}}}}`

@(test)
a_vrm_animation_says_its_bones_and_its_expressions :: proc(t:^testing.T) {
	path, wrote := write_vrm(t, "matchbox_wave.vrma", "development/testdata/models/test_arm.glb", ARM_ANIMATION)
	if wrote == false do return
	defer os.remove(path)
	source, ok := load_animation_source(path)
	if testing.expect(t, ok, "the .vrma did not read") == false do return
	defer destroy_animation_source(source)

	testing.expect_value(t, source.skeleton.roles[2], Humanoid_Bone.HIPS)
	testing.expect_value(t, source.skeleton.roles[3], Humanoid_Bone.LEFT_THUMB_METACARPAL) // 1.0's names, not 0.0's
	testing.expect_value(t, source.animations[0].name, "Wave") // a clip with a name keeps it
	if testing.expect_value(t, len(source.expressions), 2) == false do return // the one on a node the file lacks is skipped
	for entry in source.expressions {
		if entry.name == "Smirk" {
			testing.expect_value(t, entry, Source_Expression{4, .NONE, entry.name})
		} else {
			testing.expect_value(t, entry, Source_Expression{3, .BLINK_LEFT, entry.name})
		}
	}
}

/*Blender's add-on never names the clip, so it goes by the file's name*/
@(test)
an_unnamed_vrm_animation_is_called_after_its_file :: proc(t:^testing.T) {
	text := `{"asset":{"version":"2.0"},"extensions":{"VRMC_vrm_animation":{}},"nodes":[{}]}`
	file, parse_error := gltf.parse(transmute([]u8)strings.clone(text, context.temp_allocator), {})
	if testing.expectf(t, parse_error == nil, "%v", parse_error) == false do return
	defer gltf.unload(file)
	source := Animation_Source{animations = make([]Model_Animation, 1)}
	defer destroy_animation_source(source)
	apply_vrm_animation(file, &source, "assets/clips/bow.vrma")
	testing.expect_value(t, source.animations[0].name, "bow")
}

/*
	A .vrma's weights become the character's own morphs. "happy" and "Smirk" both move morph 0 and add up; morph 1 starts at the file's
	0.25; "sad" is one the character lacks. A weight below 0 counts as 0, a stepped blink holds and jumps, and SURPRISED blocks it
*/
@(test)
a_vrm_animations_face_becomes_morph_tracks :: proc(t:^testing.T) {
	morphs := []Model_Morph{{name = "Smile"}, {name = "Blink", weight = 0.25}, {name = "Other"}}
	expressions := []Model_Expression {
		{expression = .HAPPY, name = "Joy", binds = {{0, 1}}},
		{expression = .BLINK, name = "Blink", binds = {{1, 0.5}}},
		{name = "Smirk", binds = {{0, 0.5}}},
		{expression = .SURPRISED, name = "Surprised", override_blink = .BLOCK},
	}
	model := Model{morphs = morphs, expressions = expressions}
	weigh :: proc(node:u32, interpolation:Animation_Interpolation, times:[]f32, vectors:[][3]f32) -> Animation_Track {
		return {node = node, path = .TRANSLATION, interpolation = interpolation, times = times, vectors = vectors}
	}
	happy := weigh(1, .LINEAR, {0, 1, 2}, {{0, 9, 9}, {1, 0, 0}, {-3, 0, 0}})
	smirk := weigh(2, .LINEAR, {0, 2}, {{0, 0, 0}, {1, 0, 0}})
	blink := weigh(3, .STEP, {0, 0.5, 1.5}, {{0, 0, 0}, {1, 0, 0}, {0, 0, 0}})
	sad := weigh(4, .LINEAR, {0, 2}, {{1, 0, 0}, {1, 0, 0}})
	surprised := weigh(5, .STEP, {0, 1}, {{0, 0, 0}, {1, 0, 0}})
	names := []Source_Expression{{1, .HAPPY, "happy"}, {2, .NONE, "Smirk"}, {3, .BLINK, "blink"}, {4, .SAD, "sad"}, {5, .SURPRISED, "surprised"}}

	Case :: struct {
		tracks:[]Animation_Track,
		time, smile, blink:f32,
	}
	calm, startled := []Animation_Track{happy, smirk, blink, sad}, []Animation_Track{happy, smirk, blink, sad, surprised}
	for test_case in ([]Case {
		{calm, 0, 0, 0.25},
		{calm, 0.4, 0.5, 0.25}, // 0.4 happy and half of 0.2 smirk
		{calm, 0.6, 0.75, 0.75},
		{calm, 1, 1.25, 0.75},
		{calm, 1.6, 0.4, 0.25},
		{calm, 2, 0.5, 0.25},
		{startled, 0.9, 1.125, 0.75},
		{startled, 1.2, 0.5, 0.25},
	}) {
		result := create_expression_tracks(model, {expressions = names}, {tracks = test_case.tracks})
		defer destroy_model_animations(slice.clone([]Model_Animation{{morph_tracks = result}}))
		if testing.expect_value(t, len(result), 2) == false do continue // none for morph 2
		weights:[3]f32
		for track in result do sample_morph_track(track, test_case.time, weights[:])
		testing.expectf(t, abs(weights[1] - test_case.blink) < 1e-3, "blink at %v: %v, not %v", test_case.time, weights[1], test_case.blink)
		testing.expectf(t, abs(weights[0] - test_case.smile) < 1e-3, "smile at %v: %v, not %v", test_case.time, weights[0], test_case.smile)
	}
	testing.expect(t, create_expression_tracks(model, {expressions = names}, {tracks = {sad}}) == nil, "a face from an expression the character lacks")
	testing.expect(t, create_expression_tracks({morphs = morphs}, {expressions = names}, {tracks = calm}) == nil, "a face on a character without expressions")
}

/*
	One material as each version writes it, its outline and rim with it, the numbers from a character VRoid Studio exported both ways: a face (shift -0.8 in 0.0, 0.71 in
	1.0) and the shade colour as sRGB in one and linear in the other. A 0.0 material of another shader has no toon settings
*/
@(test)
both_vrm_versions_give_the_same_toon_settings :: proc(t:^testing.T) {
	V1 :: `{"asset":{"version":"2.0"},"materials":[{"extensions":{"VRMC_materials_mtoon":{"shadeColorFactor":[0.9301109,0.623960435,0.708375931],"shadingShiftFactor":0.7099999,"shadingToonyFactor":0.909999967,"giEqualizationFactor":0.9,"parametricRimColorFactor":[0.05087609,0.05087609,0.05087609],"parametricRimFresnelPowerFactor":100,"parametricRimLiftFactor":0.1,"rimLightingMixFactor":1,"outlineWidthMode":"worldCoordinates","outlineWidthFactor":0.0008,"outlineColorFactor":[0.0612460561,0.008568122,0.014443838],"outlineLightingMixFactor":0}}},{}]}`
	V0 :: `{"asset":{"version":"2.0"},"extensions":{"VRM":{"materialProperties":[{"shader":"VRM/MToon","floatProperties":{"_ShadeShift":-0.8,"_ShadeToony":0.9,"_IndirectLightIntensity":0.1,"_RimFresnelPower":100,"_RimLift":0.1,"_RimLightingMix":0,"_OutlineWidthMode":1,"_OutlineWidth":0.08,"_OutlineColorMode":0,"_OutlineLightingMix":1},"vectorProperties":{"_ShadeColor":[0.9686274,0.8117647,0.858823538,1],"_RimColor":[0.25,0.25,0.25,1],"_OutlineColor":[0.2745098,0.0901960656,0.125490159,1]},"textureProperties":{}},{"shader":"VRM_USE_GLTFSHADER"}]}},"materials":[{},{}]}`
	for text, version in ([2]string{V0, V1}) {
		file, parse_error := gltf.parse(transmute([]u8)strings.clone(text, context.temp_allocator), {})
		if testing.expectf(t, parse_error == nil, "%d.0 did not parse: %v", version, parse_error) == false do continue
		defer gltf.unload(file)
		data:Model_Data
		images := make(map[gltf.Integer]int, context.temp_allocator)
		face, other:Model_Data_Part
		read_vrm_toon(file, 0, &face, &data, &images)
		read_vrm_toon(file, 1, &other, &data, &images)
		toon, has_toon := face.toon.?
		testing.expectf(t, has_toon, "%d.0: no settings", version)
		want := Toon_Material{shade_color = {0.9686274, 0.8117647, 0.8588235}, shift = 0.71, toony = 0.91, evenness = 0.9}
		testing.expectf(t, linalg.length(toon.shade_color - want.shade_color) < 1e-4, "%d.0: shade %v", version, toon.shade_color)
		testing.expectf(t, linalg.length([3]f32{toon.shift, toon.toony, toon.evenness} - [3]f32{want.shift, want.toony, want.evenness}) < 1e-4, "%d.0: %v", version, toon)
		rim, outline := toon.rim, toon.outline
		testing.expectf(t, linalg.length(rim.color - 0.25) < 1e-4 && rim.power == 100 && rim.lift == 0.1 && rim.lighting == 1 && rim.matcap_color == {}, "%d.0: rim %v", version, rim)
		testing.expectf(t, outline.mode == .WORLD && abs(outline.width - 0.0008) < 1e-7 && outline.lighting == 0 && linalg.length(outline.color - {0.2745098, 0.0901961, 0.1254902}) < 1e-4, "%d.0: outline %v", version, outline)
		testing.expectf(t, other.toon == nil, "%d.0: a material that is not MToon has settings", version)
	}
}

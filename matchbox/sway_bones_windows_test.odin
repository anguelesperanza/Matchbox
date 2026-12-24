#+build windows

package matchbox

import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"

SWAY_RING  :: 48
SWAY_ROWS  :: 13

/*
	Hips with two legs under them and a head above, a skirt round the hips held more by the legs the lower it goes, and hair hung off the
	head and skinned to nothing. The head's node is turned and twice the size, as an exporter may leave one
*/
@(private = "file")
make_sway_data :: proc() -> (data:Model_Data) {
	identity := linalg.QUATERNIONF32_IDENTITY
	names := [?]string{"hips", "left", "right", "head", "Hair", "Skirt"}
	data.skeleton = {
		parents = make([]i32, len(names)),
		rest = make([]Transform, len(names)),
		names = make([]string, len(names)),
		skins = make([]Model_Skin, 1),
	}
	copy(data.skeleton.parents, []i32{-1, 0, 0, 0, 3, -1})
	copy(data.skeleton.rest, []Transform {
		{position = {0, 1, 0}, rotation = identity, scale = 1},
		{position = {0.1, -0.1, 0}, rotation = identity, scale = 1},
		{position = {-0.1, -0.1, 0}, rotation = identity, scale = 1},
		{position = {0, 0.6, 0}, rotation = linalg.quaternion_angle_axis_f32(0.7, {0, 1, 0}), scale = 2},
		{rotation = identity, scale = 1},
		{rotation = identity, scale = 1},
	})
	for name, index in names do data.skeleton.names[index] = strings.clone(name)
	data.skeleton.order = calculate_skeleton_order(data.skeleton.parents)
	globals := calculate_skeleton_rest_globals(data.skeleton, context.temp_allocator)
	data.skeleton.skins[0] = {make([]u32, 3), make([]matrix[4, 4]f32, 3)}
	for joint in 0 ..< 3 do data.skeleton.skins[0].joints[joint], data.skeleton.skins[0].inverse_bind[joint] = u32(joint), linalg.inverse(globals[joint])

	ring :: proc(vertex:int, top, bottom, radius:f32) -> [3]f32 {
		angle := f32(vertex % SWAY_RING) / SWAY_RING * math.TAU
		return {math.sin(angle) * radius, math.lerp(top, bottom, f32(vertex / SWAY_RING) / (SWAY_ROWS - 1)), math.cos(angle) * radius}
	}
	skirt := Model_Data_Part{skinned_vertices = make([]Skinned_Vertex, SWAY_RING * SWAY_ROWS), mesh_node = 5, joint_map = make([]u32, 3)}
	copy(skirt.joint_map, []u32{0, 1, 2})
	for &vertex, index in skirt.skinned_vertices {
		vertex.position = ring(index, 1, 0.7, 0.2)
		legs := (1 - vertex.position.y) / 0.3 * 0.8
		left := legs * (0.5 + vertex.position.x / 0.4)
		vertex.joints = {0, 1, 2, 0}
		vertex.weights = {0, u8(left * 255), u8((legs - left) * 255), 0}
		vertex.weights[0] = 255 - vertex.weights[1] - vertex.weights[2]
	}
	hair := Model_Data_Part{vertices = make([]Lit_Vertex, SWAY_RING * SWAY_ROWS), rigid_node = 4}
	for &vertex, index in hair.vertices do vertex.position = ring(index, 1.7, 1.3, 0.1)
	append(&data.parts, skirt, hair)
	return
}

@(private = "file")
SKIRT_SWAY := Model_Sway{meshes = {"Skirt"}, anchor = "hips", top = 0.98, bottom = 0.7, chains = 24, bones = 5, stiffness = 2, gravity = 0.3, drag = 0.4}
@(private = "file")
HAIR_SWAY := Model_Sway{meshes = {"Hair"}, anchor = "head", top = 1.6, bottom = 1.3, chains = 12, bones = 3, stiffness = 1, gravity = 0.2, drag = 0.4, radius = 0.01}

/*Enough of a Model to pose: its parts without their meshes*/
@(private = "file")
make_sway_model :: proc(data:Model_Data) -> Model {
	model := Model{skeleton = data.skeleton, parts = make([]Model_Part, len(data.parts), context.temp_allocator)}
	for part, index in data.parts {
		model.parts[index] = {skin = part.skin, mesh_node = part.mesh_node, joint_map = part.joint_map}
		model.parts[index].mesh.skinned = len(part.skinned_vertices) > 0
	}
	return model
}

@(private = "file")
get_skinned_point :: proc(vertex:Skinned_Vertex, palette:[]matrix[4, 4]f32) -> (point:[3]f32) {
	for weight, slot in vertex.weights do point += (palette[vertex.joints[slot]] * [4]f32{vertex.position.x, vertex.position.y, vertex.position.z, 1}).xyz * (f32(weight) / 255)
	return
}

/*Poses the model with the left leg raised by `lift` and moves it along Z at `speed` for a second*/
@(private = "file")
play_sway :: proc(model:Model, animator:^Animator, lift, speed, travel:f32) {
	springs := create_spring_bones(model, travel)
	defer destroy_spring_bones(springs)
	for frame in 0 ..= 60 {
		copy(animator.pose.locals, model.skeleton.rest)
		animator.pose.locals[1].rotation = linalg.quaternion_angle_axis_f32(-lift, {1, 0, 0})
		resolve_skeleton_pose(model, animator.pose.locals, animator.pose.globals, animator.pose.palettes)
		update_spring_bones(&springs, model, animator, create_transform({0, 0, f32(frame) / 60 * speed}), 1.0 / 60 if frame > 0 else 0)
	}
}

@(test)
a_mesh_given_sway_bones_is_where_its_file_has_it_until_it_moves :: proc(t:^testing.T) {
	original := make_sway_data()
	defer destroy_model_data(original)
	data := make_sway_data()
	defer destroy_model_data(data)
	testing.expect(t, add_model_sway(&data, SKIRT_SWAY) && add_model_sway(&data, HAIR_SWAY))

	for part in data.parts do for vertex in part.skinned_vertices {
		total := 0
		for weight in vertex.weights do total += int(weight)
		if total != 255 do testing.expect_value(t, total, 255)
		for joint in vertex.joints do if int(joint) >= len(part.joint_map) do testing.expect(t, false, "a joint the part does not have")
	}

	before, after := make_sway_model(original), make_sway_model(data)
	plain := create_animator(before)
	defer destroy_animator(&plain)
	swaying := create_animator(after)
	defer destroy_animator(&swaying)
	// Held so stiffly that it stands still, with the leg down and with it raised
	for &joint in after.skeleton.springs.joints do joint.stiffness = 1000
	for lift in ([?]f32{0, 0.9}) {
		play_sway(before, &plain, lift, 0, 0)
		play_sway(after, &swaying, lift, 0, 0)
		worst:f32
		for vertex, index in data.parts[0].skinned_vertices {
			worst = max(worst, linalg.distance(get_skinned_point(vertex, swaying.pose.palettes[0]), get_skinned_point(original.parts[0].skinned_vertices[index], plain.pose.palettes[0])))
		}
		// The bottom half of the last bone has none below it to be mixed with, so with a leg up the hem is a little behind the file's own
		testing.expectf(t, worst < (0.016 if lift > 0 else 0.002), "with the leg at %v the skirt is %v m off", lift, worst)
		for vertex, index in data.parts[1].skinned_vertices {
			worst = linalg.distance(get_skinned_point(vertex, swaying.pose.palettes[1]), original.parts[1].vertices[index].position)
			if worst > 0.001 do testing.expectf(t, false, "the hair is %v m off", worst)
		}
	}
}

@(test)
cloth_sways_out_behind_and_not_into_the_body :: proc(t:^testing.T) {
	data := make_sway_data()
	defer destroy_model_data(data)
	testing.expect(t, add_model_sway(&data, SKIRT_SWAY) && add_model_sway(&data, HAIR_SWAY))
	model := make_sway_model(data)
	animator := create_animator(model)
	defer destroy_animator(&animator)
	play_sway(model, &animator, 0, 4, 0.25) // running ahead, towards +Z

	hem := data.parts[0].skinned_vertices[(SWAY_ROWS - 1) * SWAY_RING:]
	front, back := get_skinned_point(hem[0], animator.pose.palettes[0]), get_skinned_point(hem[SWAY_RING / 2], animator.pose.palettes[0])
	testing.expectf(t, back.z < -0.22, "the back of the hem is at %v", back)
	testing.expectf(t, front.z > 0.195, "the front of the hem is at %v", front)
	waist := get_skinned_point(data.parts[0].skinned_vertices[0], animator.pose.palettes[0])
	testing.expect(t, linalg.distance(waist, [3]f32{0, 1, 0.2}) < 0.001)

	ends := data.parts[1].skinned_vertices[(SWAY_ROWS - 1) * SWAY_RING:]
	testing.expect(t, get_skinned_point(ends[SWAY_RING / 2], animator.pose.palettes[1]).z < -0.12) // and the hair with it
}

@(test)
sway_for_what_a_model_has_not_got_changes_nothing :: proc(t:^testing.T) {
	data := make_sway_data()
	defer destroy_model_data(data)
	nodes := len(data.skeleton.rest)
	for change in 0 ..< 2 {
		sway := SKIRT_SWAY
		if change == 0 do sway.meshes = {"Cape"}
		else do sway.anchor = "tail"
		testing.expect(t, add_model_sway(&data, sway) == false)
	}
	testing.expect_value(t, len(data.skeleton.rest), nodes)
	testing.expect_value(t, len(data.skeleton.springs.joints), 0)
}

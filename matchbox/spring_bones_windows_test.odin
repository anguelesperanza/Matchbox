#+build windows

package matchbox

import "core:math"
import "core:math/linalg"
import "core:testing"

/*A head and a chain of two springs under it, with a ball on the head they must stay out of. The same rig as development/verify_spring_bones.py*/
@(private = "file")
make_spring_model :: proc() -> Model {
	allocator := context.temp_allocator
	identity := linalg.QUATERNIONF32_IDENTITY
	skeleton := Skeleton {
		parents = make([]i32, 4, allocator),
		rest = make([]Transform, 4, allocator),
		skins = make([]Model_Skin, 1, allocator), // is_model_skinned wants one
	}
	copy(skeleton.parents, []i32{-1, 0, 1, 2})
	copy(skeleton.rest, []Transform {
		{rotation = identity, scale = 1},
		{position = {0, 1, 0}, rotation = identity, scale = 1},
		{position = {0, 0.2, -0.1}, rotation = identity, scale = 1},
		{position = {0, -0.1, 0}, rotation = linalg.quaternion_angle_axis_f32(math.to_radians(f32(20)), {1, 0, 0}), scale = 1},
	})
	skeleton.order = calculate_skeleton_order(skeleton.parents, allocator)

	joint := Model_Spring_Joint{node = 2, tail = {0, -0.1, 0}, stiffness = 0.8, gravity = {0, -0.3, 0}, drag = 0.4, radius = 0.02}
	skeleton.springs.joints = make([]Model_Spring_Joint, 2, allocator)
	skeleton.springs.joints[0] = joint
	joint.node, joint.tail = 3, {0, -0.12, 0.02}
	skeleton.springs.joints[1] = joint
	skeleton.springs.colliders = make([]Model_Spring_Collider, 1, allocator)
	skeleton.springs.colliders[0] = {node = 1, offset = {0, 0.08, 0}, tail = {0, 0.08, 0}, radius = 0.15}
	skeleton.springs.springs = make([]Model_Spring, 1, allocator)
	skeleton.springs.springs[0] = {center = -1, colliders = make([]u32, 1, allocator)}
	return Model{skeleton = skeleton}
}

/*Where each spring's far end is drawn, from the pose and not from the simulation's own notes*/
@(private = "file")
get_spring_ends :: proc(model:Model, animator:Animator) -> (ends:[2][3]f32) {
	for joint, index in model.skeleton.springs.joints {
		ends[index] = (animator.pose.globals[joint.node] * [4]f32{joint.tail.x, joint.tail.y, joint.tail.z, 1}).xyz
	}
	return
}

@(private = "file")
calculate_test_path :: proc(time:f32, scale:f32 = 1) -> Transform {
	return create_transform([3]f32{0.5 * time, 0, 1.5 * time} * scale, linalg.quaternion_angle_axis_f32(2 * time, {0, 1, 0}), scale)
}

// Walks the path at `rate` updates a second for `time` seconds, then stands there for `rest` more
@(private = "file")
play_springs :: proc(model:Model, rate:int, time:f32, rest:f32 = 0, scale:f32 = 1, travel:f32 = 1) -> [2][3]f32 {
	animator := create_animator(model)
	defer destroy_animator(&animator)
	springs := create_spring_bones(model, travel)
	defer destroy_spring_bones(springs)

	delta_time := 1 / f32(rate)
	for frame in 0 ..= int(math.round((time + rest) * f32(rate))) {
		passed := delta_time if frame > 0 else 0
		update_animator(&animator, model, passed)
		update_spring_bones(&springs, model, &animator, calculate_test_path(min(f32(frame) * delta_time, time), scale), passed)
	}
	return get_spring_ends(model, animator)
}

/*At sixty updates a second, feeling all of its travel, a spring is the specification's own. The numbers are development/verify_spring_bones.py's*/
@(test)
springs_move_as_the_vrm_specification_says :: proc(t:^testing.T) {
	Expected :: struct {
		frame:int,
		ends:[2][3]f32,
	}
	model := make_spring_model()
	for want in ([]Expected {
		{5, {{0.001008, 1.131295, -0.172654}, {0.003468, 1.065894, -0.275205}}},
		{15, {{0.016505, 1.123918, -0.162762}, {0.043381, 1.057319, -0.260957}}},
		{40, {{0.054158, 1.133087, -0.150888}, {0.137089, 1.071902, -0.215532}}},
	}) {
		got := play_springs(model, 60, f32(want.frame) / 60)
		for end, index in got {
			testing.expectf(t, linalg.length(end - want.ends[index]) < 2e-5, "frame %v, joint %v: %v, numpy says %v", want.frame, index, end, want.ends[index])
		}
	}
}

/*The frame rate and the size a character is drawn at change what it looks like by little (1.2 cm at most here, in full motion) and by nothing*/
@(test)
springs_do_not_depend_on_the_frame_rate_or_the_size :: proc(t:^testing.T) {
	model := make_spring_model()
	want := play_springs(model, 60, 1)
	for rate in ([]int{30, 144, 240}) {
		got := play_springs(model, rate, 1)
		for end, index in got do testing.expectf(t, linalg.length(end - want[index]) < 0.012, "%v a second: joint %v is %v, not %v", rate, index, end, want[index])
	}
	double := play_springs(model, 60, 1, scale = 2)
	for end, index in double do testing.expectf(t, linalg.length(end - want[index]) < 1e-4, "at twice the size joint %v is %v, not %v", index, end, want[index])
}

/*Hair lags a moving head, then settles where it would hang if the head had never moved; a character whose hair feels no travel shows none*/
@(test)
springs_lag_and_then_settle :: proc(t:^testing.T) {
	model := make_spring_model()
	still := play_springs(model, 60, 0, rest = 4)
	moving := play_springs(model, 60, 1)
	settled := play_springs(model, 60, 1, rest = 4)
	unmoved := play_springs(model, 60, 1, rest = 3, travel = 0)

	testing.expectf(t, linalg.length(moving[1] - still[1]) > 0.02, "the far end lagged only %v", linalg.length(moving[1] - still[1]))
	for index in 0 ..< 2 {
		testing.expectf(t, linalg.length(settled[index] - still[index]) < 1e-3, "joint %v settled at %v, not %v", index, settled[index], still[index])
		testing.expectf(t, linalg.length(unmoved[index] - still[index]) < 1e-3, "joint %v felt travel it was told not to", index)
	}
}

/*A jump throws the hair unless it is reset, and a paused game (no time passing) keeps the hair where it was*/
@(test)
springs_can_be_reset_and_paused :: proc(t:^testing.T) {
	model := make_spring_model()
	animator := create_animator(model)
	defer destroy_animator(&animator)
	springs := create_spring_bones(model, 1)
	defer destroy_spring_bones(springs)
	rest := get_spring_ends(model, animator)

	update_spring_bones(&springs, model, &animator, create_transform([3]f32{0, 0, 0}), 0)
	testing.expect(t, linalg.length(get_spring_ends(model, animator)[1] - rest[1]) < 1e-5, "it does not begin at rest")
	update_animator(&animator, model, 0)
	reset_spring_bones(&springs)
	update_spring_bones(&springs, model, &animator, create_transform([3]f32{100, 0, 0}), 0)
	testing.expect(t, linalg.length(get_spring_ends(model, animator)[1] - rest[1]) < 1e-4, "a reset jump moved the hair")

	update_animator(&animator, model, 1.0 / 60)
	update_spring_bones(&springs, model, &animator, create_transform([3]f32{100, 0, 0.1}), 1.0 / 60)
	swung := get_spring_ends(model, animator)
	testing.expect(t, linalg.length(swung[1] - rest[1]) > 0.02, "a step forward did not move the hair")
	update_animator(&animator, model, 0)
	update_spring_bones(&springs, model, &animator, create_transform([3]f32{100, 0, 0.1}), 0)
	testing.expect(t, linalg.length(get_spring_ends(model, animator)[1] - swung[1]) < 1e-5, "the hair moved while paused")
}

@(test)
a_model_without_springs_is_left_alone :: proc(t:^testing.T) {
	model := make_spring_model()
	model.skeleton.springs = {}
	animator := create_animator(model)
	defer destroy_animator(&animator)
	springs := create_spring_bones(model)
	defer destroy_spring_bones(springs)
	before := animator.pose.globals[3]
	update_spring_bones(&springs, model, &animator, create_transform([3]f32{1, 2, 3}), 0.1)
	testing.expect_value(t, animator.pose.globals[3], before)
}

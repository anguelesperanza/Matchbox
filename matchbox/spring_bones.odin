package matchbox

/*
	Spring bones
	============
	Hair and clothing that sway. A VRoid character's hair hangs from bones no clip drives, and the file says how springy each
	one is and what it must not pass through (the head, the arms). This moves them:

		hair := mb.create_spring_bones(model)
		mb.update_animator(&animator, model, delta_time)
		mb.update_spring_bones(&hair, model, &animator, transform, delta_time) // after the clips, before the draw
		mb.render_model(model, animator, transform)

	The settings are the Model's (`skeleton.springs`, vrm_nri.odin reads them) and shared; the sway is each character's own, as an
	Animator is. It is a call of its own rather than part of update_animator because hair has to know where the character is in the
	world, and an animator never does.

	The step is the VRM specification's: a joint's far end keeps its speed, less some drag, is pulled back towards its rest
	direction and down by gravity, is held at the bone's length and pushed out of the colliders. Two things differ:
	- The specification moves by a fixed share each frame, so its hair is stiffer at 144 frames a second than at 30. Here the same numbers
	  are read as what they do at 60, and a long frame is cut into steps
	- It runs in the model's space, where the file's distances mean what they say whatever size the character is drawn at

	Nothing here is a target's own, but a .mbm does not carry the settings, so on the 3DS and Vita there is nothing to move
*/

import "core:math"
import "core:math/linalg"

/*A chain of springs, or several with the same colliders*/
Model_Spring :: struct {
	center:i32, // the node whose own movement the spring does not feel, -1 for none
	colliders:[]u32, // into Model_Springs.colliders
}

/*One bone that sways: the node that turns, and where its far end is*/
Model_Spring_Joint :: struct {
	node:u32,
	spring:u32,
	tail:[3]f32, // the far end, in the node's own space
	stiffness:f32, // the pull back to the rest direction
	gravity:[3]f32, // direction times strength, in the world
	drag:f32, // 0..1, the speed lost in a sixtieth of a second
	radius:f32, // of the far end, against colliders. For cloth, how much further from the body it is held than it was made
	cloth:Maybe([2]u32), // the two of Model_Springs.guides its ends are at, for a bone in cloth that is skinned to others; nil for hair on a head
}

/*
	A point of a cloth that other nodes hold: a skirt's hem goes with both legs, so no one bone above it says where it rests. These are
	the nodes, and it goes with them as a skinned vertex does. A joint between two of these rests exactly where the cloth would be with no
	springs, and sways from there, but never inwards: the body is there. add_model_sway writes them; a file has no such thing
*/
Spring_Guide :: struct {
	point:[3]f32, // in the model's space as the cloth was bound
	out:[3]f32, // away from the body, the same
	nodes:[4]u32,
	binds:[4]matrix[4, 4]f32, // the model's space to each node's own, as the cloth was bound
	weights:[4]f32, // adding up to 1
}

/*A ball, or a capsule when `tail` is not `offset`, that springs stay out of. Both are in the node's own space*/
Model_Spring_Collider :: struct {
	node:u32,
	offset:[3]f32,
	tail:[3]f32,
	radius:f32,
}

/*Every spring of a model, as its file gives them. Empty for a model with none*/
Model_Springs :: struct {
	springs:[]Model_Spring,
	joints:[]Model_Spring_Joint,
	colliders:[]Model_Spring_Collider,
	guides:[]Spring_Guide, // for cloth (Model_Spring_Joint.cloth)
}

/*Where a joint's far end is, and was a step ago, in the model's space*/
@(private)
Spring_Tail :: struct {
	current:[3]f32,
	previous:[3]f32,
}

/*A node the springs move: a joint, or something hanging from one (`joint` is -1), which has to follow*/
@(private)
Spring_Node :: struct {
	node:u32,
	joint:i32,
}

/*
	One character's sway. `travel` is how much of the character's movement through the world the springs feel, 0 to 1. VRoid ties
	its springs to the character's root, which is 0: only the body's own motion moves the hair, and a run or a turn does not.
	At 1 it is all felt, and a run's wind holds the hair out flat behind
*/
Spring_Bones :: struct {
	travel:f32,
	tails:[]Spring_Tail,
	nodes:[]Spring_Node, // parents first
	centers:[]matrix[4, 4]f32, // each spring's centre node, as it was last update
	colliders:[][2][3]f32, // each collider's two ends, worked out once an update
	guides:[]matrix[4, 4]f32, // where each guide's nodes have taken it from where it was bound, the same
	swings:[]quaternion128, // how far each joint of a cloth has swung from where it rests
	world:matrix[4, 4]f32, // the transform last update
	step:f32, // the length of the last step, which `previous` is that far behind
	settled:bool, // false until the tails have been put at rest
}

/*
	The sway for one character wearing `model`. A model without springs gets an empty one, which costs nothing to update, so a
	game need not ask. Allocates: pair it with destroy_spring_bones
*/
create_spring_bones :: proc(model:Model, travel:f32 = 0.25) -> (springs:Spring_Bones) {
	springs.travel = travel
	skeleton := model.skeleton
	if is_model_skinned(model) == false || len(skeleton.springs.joints) == 0 do return

	springs.tails = make([]Spring_Tail, len(skeleton.springs.joints))
	springs.centers = make([]matrix[4, 4]f32, len(skeleton.springs.springs))
	springs.colliders = make([][2][3]f32, len(skeleton.springs.colliders))
	springs.guides = make([]matrix[4, 4]f32, len(skeleton.springs.guides))
	springs.swings = make([]quaternion128, len(skeleton.springs.joints) if len(skeleton.springs.guides) > 0 else 0)

	joint_of := make([]i32, len(skeleton.parents), context.temp_allocator)
	moves := make([]bool, len(skeleton.parents), context.temp_allocator)
	for &joint in joint_of do joint = -1
	for joint, index in skeleton.springs.joints do joint_of[joint.node] = i32(index)

	nodes := make([dynamic]Spring_Node)
	for node in skeleton.order {
		parent := skeleton.parents[node]
		moves[node] = joint_of[node] >= 0 || (parent >= 0 && moves[parent])
		if moves[node] do append(&nodes, Spring_Node{node, joint_of[node]})
	}
	springs.nodes = nodes[:]
	return
}

destroy_spring_bones :: proc(springs:Spring_Bones) {
	delete(springs.tails)
	delete(springs.nodes)
	delete(springs.centers)
	delete(springs.colliders)
	delete(springs.guides)
	delete(springs.swings)
}

/*Puts the hair back at rest on the next update. For a character that has been moved in one go: without it, the jump throws its hair*/
reset_spring_bones :: proc(springs:^Spring_Bones) {
	springs.settled = false
}

/*
	Moves the springs on by `delta_time` and turns their bones in the animator's pose. Call it after update_animator, every frame
	that is called: an animator works its pose out afresh, without the sway. `transform` is the one the character is drawn with.
	A clip that drives a spring's bone is overruled
*/
update_spring_bones :: proc(springs:^Spring_Bones, model:Model, animator:^Animator, transform:Transform, delta_time:f32) {
	skeleton := model.skeleton
	if len(springs.nodes) == 0 || len(springs.tails) != len(skeleton.springs.joints) do return
	if len(animator.pose.globals) != len(skeleton.rest) do return
	globals := animator.pose.globals

	world := calculate_transform_matrix(transform)
	to_model := linalg.inverse(world)
	// What stood still in the world has moved the other way as the model sees it
	drift := to_model * springs.world if springs.settled else linalg.MATRIX4F32_IDENTITY
	if springs.settled {
		for spring, index in skeleton.springs.springs {
			if spring.center < 0 do continue
			carry := globals[spring.center] * linalg.inverse(springs.centers[index])
			for joint, joint_index in skeleton.springs.joints {
				if int(joint.spring) != index do continue
				tail := &springs.tails[joint_index]
				tail^ = {transform_point(carry, tail.current), transform_point(carry, tail.previous)}
			}
		}
	}
	springs.world = world
	for spring, index in skeleton.springs.springs do if spring.center >= 0 do springs.centers[index] = globals[spring.center]
	for collider, index in skeleton.springs.colliders {
		springs.colliders[index] = {transform_point(globals[collider.node], collider.offset), transform_point(globals[collider.node], collider.tail)}
	}

	for guide, index in skeleton.springs.guides {
		springs.guides[index] = {}
		for weight, slot in guide.weights do if weight > 0 {
			moved := globals[guide.nodes[slot]] * guide.binds[slot]
			for column in 0 ..< 4 do springs.guides[index][column] += moved[column] * weight
		}
	}

	// A sixtieth of a second at most to a step; a stall is not caught up on
	time := clamp(delta_time, 0, 0.1)
	step_count := int(math.ceil(time * 60 - 0.01))
	step := time / f32(max(step_count, 1))
	// Gravity is the world's; the model may be turned, and its scale is not gravity's business
	world_to_model := linalg.matrix3_from_quaternion(linalg.quaternion_inverse(transform.rotation))

	for _ in 0 ..< max(step_count, 1) {
		// A share of the travel to each step: all of it in the first gives a long frame's hair one shove, and 30 frames a second another look
		share := springs.travel / f32(max(step_count, 1))
		for &tail in springs.tails {
			tail.current = linalg.lerp(tail.current, transform_point(drift, tail.current), share)
			tail.previous = linalg.lerp(tail.previous, transform_point(drift, tail.previous), share)
		}
		for entry in springs.nodes {
			parent := skeleton.parents[entry.node]
			above := globals[parent] if parent >= 0 else linalg.MATRIX4F32_IDENTITY
			local := &animator.pose.locals[entry.node]
			if entry.joint >= 0 && skeleton.springs.joints[entry.joint].cloth != nil {
				globals[entry.node] = move_cloth_joint(springs, skeleton, entry, world_to_model, step if step_count > 0 else 0)
				continue
			}
			if entry.joint >= 0 {
				rest := local^
				rest.rotation = skeleton.rest[entry.node].rotation
				resting := above * calculate_transform_matrix(rest)
				head := calculate_spring_head(resting)
				home := transform_point(resting, skeleton.springs.joints[entry.joint].tail)
				move_spring_joint(springs, skeleton.springs, int(entry.joint), head, home, {}, world_to_model, step if step_count > 0 else 0)

				// The turn from the rest direction to where the end has gone, in the node's own space. A transposed rotation is its
				// inverse, and a uniform scale only changes the length
				joint := skeleton.springs.joints[entry.joint]
				away := springs.tails[entry.joint].current - calculate_spring_head(resting)
				own := linalg.transpose(cast(matrix[3, 3]f32)resting) * away
				local.rotation = rest.rotation * linalg.quaternion_between_two_vector3_f32(linalg.normalize(joint.tail), linalg.normalize(own))
			}
			globals[entry.node] = above * calculate_transform_matrix(local^)
		}
		springs.settled = true
		if step_count > 0 do springs.step = step
	}
	resolve_skeleton_palettes(model, globals, animator.pose.palettes)
}

/*
	One joint of a cloth, moved by a step, and its node's new global: where the nodes that hold the cloth have it, moved along with the end
	of the joint above and turned by its own swing. It is not a bone's transform, as skinning by several nodes is not, so the local stays unused
*/
@(private = "file")
move_cloth_joint :: proc(springs:^Spring_Bones, skeleton:Skeleton, entry:Spring_Node, world_to_model:matrix[3, 3]f32, step:f32) -> matrix[4, 4]f32 {
	index := int(entry.joint)
	ends := skeleton.springs.joints[index].cloth.?
	top, bottom := skeleton.springs.guides[ends[0]], skeleton.springs.guides[ends[1]]
	head := transform_point(springs.guides[ends[0]], top.point)
	along := transform_point(springs.guides[ends[1]], bottom.point) - head

	// Hung from the end of the joint above, and turned as that is. A chain's joints are in order, so that one is just before this
	at, swing := head, linalg.QUATERNIONF32_IDENTITY
	if index > 0 {
		above := skeleton.springs.joints[index - 1]
		if above_ends, is_cloth := above.cloth.?; is_cloth && above_ends[1] == ends[0] do at, swing = springs.tails[index - 1].current, springs.swings[index - 1]
	}
	out := linalg.normalize0((cast(matrix[3, 3]f32)springs.guides[ends[1]]) * bottom.out)
	rest := along
	along = linalg.quaternion_mul_vector3(swing, along) + out * skeleton.springs.joints[index].radius
	move_spring_joint(springs, skeleton.springs, index, at, at + along, out, world_to_model, step)

	swung := springs.tails[index].current - at
	if linalg.length(rest) > 1e-6 && linalg.length(swung) > 1e-6 {
		along = linalg.quaternion_mul_vector3(swing, rest)
		swing = linalg.quaternion_between_two_vector3_f32(linalg.normalize(along), linalg.normalize(swung)) * swing
	}
	springs.swings[index] = swing
	held := springs.guides[ends[0]] // the bone's vertices are about its middle, so it goes half with each end
	for column in 0 ..< 4 do held[column] = (held[column] + springs.guides[ends[1]][column]) * 0.5
	return linalg.matrix4_translate(at) * linalg.matrix4_from_quaternion(swing) * linalg.matrix4_translate(-head) * held * linalg.matrix4_translate(top.point)
}

/*One joint's far end, moved by a step. `head` and `home` are its two ends as they are at rest under the joint above as that is now. With `out`, it is kept from going the other way from `home`*/
@(private = "file")
move_spring_joint :: proc(springs:^Spring_Bones, settings:Model_Springs, index:int, head, home, out:[3]f32, world_to_model:matrix[3, 3]f32, step:f32) {
	joint := settings.joints[index]
	tail := &springs.tails[index]
	length := linalg.length(home - head)
	if springs.settled == false {
		tail^ = {home, home}
		return
	}

	next := tail.current
	if step > 0 {
		// The specification, at 60 frames a second, keeps `kept` of the speed each frame and adds the pull to it. Over part of a frame the
		// speed kept is a power, and the pull has to shrink by that same series: by the step's length alone, shorter steps would hang looser
		kept := 1 - clamp(joint.drag, 0, 1)
		frames := step * 60
		kept_now := math.pow(kept, frames)
		pull := (1 - kept_now) / (1 - kept) if kept < 1 else frames
		if springs.step > 0 do next += (tail.current - tail.previous) * (step / springs.step) * kept_now
		next += (linalg.normalize0(home - head) * joint.stiffness + world_to_model * joint.gravity) * (step * pull)
	}
	next = calculate_spring_reach(head, next, home, length)
	for collider_index in settings.springs[joint.spring].colliders {
		ends := springs.colliders[collider_index]
		along := ends[1] - ends[0]
		closest := ends[0]
		if square := linalg.dot(along, along); square > 0 do closest += along * clamp(linalg.dot(next - ends[0], along) / square, 0, 1)
		out := next - closest
		reach := settings.colliders[collider_index].radius + joint.radius
		if distance := linalg.length(out); distance < reach && distance > 0 {
			next = calculate_spring_reach(head, closest + out * (reach / distance), home, length)
		}
	}
	if inwards := linalg.dot(next - home, out); inwards < 0 do next = calculate_spring_reach(head, next - out * inwards, home, length)
	if step > 0 do tail.previous = tail.current
	tail.current = next
}

// The point at the bone's length from its head towards `end`; its rest when `end` is on the head and there is no direction
@(private = "file")
calculate_spring_reach :: proc(head, end, home:[3]f32, length:f32) -> [3]f32 {
	away := end - head
	distance := linalg.length(away)
	return head + away * (length / distance) if distance > 1e-6 else home
}

@(private = "file")
calculate_spring_head :: proc(resting:matrix[4, 4]f32) -> [3]f32 {
	return {resting[0, 3], resting[1, 3], resting[2, 3]}
}

@(private = "file")
transform_point :: proc(m:matrix[4, 4]f32, point:[3]f32) -> [3]f32 {
	return (m * [4]f32{point.x, point.y, point.z, 1}).xyz
}

@(private)
destroy_model_springs :: proc(springs:Model_Springs) {
	for spring in springs.springs do delete(spring.colliders)
	delete(springs.springs)
	delete(springs.joints)
	delete(springs.colliders)
	delete(springs.guides)
}

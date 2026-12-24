package matchbox

/*
	Skeleton
	========
	What a skinned model carries besides its meshes, and the maths that turns a pose into the
	matrices a skinning vertex shader needs. Shared by every target and free of any GPU object, so
	the tests check the numbers on a machine with no graphics. Ported from main's animation3d.odin
	(G6); the playback that drives it is animator.odin.

	The split is the one the cameras use. A `Model` holds what came out of the file and never
	changes: the skeleton's rest pose, its hierarchy and the clips. An `Animator` holds one
	character's playback. Two goblins share one Model and have an Animator each.

	The 2D sprite animation owns the plain names (`Animation_Clip`, `update_animation`), so the
	skeletal ones are `Model_Animation` and `update_animator`.
*/

import "core:math"
import "core:math/linalg"

/*Which part of a joint's transform a track drives. glTF's fourth path, `weights`, drives morphs and has a track of its own (Morph_Track)*/
Animation_Path :: enum {
	TRANSLATION,
	ROTATION,
	SCALE,
}

/*
	How a track gets from one keyframe to the next. All three of glTF's, because a file picks per
	sampler and mixes them freely: the VRoid and Mesh2Motion exports this was written against are
	STEP channels from end to end
*/
Animation_Interpolation :: enum {
	LINEAR,
	STEP,
	CUBIC,
}

/*
	One node's worth of one channel: the times and the values at them. Rotations live in `quats` and
	everything else in `vectors`, because a rotation is slerped and a translation lerped and the
	two were never going to share code. Under `.CUBIC` there are three values per keyframe
	(in-tangent, value, out-tangent), so the arrays are three times as long as `times`
*/
Animation_Track :: struct {
	node:u32,
	path:Animation_Path,
	interpolation:Animation_Interpolation,
	times:[]f32,
	vectors:[][3]f32,
	quats:[]quaternion128,
}

/*One clip: everything that moves, and how long it runs*/
Model_Animation :: struct {
	name:string,
	duration:f32,
	tracks:[]Animation_Track,
	morph_tracks:[]Morph_Track, // the weights it drives (morph.odin); in a retargeted clip only a .vrma's, and none in a .mbm
}

/*
	One skin: which nodes are its joints, and the matrix that takes each joint back to the pose the
	mesh was modelled in. `joints` is an index into the skeleton's nodes, and the position in this
	array is what a vertex's JOINTS_0 refers to. The two are different numbers, and confusing them is
	the classic skinning bug: a character folded inside out
*/
Model_Skin :: struct {
	joints:[]u32,
	inverse_bind:[]matrix[4, 4]f32,
}

/*
	One role in the humanoid vocabulary (VRM's, which Unity's and Unreal's mannequins also fit).
	**The three thumb bones are named the VRM 1.0 way**: `*_THUMB_METACARPAL` is the thumb's base joint
	and `*_THUMB_PROXIMAL` the middle one. Unity's `LeftThumbProximal` is the base joint, so a table written from
	Unity's enum by eye maps the whole thumb one joint out
*/
Humanoid_Bone :: enum {
	NONE, // the zero value, so an unmapped entry is falsy

	HIPS,
	SPINE,
	CHEST,
	UPPER_CHEST,
	NECK,
	HEAD,

	LEFT_EYE,
	RIGHT_EYE,
	JAW,

	LEFT_UPPER_LEG,
	LEFT_LOWER_LEG,
	LEFT_FOOT,
	LEFT_TOES,
	RIGHT_UPPER_LEG,
	RIGHT_LOWER_LEG,
	RIGHT_FOOT,
	RIGHT_TOES,

	LEFT_SHOULDER,
	LEFT_UPPER_ARM,
	LEFT_LOWER_ARM,
	LEFT_HAND,
	RIGHT_SHOULDER,
	RIGHT_UPPER_ARM,
	RIGHT_LOWER_ARM,
	RIGHT_HAND,

	LEFT_THUMB_METACARPAL,
	LEFT_THUMB_PROXIMAL,
	LEFT_THUMB_DISTAL,
	LEFT_INDEX_PROXIMAL,
	LEFT_INDEX_INTERMEDIATE,
	LEFT_INDEX_DISTAL,
	LEFT_MIDDLE_PROXIMAL,
	LEFT_MIDDLE_INTERMEDIATE,
	LEFT_MIDDLE_DISTAL,
	LEFT_RING_PROXIMAL,
	LEFT_RING_INTERMEDIATE,
	LEFT_RING_DISTAL,
	LEFT_LITTLE_PROXIMAL,
	LEFT_LITTLE_INTERMEDIATE,
	LEFT_LITTLE_DISTAL,

	RIGHT_THUMB_METACARPAL,
	RIGHT_THUMB_PROXIMAL,
	RIGHT_THUMB_DISTAL,
	RIGHT_INDEX_PROXIMAL,
	RIGHT_INDEX_INTERMEDIATE,
	RIGHT_INDEX_DISTAL,
	RIGHT_MIDDLE_PROXIMAL,
	RIGHT_MIDDLE_INTERMEDIATE,
	RIGHT_MIDDLE_DISTAL,
	RIGHT_RING_PROXIMAL,
	RIGHT_RING_INTERMEDIATE,
	RIGHT_RING_DISTAL,
	RIGHT_LITTLE_PROXIMAL,
	RIGHT_LITTLE_INTERMEDIATE,
	RIGHT_LITTLE_DISTAL,
}

/*
	The node hierarchy a model's animation moves. `rest` is the transform each node has in the file
	before any clip touches it, and is what a pose starts from every frame: a clip that drives only
	the arms leaves the legs at rest rather than at the origin. `order` is the nodes sorted so a
	parent comes before its children; glTF does not promise that and a global transform needs it.
	`names` is indexed like `parents`, "" for a node the file left unnamed
*/
Skeleton :: struct {
	parents:[]i32, // -1 for a root
	rest:[]Transform,
	order:[]u32,
	names:[]string,
	skins:[]Model_Skin,
	roles:[]Humanoid_Bone, // the humanoid role a VRM file gives each node; nil from any other file, and from a .mbm, as only retargeting reads it
	springs:Model_Springs, // hair and clothing that sway, from a VRM file (spring_bones.odin); empty from any other, and from a .mbm
}

/*Whether a model has a skeleton at all. A cube does not*/
is_model_skinned :: proc(model:Model) -> bool {
	return len(model.skeleton.rest) > 0 && len(model.skeleton.skins) > 0
}

/*Frees what a loader made for the skeleton and the clips*/
destroy_skeleton :: proc(skeleton:Skeleton) {
	delete(skeleton.parents)
	delete(skeleton.rest)
	delete(skeleton.order)
	for name in skeleton.names do delete(name)
	delete(skeleton.names)
	for skin in skeleton.skins {
		delete(skin.joints)
		delete(skin.inverse_bind)
	}
	delete(skeleton.skins)
	delete(skeleton.roles)
	destroy_model_springs(skeleton.springs)
}

destroy_model_animations :: proc(animations:[]Model_Animation) {
	for clip in animations {
		delete(clip.name)
		for track in clip.tracks {
			delete(track.times)
			delete(track.vectors)
			delete(track.quats)
		}
		delete(clip.tracks)
		for track in clip.morph_tracks {
			delete(track.times)
			delete(track.values)
		}
		delete(clip.morph_tracks)
	}
	delete(animations)
}

/*Parents before children: the order a global transform needs. A cycle (a broken file) leaves the nodes in it out*/
calculate_skeleton_order :: proc(parents:[]i32, allocator := context.allocator) -> []u32 {
	order := make([dynamic]u32, 0, len(parents), allocator)
	placed := make([]bool, len(parents), context.temp_allocator)

	// Repeated sweeps rather than a recursion: a deep rig costs a few passes and cannot overflow the stack
	progress := true
	for progress {
		progress = false
		for node in 0 ..< len(parents) {
			if placed[node] do continue
			parent := parents[node]
			if parent < 0 || (int(parent) < len(parents) && placed[parent]) {
				placed[node] = true
				append(&order, u32(node))
				progress = true
			}
		}
	}
	return order[:]
}

/*
	Writes one playback's pose into `into`, from the rest pose every time rather than from what was
	there before: a clip drives some joints and not others, and the ones it leaves alone belong where
	the file put them. Accumulating instead would let them drift
*/
sample_skeleton_pose :: proc(model:Model, clip:int, time:f32, into:[]Transform) {
	copy(into, model.skeleton.rest)
	if clip < 0 || clip >= len(model.animations) do return

	for track in model.animations[clip].tracks {
		if int(track.node) >= len(into) do continue
		sample_track(track, time, &into[track.node])
	}
}

/*
	sample_skeleton_pose for the nodes whose `mask` weight is above 0 only: a layer that touches the upper body reads the tracks of the upper
	body, not the whole rig's. Every node still starts from rest, so a masked node the clip has no track for is at rest rather than stale
*/
sample_skeleton_pose_masked :: proc(model:Model, clip:int, time:f32, mask:[]f32, into:[]Transform) {
	copy(into, model.skeleton.rest)
	if clip < 0 || clip >= len(model.animations) do return

	for track in model.animations[clip].tracks {
		if int(track.node) >= len(into) || int(track.node) >= len(mask) do continue
		if mask[track.node] <= 0 do continue
		sample_track(track, time, &into[track.node])
	}
}

/*
	`sample` laid on `base` as a change from `first` (the same node at the start of the layer's clip), scaled by `strength`: translation and
	scale are the difference added; rotation is `sample * inverse(first)`, slerped from the identity by `strength` and turned onto the base.
	If `base` is `first` the result is `sample` (at strength 1), so a clip authored from its rest pose adds its motion and nothing else
*/
calculate_transform_additive :: proc(base, sample, first:Transform, strength:f32) -> Transform {
	delta := sample.rotation * conj(first.rotation)
	return Transform {
		position = base.position + (sample.position - first.position) * strength,
		rotation = linalg.quaternion_slerp_f32(linalg.QUATERNIONF32_IDENTITY, delta, strength) * base.rotation,
		scale = base.scale + (sample.scale - first.scale) * strength,
	}
}

/*One transform part-way between two others: slerp for rotation (a component-wise mix takes the chord and shortens a limb), lerp for the rest*/
calculate_transform_mix :: proc(a, b:Transform, t:f32) -> Transform {
	return Transform {
		position = linalg.lerp(a.position, b.position, t),
		rotation = linalg.quaternion_slerp_f32(a.rotation, b.rotation, t),
		scale = linalg.lerp(a.scale, b.scale, t),
	}
}

/*
	Local transforms to global matrices, then to each part's palette. A palette entry is
	`inverse(mesh node's global) * joint's global * joint's inverse bind`, glTF's formula in full. The
	first factor is the identity in most files and not in all. `palettes[i]` belongs to
	`model.parts[i]`, in the order of that part's `joint_map`; a slot that cannot be resolved stays the
	identity, which leaves its vertices where they are (a zero matrix would collapse them)
*/
resolve_skeleton_pose :: proc(model:Model, locals:[]Transform, globals:[]matrix[4, 4]f32, palettes:[][]matrix[4, 4]f32) {
	skeleton := model.skeleton

	for node in skeleton.order {
		local := calculate_transform_matrix(locals[node])
		parent := skeleton.parents[node]
		if parent < 0 {
			globals[node] = local
		} else {
			globals[node] = globals[parent] * local
		}
	}
	resolve_skeleton_palettes(model, globals, palettes)
}

/*The palettes alone, for a pose whose globals are already right: update_spring_bones moves a few nodes after the rest are settled*/
@(private)
resolve_skeleton_palettes :: proc(model:Model, globals:[]matrix[4, 4]f32, palettes:[][]matrix[4, 4]f32) {
	skeleton := model.skeleton
	for part, index in model.parts {
		if part.mesh.skinned == false || part.skin < 0 || part.skin >= len(skeleton.skins) do continue
		if len(palettes[index]) == 0 do continue

		skin := skeleton.skins[part.skin]
		mesh_inverse := linalg.MATRIX4F32_IDENTITY
		if part.mesh_node >= 0 && part.mesh_node < len(globals) {
			mesh_inverse = linalg.inverse(globals[part.mesh_node])
		}

		for slot in 0 ..< len(palettes[index]) do palettes[index][slot] = linalg.MATRIX4F32_IDENTITY

		// Indexed by the part's compact slot, not the skin's joint number: `joint_map` turns one into the other
		for joint, slot in part.joint_map {
			if int(joint) >= len(skin.joints) do continue
			node := skin.joints[joint]
			if int(node) >= len(globals) do continue
			palettes[index][slot] = mesh_inverse * globals[node] * skin.inverse_bind[joint]
		}
	}
}

/*
	The keyframe at or before `time` and how far past it: the left key's index and a 0..1 blend to the
	next. Before the first key or after the last it clamps, as glTF asks. Bisects: a linear search
	for sixty-six tracks a frame is a millisecond nobody asked for
*/
calculate_track_frame :: proc(times:[]f32, time:f32) -> (index:int, blend:f32) {
	if len(times) <= 1 do return 0, 0
	if time <= times[0] do return 0, 0
	if time >= times[len(times) - 1] do return len(times) - 1, 0

	low, high := 0, len(times) - 1
	for high - low > 1 {
		mid := (low + high) / 2
		if times[mid] <= time {
			low = mid
		} else {
			high = mid
		}
	}

	span := times[high] - times[low]
	if span <= 0 do return low, 0
	return low, (time - times[low]) / span
}

// Hermite, which is what glTF's CUBICSPLINE is. `span` scales the tangents because they are given per second
@(private)
calculate_hermite :: proc(v0, out_tangent, v1, in_tangent:$T, t, span:f32) -> T {
	t2 := t * t
	t3 := t2 * t
	return (2 * t3 - 3 * t2 + 1) * v0 + (t3 - 2 * t2 + t) * span * out_tangent + (-2 * t3 + 3 * t2) * v1 + (t3 - t2) * span * in_tangent
}

@(private)
sample_track :: proc(track:Animation_Track, time:f32, into:^Transform) {
	if len(track.times) == 0 do return

	index, blend := calculate_track_frame(track.times, time)
	next := min(index + 1, len(track.times) - 1)

	switch track.path {
	case .ROTATION:
		if len(track.quats) == 0 do return

		switch track.interpolation {
		case .STEP:
			into.rotation = track.quats[index]
		case .CUBIC:
			// The value elements either side, slerped. The tangents are dropped: a cubic spline through
			// quaternions is not the shape of one through their components, and no exporter tested writes it
			into.rotation = linalg.quaternion_slerp_f32(track.quats[index * 3 + 1], track.quats[next * 3 + 1], blend)
		case .LINEAR:
			into.rotation = linalg.quaternion_slerp_f32(track.quats[index], track.quats[next], blend)
		}

	case .TRANSLATION, .SCALE:
		if len(track.vectors) == 0 do return

		value:[3]f32
		switch track.interpolation {
		case .STEP:
			value = track.vectors[index]
		case .CUBIC:
			span := track.times[next] - track.times[index]
			value = calculate_hermite(track.vectors[index * 3 + 1], track.vectors[index * 3 + 2], track.vectors[next * 3 + 1], track.vectors[next * 3 + 0], blend, span)
		case .LINEAR:
			value = linalg.lerp(track.vectors[index], track.vectors[next], blend)
		}

		if track.path == .TRANSLATION {
			into.position = value
		} else {
			into.scale = value
		}
	}
}

/*
	A clip's time moved on by `delta_time * speed`, wrapped when it loops. `mod` rather than a subtract,
	so a long stall or a big speed does not leave the time several clips past the end. A one-shot stops
	on its last pose with `playing` false
*/
advance_playback_time :: proc(playback:^Animation_Playback, duration:f32, delta_time:f32) {
	if playback.playing == false do return

	playback.time += delta_time * playback.speed

	if playback.looping {
		if duration > 0 {
			playback.time = math.mod(playback.time, duration)
			if playback.time < 0 do playback.time += duration
		}
	} else if playback.time >= duration {
		playback.time = duration
		playback.playing = false
	} else if playback.time < 0 {
		playback.time = 0
		playback.playing = false
	}
}

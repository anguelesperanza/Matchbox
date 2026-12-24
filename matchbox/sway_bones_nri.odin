#+build windows, linux:android

package matchbox

/*
	Sway bones
	==========
	Spring bones (spring_bones.odin) move bones the file provides. Many characters have none: the hair is one mesh hung off the head,
	and a skirt follows the hips and legs alone. This gives such a mesh bones of its own as the model is loaded, with the springs to
	move them, so it sways as a VRM character's does:

		sway := [?]Model_Sway{{
			meshes = {"Hair"}, anchor = "Head", top = 1.58, bottom = 1.15, chains = 16, bones = 4,
			stiffness = 0.8, gravity = 0.3, drag = 0.4, radius = 0.01,
			colliders = {{from = "Spine2", to = "Neck", radius = 0.09}},
		}}
		model, ok := load_model_with_sway_checked("character.glb", sway[:])
		hair := create_spring_bones(model) // and the rest as for any other

	The bones are chains hanging straight down in a ring, each joint in the middle of the mesh around it, from `top` to `bottom`. A
	vertex follows the two chains it is between and the two bones it is between. Above `top` it stays as the file has it, and it goes
	over to the chains across the first half of a bone, so nothing tears there.

	A mesh the file already skins keeps all that does for it: the chains move as its own weights would move them (Spring_Guide), so a skirt
	still goes up with a raised leg, and only the swaying is added. Such cloth never sways inwards, so it needs no colliders.

	Heights are the model's own, as it stands in its file, which must be how its skins were bound: a T-pose, for most.

	PC only for now, as a .mbm carries no springs
*/

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"

/*A capsule the chains stay out of, along the bone from one node to another: a thigh, say. With no `to` it is a ball on `from`*/
Model_Sway_Collider :: struct {
	from, to:string, // node names
	offset:[3]f32, // added to both ends, in the model's space as it stands in its file
	radius:f32, // made smaller where the mesh is closer than this to begin with, or it would be pushed out standing still
}

/*One lot of hair or cloth, and how it hangs*/
Model_Sway :: struct {
	meshes:[]string, // the names of the nodes the meshes are on. Several share the chains: a belt moves with its skirt
	anchor:string, // the node the chains hang from
	top, bottom:f32, // the heights the swaying begins at and the chains end at
	chains:int, // round the ring
	bones:int, // down each chain
	stiffness:f32, // these four as in Model_Spring_Joint. A `radius` of a few millimetres keeps the body from showing through cloth
	gravity:f32, // straight down
	drag:f32,
	radius:f32,
	colliders:[]Model_Sway_Collider,
}

/*Where the chains hang: the middle of their ring, x and z, and each chain's joints from the top down, `bones` + 1 of them, chain after chain*/
@(private = "file")
Sway_Shape :: struct {
	middle:[2]f32,
	points:[][3]f32,
	holds:[]map[u32]f32, // which nodes held the mesh around each point, and how much
}

/*load_model_checked, with the hair and cloth `sway` describes given bones to sway by. One that can't be is left as the file has it*/
load_model_with_sway_checked :: proc(filename:string, sway:[]Model_Sway, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool) {
	path, found := find_asset(filename, .MODEL)
	if found == false {
		print("No such model file:", filename)
		return {}, false
	}
	defer delete(path)
	return load_model_from_path_with_sway(path, filter, sway)
}

/*
	Gives `data` the bones and springs `sway` describes, and its meshes the weights to follow them. False, with the reason printed and
	nothing changed, when a mesh or the anchor is not in it. Call it between read_gltf_model and create_model_from_data
*/
add_model_sway :: proc(data:^Model_Data, sway:Model_Sway) -> bool {
	skeleton := &data.skeleton
	find_node :: proc(names:[]string, name:string) -> (u32, bool) {
		index, found := slice.linear_search(names, name)
		return u32(index), found
	}
	anchor, has_anchor := find_node(skeleton.names, sway.anchor)
	if has_anchor == false || sway.chains < 3 || sway.bones < 1 || sway.top <= sway.bottom {
		print("No sway bones: there is no", sway.anchor, "to hang them from, or the settings make no chains")
		return false
	}

	parts := make([dynamic]int, context.temp_allocator)
	for part, index in data.parts {
		node := part.mesh_node if len(part.skinned_vertices) > 0 else int(part.rigid_node.? or_else max(u32))
		if node < 0 || node >= len(skeleton.names) do continue
		if slice.contains(sway.meshes, skeleton.names[node]) do append(&parts, index)
	}
	if len(parts) == 0 {
		print("No sway bones: no mesh is on", sway.meshes)
		return false
	}

	shape := calculate_sway_shape(data^, parts[:], sway)
	first_node := u32(len(skeleton.rest))
	globals := calculate_skeleton_rest_globals(skeleton^, context.temp_allocator)
	add_sway_nodes(skeleton, sway, anchor, globals[anchor], shape.points)

	add_sway_springs(skeleton, sway, anchor, first_node, shape, globals)
	for index in parts do skin_part_to_sway(data, index, sway, first_node, shape)
	return true
}

@(private = "file")
calculate_sway_shape :: proc(data:Model_Data, parts:[]int, sway:Model_Sway) -> Sway_Shape {
	levels := sway.bones + 1
	points := make([][3]f32, sway.chains * levels, context.temp_allocator)
	reach := make([]f32, len(points), context.temp_allocator) // the radius, summed
	share := make([]f32, len(points), context.temp_allocator)
	holds := make([]map[u32]f32, len(points), context.temp_allocator)
	for &hold in holds do hold = make(map[u32]f32, context.temp_allocator)
	middle := calculate_sway_middle(data, parts, sway)

	all, all_share:f32
	for index in parts {
		part := data.parts[index]
		for vertex in 0 ..< get_part_vertex_count(part) {
			position := get_part_position(part, vertex)
			chain, next, across, along := calculate_sway_place(position, middle, sway)
			if along < -0.5 do continue
			out := linalg.length(position.xz - middle)
			for column, side in ([2]int{chain, next}) do for level in max(int(math.floor(along)), 0) ..= min(int(math.floor(along)) + 1, sway.bones) {
				aside, away := across if side == 0 else 1 - across, along - f32(level)
				near := aside * aside + away * away
				if near > 1 do continue
				weight := 1 / (near + 0.01) // the nearest have nearly all the say, or a point would be held as the middle of a wide patch is
				at := column * levels + level
				reach[at] += out * weight
				share[at] += weight
				if len(part.skinned_vertices) == 0 do continue
				joints := data.skeleton.skins[part.skin].joints
				for amount, slot in part.skinned_vertices[vertex].weights do if amount > 0 {
					holds[at][joints[part.joint_map[part.skinned_vertices[vertex].joints[slot]]]] += f32(amount) * weight
				}
			}
			all += out
			all_share += 1
		}
	}

	for chain in 0 ..< sway.chains {
		angle := f32(chain) / f32(sway.chains) * math.TAU
		last := all / max(all_share, 1) // where there is no mesh, as below its end, straight on down
		for level in 0 ..< levels do if share[chain * levels + level] > 0 {
			last = reach[chain * levels + level] / share[chain * levels + level]
			break
		}
		for level in 0 ..< levels {
			at := chain * levels + level
			if share[at] > 0 do last = reach[at] / share[at]
			height := math.lerp(sway.top, sway.bottom, f32(level) / f32(sway.bones))
			points[at] = {middle.x + math.sin(angle) * last, height, middle.y + math.cos(angle) * last}
		}
	}
	return {middle, points, holds}
}

/*The middle of the ring, x and z*/
@(private = "file")
calculate_sway_middle :: proc(data:Model_Data, parts:[]int, sway:Model_Sway) -> [2]f32 {
	lower, upper := [2]f32{max(f32), max(f32)}, [2]f32{-max(f32), -max(f32)}
	for index in parts do for vertex in 0 ..< get_part_vertex_count(data.parts[index]) {
		position := get_part_position(data.parts[index], vertex)
		if position.y > sway.top do continue
		lower, upper = linalg.min(lower, position.xz), linalg.max(upper, position.xz)
	}
	return (lower + upper) * 0.5 if lower.x <= upper.x else {}
}

/*Which two chains a point is between and how far across, and how many bones below the top it is (above it, less than 0)*/
@(private = "file")
calculate_sway_place :: proc(position:[3]f32, middle:[2]f32, sway:Model_Sway) -> (chain, next:int, across, along:f32) {
	turns := math.atan2(position.x - middle.x, position.z - middle.y) / math.TAU
	around := (turns - math.floor(turns)) * f32(sway.chains)
	chain = int(around) % sway.chains
	next = (chain + 1) % sway.chains
	across = around - math.floor(around)
	along = (sway.top - position.y) / (sway.top - sway.bottom) * f32(sway.bones)
	return
}

@(private = "file")
get_part_vertex_count :: proc(part:Model_Data_Part) -> int {
	return len(part.skinned_vertices) if len(part.skinned_vertices) > 0 else len(part.vertices)
}

@(private = "file")
get_part_position :: proc(part:Model_Data_Part, vertex:int) -> [3]f32 {
	return part.skinned_vertices[vertex].position if len(part.skinned_vertices) > 0 else part.vertices[vertex].position
}

/*The chains' nodes, on the end of the skeleton's. Each is unturned and at its true size in the model's space, whatever the anchor is*/
@(private = "file")
add_sway_nodes :: proc(skeleton:^Skeleton, sway:Model_Sway, anchor:u32, anchor_global:matrix[4, 4]f32, points:[][3]f32) {
	count, levels := len(skeleton.rest), sway.bones + 1
	parents := make([]i32, count + sway.chains * sway.bones)
	rest := make([]Transform, len(parents))
	names := make([]string, len(parents))
	copy(parents, skeleton.parents)
	copy(rest, skeleton.rest)
	copy(names, skeleton.names)

	scale := linalg.length(anchor_global[0].xyz)
	turn := linalg.quaternion_from_matrix3_f32(cast(matrix[3, 3]f32)(anchor_global * linalg.matrix4_scale([3]f32{1 / scale, 1 / scale, 1 / scale})))
	for chain in 0 ..< sway.chains do for bone in 0 ..< sway.bones {
		node := count + chain * sway.bones + bone
		at := points[chain * levels + bone]
		names[node] = fmt.aprintf("%s sway %d.%d", sway.meshes[0], chain, bone)
		if bone == 0 {
			parents[node] = i32(anchor)
			rest[node] = {(linalg.inverse(anchor_global) * [4]f32{at.x, at.y, at.z, 1}).xyz, linalg.quaternion_inverse(turn), 1 / scale}
		} else {
			parents[node] = i32(node - 1)
			rest[node] = create_transform(at - points[chain * levels + bone - 1])
		}
	}
	if len(skeleton.roles) > 0 {
		roles := make([]Humanoid_Bone, len(parents))
		copy(roles, skeleton.roles)
		delete(skeleton.roles)
		skeleton.roles = roles
	}
	delete(skeleton.parents)
	delete(skeleton.rest)
	delete(skeleton.names)
	delete(skeleton.order)
	skeleton.parents, skeleton.rest, skeleton.names = parents, rest, names
	skeleton.order = calculate_skeleton_order(parents)
}

/*`globals` are the skeleton's at rest, from before the chains were added*/
@(private = "file")
add_sway_springs :: proc(skeleton:^Skeleton, sway:Model_Sway, anchor, first_node:u32, shape:Sway_Shape, globals:[]matrix[4, 4]f32) {
	springs := take_as_dynamic(skeleton.springs.springs)
	joints := take_as_dynamic(skeleton.springs.joints)
	colliders := take_as_dynamic(skeleton.springs.colliders)

	levels := sway.bones + 1

	// Cloth is what more than the anchor holds. A row with nothing near it is held as the one above it is
	is_cloth := false
	for hold in shape.holds do if len(hold) > 0 do is_cloth = true
	guides := take_as_dynamic(skeleton.springs.guides)
	first_guide := u32(len(guides))
	if is_cloth do for point, index in shape.points {
		hold := shape.holds[index]
		for above := index; len(hold) == 0 && above % levels > 0; above -= 1 do hold = shape.holds[above - 1]
		append(&guides, calculate_sway_guide(hold, point, shape.middle, anchor, globals))
	}
	added := make([dynamic]u32)
	ends := make([dynamic][3][3]f32, context.temp_allocator) // of each collider, in the model's space, and its radius
	for collider in sway.colliders {
		from, has_from := slice.linear_search(skeleton.names[:len(globals)], collider.from)
		to, has_to := slice.linear_search(skeleton.names[:len(globals)], collider.to)
		if has_to == false do to = from
		if has_from == false || (has_to == false && collider.to != "") {
			print("A sway collider is left out: no node is called", collider.from if has_from == false else collider.to)
			continue
		}
		start, end := globals[from][3].xyz + collider.offset, globals[to][3].xyz + collider.offset
		to_node := linalg.inverse(globals[from])
		append(&added, u32(len(colliders)))
		append(&ends, [3][3]f32{start, end, {collider.radius, 0, 0}})
		append(&colliders, Model_Spring_Collider {
			node = u32(from),
			offset = (to_node * [4]f32{start.x, start.y, start.z, 1}).xyz,
			tail = (to_node * [4]f32{end.x, end.y, end.z, 1}).xyz,
			radius = collider.radius,
		})
	}

	for chain in 0 ..< sway.chains {
		for bone in 0 ..< sway.bones {
			at, end := shape.points[chain * levels + bone], shape.points[chain * levels + bone + 1]
			radius := sway.radius
			for collider in ends {
				line := collider[1] - collider[0]
				closest := collider[0]
				if square := linalg.dot(line, line); square > 0 do closest += line * clamp(linalg.dot(end - closest, line) / square, 0, 1)
				radius = min(radius, linalg.distance(end, closest) - collider[2].x)
			}
			append(&joints, Model_Spring_Joint {
				node = first_node + u32(chain * sway.bones + bone),
				spring = u32(len(springs)),
				tail = end - at,
				stiffness = sway.stiffness,
				gravity = {0, -sway.gravity, 0},
				drag = sway.drag,
				radius = radius,
				cloth = [2]u32{first_guide + u32(chain * levels + bone), first_guide + u32(chain * levels + bone + 1)} if is_cloth else nil,
			})
		}
		append(&springs, Model_Spring{center = -1, colliders = slice.clone(added[:])})
	}
	delete(added)
	skeleton.springs = {springs[:], joints[:], colliders[:], guides[:]}
}

/*Holds `point` as the mesh around it is held, by the four nodes with the most say; by the anchor where there is no mesh*/
@(private = "file")
calculate_sway_guide :: proc(hold:map[u32]f32, point:[3]f32, middle:[2]f32, anchor:u32, globals:[]matrix[4, 4]f32) -> (guide:Spring_Guide) {
	guide.point = point
	guide.out = linalg.normalize0([3]f32{point.x - middle.x, 0, point.z - middle.y})
	for node, weight in hold do for slot in 0 ..< 4 do if weight > guide.weights[slot] {
		for later := 3; later > slot; later -= 1 do guide.weights[later], guide.nodes[later] = guide.weights[later - 1], guide.nodes[later - 1]
		guide.weights[slot], guide.nodes[slot] = weight, node
		break
	}
	total:f32
	for weight in guide.weights do total += weight
	if total <= 0 do guide.weights[0], guide.nodes[0], total = 1, anchor, 1
	for &weight, slot in guide.weights {
		weight /= total
		if weight > 0 do guide.binds[slot] = linalg.inverse(globals[guide.nodes[slot]])
	}
	return
}

/*A list to add to in place of a slice, which it frees*/
@(private = "file")
take_as_dynamic :: proc(from:[]$T) -> [dynamic]T {
	defer delete(from)
	return slice.to_dynamic(from)
}

/*Moves one part's vertices below the top over to the chains. An unskinned part becomes a skinned one, held by the node it hung off*/
@(private = "file")
skin_part_to_sway :: proc(data:^Model_Data, index:int, sway:Model_Sway, first_node:u32, shape:Sway_Shape) {
	part := &data.parts[index]
	skeleton := &data.skeleton
	if len(part.skinned_vertices) == 0 {
		node := part.rigid_node.?
		part.skinned_vertices = make([]Skinned_Vertex, len(part.vertices))
		for vertex, at in part.vertices do part.skinned_vertices[at] = {lit = vertex, weights = {255, 0, 0, 0}}
		delete(part.vertices)
		part.vertices, part.rigid_node = nil, nil
		part.mesh_node = -1
		part.skin = len(skeleton.skins)
		part.joint_map = slice.clone([]u32{0})

		globals := calculate_skeleton_rest_globals(skeleton^, context.temp_allocator)
		skins := take_as_dynamic(skeleton.skins)
		append(&skins, Model_Skin{slice.clone([]u32{node}), slice.clone([]matrix[4, 4]f32{linalg.inverse(globals[node])})})
		skeleton.skins = skins[:]
	}

	// The skin's joints, then the part's own short list of them. Two parts of one skin share what the first added
	node_count := sway.chains * sway.bones
	first_slot := len(part.joint_map)
	if first_slot + node_count > 256 {
		print("No sway for a part: its own joints and the chains' are more than 256")
		return
	}
	skin := &skeleton.skins[part.skin]
	first_joint, already := slice.linear_search(skin.joints, first_node)
	if already == false {
		first_joint = len(skin.joints)
		joints := take_as_dynamic(skin.joints)
		binds := take_as_dynamic(skin.inverse_bind)
		for chain in 0 ..< sway.chains do for bone in 0 ..< sway.bones {
			append(&joints, first_node + u32(chain * sway.bones + bone))
			append(&binds, linalg.matrix4_translate(-shape.points[chain * (sway.bones + 1) + bone]))
		}
		skin.joints, skin.inverse_bind = joints[:], binds[:]
	}
	joint_map := take_as_dynamic(part.joint_map)
	for joint in 0 ..< node_count do append(&joint_map, u32(first_joint + joint))
	part.joint_map = joint_map[:]

	for &vertex in part.skinned_vertices do set_sway_weights(&vertex, sway, shape.middle, first_slot)
}

/*
	A vertex's share of each bone. It is wholly a bone's at the middle of it and half and half where two meet. In the first half bone it
	is still partly the file's own. Only four can be kept, so the least are dropped
*/
@(private = "file")
set_sway_weights :: proc(vertex:^Skinned_Vertex, sway:Model_Sway, middle:[2]f32, first_slot:int) {
	chain, next, across, along := calculate_sway_place(vertex.position, middle, sway)
	if along <= 0 do return

	Share :: struct {
		slot:int,
		weight:f32,
	}
	shares:[8]Share
	own := clamp(1 - along * 2, 0, 1) // the file's
	for weight, index in vertex.weights do shares[index] = {int(vertex.joints[index]), f32(weight) / 255 * own}

	from_middle := along - 0.5
	bone := clamp(int(math.floor(from_middle)), 0, sway.bones - 1)
	below := min(bone + 1, sway.bones - 1)
	down := clamp(from_middle - f32(bone), 0, 1)
	for column, side in ([2]int{chain, next}) {
		weight := (1 - own) * (1 - across if side == 0 else across)
		shares[4 + side * 2] = {first_slot + column * sway.bones + bone, weight * (1 - down)}
		shares[5 + side * 2] = {first_slot + column * sway.bones + below, weight * down}
	}

	slice.sort_by(shares[:], proc(a, b:Share) -> bool { return a.weight > b.weight })
	total := shares[0].weight + shares[1].weight + shares[2].weight + shares[3].weight
	left := 255
	for index := 3; index >= 0; index -= 1 {
		amount := int(math.round(shares[index].weight / total * 255)) if index > 0 else left // the biggest takes the rounding
		vertex.joints[index] = u8(shares[index].slot)
		vertex.weights[index] = u8(amount)
		left -= amount
	}
}

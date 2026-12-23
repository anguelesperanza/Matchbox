#+build windows, linux:android

package matchbox

/*
	VRM (PC)
	========
	What a `.vrm` character (VRoid Studio's export) says beyond an ordinary glTF one: which node plays which humanoid
	role, and, for VRM 0.0, that it faces the other way. Everything else in the file (blend shapes, spring bones, MToon
	materials, the licence in `meta`) is skipped.

	The two versions of VRM are told apart by the block in the file's `extensions`, never by the file's name, so a
	plain glTF pays one lookup. The vendored parser keeps those blocks as raw JSON, which is all this needs.

	**VRM 0.0 faces -Z and VRM 1.0 faces +Z**, glTF's own front. Measured on VRoid exports of both: from ankle to toe is -0.11
	along z in the 0.0 file and +0.11 in the 1.0 file. `main` says the reverse in its comments. So a 0.0 model is turned half way
	round as it is read, and every glTF character then faces +Z: draw it with calculate_facing_rotation(yaw, .POS_Z)
*/

import "core:encoding/json"
import "core:reflect"
import "core:strings"

import gltf "./gltf2"

@(private)
Vrm_Version :: enum {
	NONE,
	V0,
	V1,
}

/*
	Puts what a VRM file says onto the skeleton and clips read from it. `turned` is true for a VRM 0.0 file, whose nodes and
	clips now face +Z: the caller turns whatever else it read from the file. Does nothing for a file that is not a VRM
*/
@(private)
apply_vrm :: proc(file:^gltf.Data, skeleton:^Skeleton, animations:[]Model_Animation) -> (turned:bool) {
	version, block := get_vrm_block(file.extensions)
	if version == .NONE do return false

	skeleton.roles = create_vrm_roles(block, version, len(skeleton.rest))
	if version != .V0 do return false
	turn_skeleton_half_way(skeleton)
	turn_animations_half_way(animations)
	return true
}

/*The file's VRM block and its version. A file carrying both is read as 1.0, whose facing is glTF's*/
@(private)
get_vrm_block :: proc(extensions:gltf.Extensions) -> (version:Vrm_Version, block:json.Object) {
	object, is_object := extensions.(json.Object)
	if is_object == false do return .NONE, nil
	if v1, has_v1 := object["VRMC_vrm"].(json.Object); has_v1 do return .V1, v1
	if v0, has_v0 := object["VRM"].(json.Object); has_v0 do return .V0, v0
	return .NONE, nil
}

/*
	A role for every node, from the file's `humanoid.humanBones`; nil when it names none. The same data has two shapes: an array
	of `{"bone": "hips", "node": 5}` in 0.0, an object of `"hips": {"node": 5}` in 1.0. A node the file does not have is skipped
*/
@(private)
create_vrm_roles :: proc(block:json.Object, version:Vrm_Version, node_count:int) -> (roles:[]Humanoid_Bone) {
	humanoid, has_humanoid := block["humanoid"].(json.Object)
	if has_humanoid == false || node_count == 0 do return nil

	roles = make([]Humanoid_Bone, node_count)
	found := false
	set_role :: proc(roles:[]Humanoid_Bone, name:string, version:Vrm_Version, entry:json.Object, found:^bool) {
		node, has_node := entry["node"].(json.Float) // the parser reads every number as a float
		bone := get_vrm_bone(name, version)
		if has_node == false || bone == .NONE || node < 0 || int(node) >= len(roles) do return
		roles[int(node)] = bone
		found^ = true
	}

	#partial switch bones in humanoid["humanBones"] {
	case json.Array:
		for value in bones {
			entry, is_object := value.(json.Object)
			if is_object == false do continue
			if name, has_name := entry["bone"].(json.String); has_name do set_role(roles, name, version, entry, &found)
		}
	case json.Object:
		for name, value in bones {
			if entry, is_object := value.(json.Object); is_object do set_role(roles, name, version, entry, &found)
		}
	}
	if found == false {
		delete(roles)
		return nil
	}
	return roles
}

/*
	VRM's name for a role as Matchbox's: `leftUpperArm` is LEFT_UPPER_ARM, so the enum itself is the table. Only the thumb needs
	more. VRM 0.0 calls its base joint Proximal and its middle one Intermediate; 1.0 renamed them Metacarpal and
	Proximal, which are the enum's names. Read by spelling alone, a 0.0 thumb would come out one joint along
*/
@(private)
get_vrm_bone :: proc(name:string, version:Vrm_Version) -> Humanoid_Bone {
	if version == .V0 {
		switch name {
		case "leftThumbProximal": return .LEFT_THUMB_METACARPAL
		case "leftThumbIntermediate": return .LEFT_THUMB_PROXIMAL
		case "rightThumbProximal": return .RIGHT_THUMB_METACARPAL
		case "rightThumbIntermediate": return .RIGHT_THUMB_PROXIMAL
		}
	}
	bone, _ := reflect.enum_from_name(Humanoid_Bone, strings.to_screaming_snake_case(name, context.temp_allocator))
	return bone
}

/*
	The half turn about Y, done as a change of axes: x and z change sign in everything the file holds (positions, normals, each
	node's own transform, bind matrices, clips), as if the model had been authored facing the other way. Sign changes are exact.

	Turning only the scene's roots, which `main` does, looks simpler and does not turn a VRoid character: its meshes hang off roots
	of their own, a palette divides the mesh node's transform out (resolve_skeleton_pose), and the turn cancels. It would
	also miss render_model without an animator, which draws the vertices as they are, and any clip that drives a root
*/
@(private)
turn_model_data_half_way :: proc(data:^Model_Data) {
	for part in data.parts {
		for &vertex in part.vertices do turn_vertex_half_way(&vertex)
		for &vertex in part.skinned_vertices do turn_vertex_half_way(&vertex.lit)
	}
	low, high := data.bounds_min, data.bounds_max
	data.bounds_min = {-high.x, low.y, -high.z}
	data.bounds_max = {-low.x, high.y, -low.z}
}

@(private = "file")
turn_vertex_half_way :: proc(vertex:^Lit_Vertex) {
	vertex.position = calculate_half_turn(vertex.position)
	vertex.normal = calculate_half_turn(vertex.normal)
}

@(private)
turn_skeleton_half_way :: proc(skeleton:^Skeleton) {
	for &rest in skeleton.rest {
		rest.position = calculate_half_turn(rest.position)
		rest.rotation = calculate_half_turn(rest.rotation) // a scale is along the node's own axes, which keep their lines
	}
	for skin in skeleton.skins {
		for &bind in skin.inverse_bind {
			for row in 0 ..< 4 {
				for column in 0 ..< 4 {
					if (row == 0 || row == 2) != (column == 0 || column == 2) do bind[row, column] = -bind[row, column]
				}
			}
		}
	}
}

@(private)
turn_animations_half_way :: proc(animations:[]Model_Animation) {
	for clip in animations {
		for track in clip.tracks {
			if track.path == .TRANSLATION do for &vector in track.vectors do vector = calculate_half_turn(vector)
			for &quat in track.quats do quat = calculate_half_turn(quat)
		}
	}
}

@(private)
calculate_half_turn :: proc {
	calculate_half_turn_vector,
	calculate_half_turn_rotation,
}

@(private)
calculate_half_turn_vector :: proc(vector:[3]f32) -> [3]f32 {
	return {-vector.x, vector.y, -vector.z}
}

// The same rotation about the turned axis
@(private)
calculate_half_turn_rotation :: proc(rotation:quaternion128) -> quaternion128 {
	return quaternion(x = -imag(rotation), y = jmag(rotation), z = -kmag(rotation), w = real(rotation))
}

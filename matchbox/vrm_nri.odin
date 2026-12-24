#+build windows, linux:android

package matchbox

/*
	VRM (PC)
	========
	What a `.vrm` character (VRoid Studio's export) says beyond an ordinary glTF one: which node plays which humanoid
	role, how its hair and clothing sway, which morphs make a smile or a blink, how its surfaces take the light, and, for VRM 0.0,
	that it faces the other way. Everything else in the file (the licence in `meta`) is skipped.

	The two versions of VRM are told apart by the block in the file's `extensions`, never by the file's name, so a
	plain glTF pays one lookup. The vendored parser keeps those blocks as raw JSON, which is all this needs.

	**VRM 0.0 faces -Z and VRM 1.0 faces +Z**, glTF's own front. Measured on VRoid exports of both: from ankle to toe is -0.11
	along z in the 0.0 file and +0.11 in the 1.0 file. `main` says the reverse in its comments. So a 0.0 model is turned half way
	round as it is read, and every glTF character then faces +Z: draw it with calculate_facing_rotation(yaw, .POS_Z)
*/

import "core:encoding/json"
import "core:math"
import "core:math/linalg"
import "core:path/filepath"
import "core:reflect"
import "core:slice"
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
	if version == .V0 {
		turn_skeleton_half_way(skeleton)
		turn_animations_half_way(animations)
	}
	// After the turn, as where a bone's far end is comes from the nodes
	skeleton.springs = create_vrm_springs(file.extensions, version, skeleton^)
	return version == .V0
}

/*
	What a VRM Animation (`.vrma`) says of its own clip: which node is which bone, and which node's movement is which expression's weight.
	The bones are written as 1.0's are, and the file faces +Z and rests in a T-pose as a 1.0 character does, so nothing is turned.
	Its one clip is often unnamed (Blender's add-on never names it), and is then called after the file: "wave.vrma" is "wave".
	Does nothing for any other file. Its `lookAt` is not read
*/
@(private)
apply_vrm_animation :: proc(file:^gltf.Data, source:^Animation_Source, path:string) {
	extensions, _ := file.extensions.(json.Object)
	block, is_animation := extensions["VRMC_vrm_animation"].(json.Object)
	if is_animation == false do return

	if source.skeleton.roles == nil do source.skeleton.roles = create_vrm_roles(block, .V1, len(source.skeleton.rest))
	if len(source.animations) > 0 && source.animations[0].name == "" {
		delete(source.animations[0].name)
		source.animations[0].name = strings.clone(filepath.stem(path))
	}

	found := make([dynamic]Source_Expression)
	expressions, _ := block["expressions"].(json.Object)
	for group in ([]string{"preset", "custom"}) {
		entries, _ := expressions[group].(json.Object)
		for name, value in entries {
			entry, _ := value.(json.Object)
			node, has_node := get_json_node(entry, "node", len(file.nodes))
			if has_node == false do continue
			expression := Source_Expression{node = node, name = strings.clone(name)}
			if group == "preset" do expression.expression = get_vrm1_expression(name)
			append(&found, expression)
		}
	}
	source.expressions = found[:]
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
	A material's MToon settings, for a toon shader to draw it with (toon.odin); a material with none leaves part.toon nil. 1.0 keeps them on
	the glTF material as VRMC_materials_mtoon, its colours linear; 0.0 in a list of its own beside the materials, in their
	order, as the properties of the Unity shader it came from, its colours sRGB.

	0.0's shift and toony place the two ends of the edge another way, the shift with its sign the other way round. They are changed to
	1.0's by the sums UniVRM changes a file with, checked on one character exported both ways: 0.0's -0.8 and 0.9 are 1.0's 0.71 and 0.91
*/
@(private)
read_vrm_toon :: proc(file:^gltf.Data, material:int, part:^Model_Data_Part, data:^Model_Data, images:^map[gltf.Integer]int) {
	find_image :: proc(file:^gltf.Data, holder:json.Object, key:string, data:^Model_Data, images:^map[gltf.Integer]int) -> Maybe(int) {
		index, has_texture := get_json_node(holder, key, len(file.textures))
		return find_gltf_image(file, gltf.Integer(index), data, images) if has_texture else nil
	}
	encode :: proc(color:[3]f32) -> [3]f32 {
		return calculate_srgb_color({color.r, color.g, color.b, 1}).rgb
	}
	extensions, _ := file.materials[material].extensions.(json.Object)
	if source, has_source := extensions["VRMC_materials_mtoon"].(json.Object); has_source {
		shade, _ := source["shadeMultiplyTexture"].(json.Object)
		matcap, _ := source["matcapTexture"].(json.Object)
		width, _ := source["outlineWidthMultiplyTexture"].(json.Object)
		part.shade_image = find_image(file, shade, "index", data, images)
		part.matcap_image = find_image(file, matcap, "index", data, images)
		part.outline_image = find_image(file, width, "index", data, images)
		toon := Toon_Material {
			shade_color = encode(get_json_vector(source, "shadeColorFactor", {0, 0, 0})),
			shift = get_json_number(source, "shadingShiftFactor", 0),
			toony = get_json_number(source, "shadingToonyFactor", 0.9),
			evenness = get_json_number(source, "giEqualizationFactor", 0.9),
			rim = {
				color = encode(get_json_vector(source, "parametricRimColorFactor", {0, 0, 0})),
				power = get_json_number(source, "parametricRimFresnelPowerFactor", 5),
				lift = get_json_number(source, "parametricRimLiftFactor", 0),
				lighting = get_json_number(source, "rimLightingMixFactor", 1),
				matcap_color = encode(get_json_vector(source, "matcapFactor", {1, 1, 1})) if part.matcap_image != nil else {}, // no picture is black here, where no texture is white
			},
			outline = {
				width = get_json_number(source, "outlineWidthFactor", 0),
				color = encode(get_json_vector(source, "outlineColorFactor", {0, 0, 0})),
				lighting = get_json_number(source, "outlineLightingMixFactor", 1),
			},
		}
		mode, _ := source["outlineWidthMode"].(json.String)
		switch mode {
		case "worldCoordinates": toon.outline.mode = .WORLD
		case "screenCoordinates": toon.outline.mode = .SCREEN
		}
		part.toon = toon
		return
	}

	version, block := get_vrm_block(file.extensions)
	list := get_json_array(block, "materialProperties")
	if version != .V0 || material >= len(list) do return
	source, _ := list[material].(json.Object)
	if shader, _ := source["shader"].(json.String); shader != "VRM/MToon" do return
	numbers, _ := source["floatProperties"].(json.Object)
	colors, _ := source["vectorProperties"].(json.Object)
	textures, _ := source["textureProperties"].(json.Object)
	part.shade_image = find_image(file, textures, "_ShadeTexture", data, images)
	part.matcap_image = find_image(file, textures, "_SphereAdd", data, images)
	part.outline_image = find_image(file, textures, "_OutlineWidthTexture", data, images)
	low := get_json_number(numbers, "_ShadeShift", 0)
	high := math.lerp(f32(1), low, get_json_number(numbers, "_ShadeToony", 0.9))
	toon := Toon_Material {
		shade_color = get_json_vector(colors, "_ShadeColor", {0.97, 0.81, 0.86}),
		shift = clamp(-(high + low) / 2, -1, 1),
		toony = clamp((2 - (high - low)) / 2, 0, 1),
		evenness = clamp(1 - get_json_number(numbers, "_IndirectLightIntensity", 0.1), 0, 1),
		rim = {
			color = get_json_vector(colors, "_RimColor", {0, 0, 0}),
			power = get_json_number(numbers, "_RimFresnelPower", 1),
			lift = get_json_number(numbers, "_RimLift", 0),
			lighting = 1, // the file's _RimLightingMix is 0 here and still a 1 once it is made 1.0, whose rim does not shine in the dark
			matcap_color = {1, 1, 1} if part.matcap_image != nil else {},
		},
		outline = {
			color = get_json_vector(colors, "_OutlineColor", {0, 0, 0}),
			lighting = get_json_number(numbers, "_OutlineLightingMix", 1) if get_json_number(numbers, "_OutlineColorMode", 0) == 1 else 0, // mode 0 is "fixed colour", whatever the mix says
		},
	}
	// 0.0's width is in centimetres, or hundredths of half the picture's height
	width := get_json_number(numbers, "_OutlineWidth", 0) / 100
	switch get_json_number(numbers, "_OutlineWidthMode", 0) {
	case 1: toon.outline.mode, toon.outline.width = .WORLD, width
	case 2: toon.outline.mode, toon.outline.width = .SCREEN, width / 2
	}
	part.toon = toon
}

/*
	The file's expressions, by name order so they are the same on every load. 1.0 keeps presets and its author's own apart, names a morph by
	its node and weighs it 0 to 1; 0.0 has one list, names a morph by its mesh, whichever nodes wear that, and weighs it 0 to 100.

	0.0 has no preset for surprise, and VRoid writes one called "Surprised" as unknown, so that name is taken for the preset 1.0 has
*/
@(private)
create_vrm_expressions :: proc(file:^gltf.Data, morphs:[]Model_Morph) -> []Model_Expression {
	version, block := get_vrm_block(file.extensions)
	if version == .NONE || len(morphs) == 0 do return nil
	result := make([dynamic]Model_Expression)

	// The morph `target` places into the group of a node, if the group is that long
	find_morph :: proc(morphs:[]Model_Morph, node:u32, target:int) -> (morph:u32, found:bool) {
		for entry, index in morphs {
			if entry.node != i32(node) do continue
			at := index + target
			return u32(at), at < len(morphs) && morphs[at].node == i32(node)
		}
		return 0, false
	}

	#partial switch version {
	case .V1:
		expressions, _ := block["expressions"].(json.Object)
		for group in ([]string{"preset", "custom"}) {
			entries, _ := expressions[group].(json.Object)
			for name, value in entries {
				source, _ := value.(json.Object)
				entry := Model_Expression {
					name = strings.clone(name),
					override_blink = get_vrm_override(source, "overrideBlink"),
					override_look = get_vrm_override(source, "overrideLookAt"),
					override_mouth = get_vrm_override(source, "overrideMouth"),
				}
				entry.binary, _ = source["isBinary"].(json.Boolean)
				if group == "preset" do entry.expression = get_vrm1_expression(name)
				binds := make([dynamic]Expression_Bind)
				for bind_value in get_json_array(source, "morphTargetBinds") {
					bind, _ := bind_value.(json.Object)
					node, has_node := get_json_node(bind, "node", len(file.nodes))
					target, has_target := get_json_node(bind, "index", len(morphs))
					if has_node == false || has_target == false do continue
					if morph, found := find_morph(morphs, node, int(target)); found do append(&binds, Expression_Bind{morph, get_json_number(bind, "weight", 1)})
				}
				entry.binds = binds[:]
				append(&result, entry)
			}
		}

	case .V0:
		master, _ := block["blendShapeMaster"].(json.Object)
		for value in get_json_array(master, "blendShapeGroups") {
			source, _ := value.(json.Object)
			name, _ := source["name"].(json.String)
			preset, _ := source["presetName"].(json.String)
			entry := Model_Expression{name = strings.clone(string(name)), expression = get_vrm0_expression(string(preset), string(name))}
			entry.binary, _ = source["isBinary"].(json.Boolean)
			binds := make([dynamic]Expression_Bind)
			for bind_value in get_json_array(source, "binds") {
				bind, _ := bind_value.(json.Object)
				mesh, has_mesh := get_json_node(bind, "mesh", len(file.meshes))
				target, has_target := get_json_node(bind, "index", len(morphs))
				if has_mesh == false || has_target == false do continue
				for node, node_index in file.nodes {
					if worn, wears := node.mesh.?; wears == false || worn != mesh do continue
					if morph, found := find_morph(morphs, u32(node_index), int(target)); found do append(&binds, Expression_Bind{morph, get_json_number(bind, "weight", 100) / 100})
				}
			}
			entry.binds = binds[:]
			append(&result, entry)
		}
	}
	slice.sort_by(result[:], proc(a, b:Model_Expression) -> bool {return a.expression < b.expression || (a.expression == b.expression && a.name < b.name)})
	return result[:]
}

@(private = "file")
get_vrm_override :: proc(object:json.Object, key:string) -> Expression_Override {
	value, _ := object[key].(json.String)
	switch value {
	case "block": return .BLOCK
	case "blend": return .BLEND
	}
	return .NONE
}

// 1.0's names are the enum's own: `blinkLeft` is BLINK_LEFT
@(private = "file")
get_vrm1_expression :: proc(name:string) -> Expression {
	expression, _ := reflect.enum_from_name(Expression, strings.to_screaming_snake_case(name, context.temp_allocator))
	return expression
}

@(private = "file")
get_vrm0_expression :: proc(preset, name:string) -> Expression {
	switch strings.to_lower(preset, context.temp_allocator) {
	case "neutral": return .NEUTRAL
	case "joy": return .HAPPY
	case "angry": return .ANGRY
	case "sorrow": return .SAD
	case "fun": return .RELAXED
	case "a": return .AA
	case "i": return .IH
	case "u": return .OU
	case "e": return .EE
	case "o": return .OH
	case "blink": return .BLINK
	case "blink_l": return .BLINK_LEFT
	case "blink_r": return .BLINK_RIGHT
	case "lookup": return .LOOK_UP
	case "lookdown": return .LOOK_DOWN
	case "lookleft": return .LOOK_LEFT
	case "lookright": return .LOOK_RIGHT
	}
	return .SURPRISED if strings.equal_fold(name, "surprised") else .NONE
}

/*
	The file's springs. 1.0 lists every joint of a chain with its own settings; the last is only the end of the one before. 0.0 gives
	one set of settings for some root bones and everything under them, and a bone with nothing under it an end 7 cm further on, as
	UniVRM does. A joint listed twice keeps its first
*/
@(private)
create_vrm_springs :: proc(extensions:gltf.Extensions, version:Vrm_Version, skeleton:Skeleton) -> (result:Model_Springs) {
	node_count := len(skeleton.rest)
	if node_count == 0 do return
	object := extensions.(json.Object)

	springs := make([dynamic]Model_Spring)
	joints := make([dynamic]Model_Spring_Joint)
	colliders := make([dynamic]Model_Spring_Collider)
	groups := make([dynamic][]u32, context.temp_allocator) // collider group -> its colliders
	taken := make([]bool, node_count, context.temp_allocator)
	globals := make([]matrix[4, 4]f32, node_count, context.temp_allocator)
	calculate_pose_globals(skeleton, skeleton.rest, globals)

	#partial switch version {
	case .V1:
		block, _ := object["VRMC_springBone"].(json.Object)
		// A shape this does not know still takes its number, or the ones after it would answer to the wrong one
		for value in get_json_array(block, "colliders") {
			entry, _ := value.(json.Object)
			shape, _ := entry["shape"].(json.Object)
			collider := Model_Spring_Collider{radius = -1}
			if node, has_node := get_json_node(entry, "node", node_count); has_node {
				if sphere, is_sphere := shape["sphere"].(json.Object); is_sphere {
					offset := get_json_vector(sphere, "offset", {})
					collider = {node, offset, offset, get_json_number(sphere, "radius", 0)}
				} else if capsule, is_capsule := shape["capsule"].(json.Object); is_capsule {
					collider = {node, get_json_vector(capsule, "offset", {}), get_json_vector(capsule, "tail", {}), get_json_number(capsule, "radius", 0)}
				}
			}
			append(&colliders, collider)
		}
		for value in get_json_array(block, "colliderGroups") {
			group, _ := value.(json.Object)
			append(&groups, get_json_indices(group, "colliders", len(colliders)))
		}
		for value in get_json_array(block, "springs") {
			entry, _ := value.(json.Object)
			chain := get_json_array(entry, "joints")
			first := len(joints)
			for index in 0 ..< len(chain) - 1 {
				settings, _ := chain[index].(json.Object)
				after, _ := chain[index + 1].(json.Object)
				node, has_node := get_json_node(settings, "node", node_count)
				next, has_next := get_json_node(after, "node", node_count)
				if has_node == false || has_next == false || taken[node] do continue
				end := linalg.inverse(globals[node]) * globals[next][3]
				taken[node] = true
				append(&joints, Model_Spring_Joint {
					node = node,
					spring = u32(len(springs)),
					tail = end.xyz,
					stiffness = get_json_number(settings, "stiffness", 1),
					gravity = get_json_vector(settings, "gravityDir", {0, -1, 0}) * get_json_number(settings, "gravityPower", 0),
					drag = get_json_number(settings, "dragForce", 0.5),
					radius = get_json_number(settings, "hitRadius", 0),
				})
			}
			if len(joints) > first do append(&springs, create_vrm_spring(entry, groups[:], node_count))
		}

	case .V0:
		vrm, _ := object["VRM"].(json.Object)
		block, _ := vrm["secondaryAnimation"].(json.Object)
		for value in get_json_array(block, "colliderGroups") {
			entry, _ := value.(json.Object)
			first := len(colliders)
			if node, has_node := get_json_node(entry, "node", node_count); has_node {
				for ball_value in get_json_array(entry, "colliders") {
					ball, _ := ball_value.(json.Object)
					// 0.0 writes this one vector with z pointing the other way from the rest of the file, so the half turn leaves z as written
					offset := get_json_vector(ball, "offset", {})
					offset.x = -offset.x
					append(&colliders, Model_Spring_Collider{node, offset, offset, get_json_number(ball, "radius", 0)})
				}
			}
			group := make([]u32, len(colliders) - first, context.temp_allocator)
			for &collider, index in group do collider = u32(first + index)
			append(&groups, group)
		}
		for value in get_json_array(block, "boneGroups") {
			entry, _ := value.(json.Object)
			first := len(joints)
			settings := Model_Spring_Joint {
				spring = u32(len(springs)),
				stiffness = get_json_number(entry, "stiffiness", 1), // the specification's own spelling
				gravity = calculate_half_turn(get_json_vector(entry, "gravityDir", {0, -1, 0})) * get_json_number(entry, "gravityPower", 0),
				drag = get_json_number(entry, "dragForce", 0.5),
				radius = get_json_number(entry, "hitRadius", 0),
			}
			under := make([]bool, node_count, context.temp_allocator)
			for root in get_json_indices(entry, "bones", node_count) do under[root] = true
			for node in skeleton.order {
				if parent := skeleton.parents[node]; parent >= 0 && under[parent] do under[node] = true
				if under[node] == false || taken[node] do continue
				taken[node] = true
				settings.node = node
				settings.tail = linalg.normalize0(skeleton.rest[node].position) * 0.07
				for parent, child in skeleton.parents {
					if parent != i32(node) do continue
					settings.tail = skeleton.rest[child].position
					break
				}
				append(&joints, settings)
			}
			if len(joints) > first do append(&springs, create_vrm_spring(entry, groups[:], node_count))
		}
	}

	// A bone of no length has no direction to swing
	for index := len(joints) - 1; index >= 0; index -= 1 do if linalg.length(joints[index].tail) < 1e-5 do ordered_remove(&joints, index)
	return {springs = springs[:], joints = joints[:], colliders = colliders[:]}
}

@(private = "file")
create_vrm_spring :: proc(entry:json.Object, groups:[][]u32, node_count:int) -> Model_Spring {
	spring := Model_Spring{center = -1}
	if center, has_center := get_json_node(entry, "center", node_count); has_center do spring.center = i32(center)
	colliders := make([dynamic]u32)
	for group in get_json_indices(entry, "colliderGroups", len(groups)) do append(&colliders, ..groups[group])
	spring.colliders = colliders[:]
	return spring
}

@(private = "file")
get_json_array :: proc(object:json.Object, key:string) -> json.Array {
	array, _ := object[key].(json.Array)
	return array
}

@(private = "file")
get_json_number :: proc(object:json.Object, key:string, otherwise:f32) -> f32 {
	number, has_number := object[key].(json.Float)
	return f32(number) if has_number else otherwise
}

// A number naming one of `count` nodes. 0.0 writes -1 for none
@(private = "file")
get_json_node :: proc(object:json.Object, key:string, count:int) -> (node:u32, found:bool) {
	number, has_number := object[key].(json.Float)
	if has_number == false || number < 0 || int(number) >= count do return 0, false
	return u32(number), true
}

// 1.0 writes a vector as an array and 0.0 as an object of x, y and z
@(private = "file")
get_json_vector :: proc(object:json.Object, key:string, otherwise:[3]f32) -> (vector:[3]f32) {
	#partial switch value in object[key] {
	case json.Array:
		if len(value) < 3 do return otherwise
		for &axis, index in vector {
			number, _ := value[index].(json.Float)
			axis = f32(number)
		}
		return
	case json.Object:
		return {get_json_number(value, "x", 0), get_json_number(value, "y", 0), get_json_number(value, "z", 0)}
	}
	return otherwise
}

// The indices below `count` in an array of numbers. Temp-allocated
@(private = "file")
get_json_indices :: proc(object:json.Object, key:string, count:int) -> []u32 {
	indices := make([dynamic]u32, context.temp_allocator)
	for value in get_json_array(object, key) {
		if number, is_number := value.(json.Float); is_number && number >= 0 && int(number) < count do append(&indices, u32(number))
	}
	return indices[:]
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
		for shape in part.shapes {
			for &position in shape.positions do position = calculate_half_turn(position)
			for &normal in shape.normals do normal = calculate_half_turn(normal)
		}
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

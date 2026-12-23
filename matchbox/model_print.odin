package matchbox

/*
	Printing what a model has
	=========================
	Working tools rather than something to ship. A game cannot call get_node_index or play_animation until somebody has looked at
	what the file calls things, and no two exporters agree: run one of these once against a new model, write the names down, delete the call.

	Through `print`, so a handheld shows them where its prints go (the 3DS's bottom screen, the Vita's log file)
*/

import "core:fmt"

/*
	Prints every node of a model's skeleton: its index, which joint of which skin it is, its parent, its name and, from a VRM file,
	its humanoid role. The two index columns sit side by side on purpose: a node index is not a joint index (get_node_index), and
	seeing the gap beats finding it as a weapon welded to the wrong bone
*/
print_skeleton :: proc(model:Model) {
	for line in describe_skeleton(model) do print(line)
}

/*Prints a model's clips: index, name, length and how many tracks. Says so when there is no skeleton at all, which usually means a mesh exported without its armature*/
print_animations :: proc(model:Model) {
	for line in describe_animations(model) do print(line)
}

// The lines print_skeleton prints, apart from the printing so a test can read them. Temp-allocated
@(private)
describe_skeleton :: proc(model:Model) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	if is_model_skinned(model) == false {
		append(&lines, "model has no skeleton: nothing to attach to or animate")
		return lines[:]
	}
	skeleton := model.skeleton

	// Node to skin and joint, built once: a search per row is thousands of compares on a rig of many skins
	places := make([]string, len(skeleton.rest), context.temp_allocator)
	for &place in places do place = "-" // a mesh's node or an armature's root is in the hierarchy and is no joint
	for skin, skin_index in skeleton.skins {
		for node, joint in skin.joints {
			// A joint several skins share (VRoid's face, body and hair do) shows the first
			if int(node) < len(places) && places[node] == "-" do places[node] = fmt.tprintf("%d/%d", skin_index, joint)
		}
	}

	append(&lines, fmt.tprintf("model: %d nodes, %d skins, %d parts, %d clips", len(skeleton.rest), len(skeleton.skins), len(model.parts), len(model.animations)))
	append(&lines, "node  skin/joint  parent  name")
	for name, node in skeleton.names {
		// Numbers become strings first: Odin pads a number's width with zeros, not spaces
		index := fmt.tprintf("%d", node)
		parent := fmt.tprintf("%d", skeleton.parents[node]) if skeleton.parents[node] >= 0 else "-"
		shown := name if name != "" else "(unnamed: reach it by index)"
		role := ""
		if node < len(skeleton.roles) && skeleton.roles[node] != .NONE do role = fmt.tprintf("  %v", skeleton.roles[node])
		append(&lines, fmt.tprintf("%4s  %-10s  %6s  %s%s", index, places[node], parent, shown, role))
	}
	return lines[:]
}

@(private)
describe_animations :: proc(model:Model) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	if is_model_skinned(model) == false {
		append(&lines, "model has no skeleton: nothing here can be animated")
		// Clips with nothing skinned: the armature was exported and the weights were not
		if len(model.animations) > 0 do append(&lines, fmt.tprintf("  (it carries %d clips, with nothing skinned for them to move)", len(model.animations)))
		return lines[:]
	}
	if len(model.animations) == 0 {
		append(&lines, "no animations: the file has a skeleton but no clips to move it")
		return lines[:]
	}
	append(&lines, fmt.tprintf("%d animations:", len(model.animations)))
	for clip, index in model.animations {
		name := clip.name if clip.name != "" else "(unnamed: use play_animation_index)"
		append(&lines, fmt.tprintf("  [%d] %-32s %.2fs  %d tracks", index, name, clip.duration, len(clip.tracks)))
	}
	return lines[:]
}

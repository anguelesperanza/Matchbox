package matchbox

/*
	Morphs
	======
	Shapes a mesh can be blended towards, each by a weight: a smile, a blink, an open mouth. glTF calls them morph targets,
	Blender shape keys and VRM blend shapes.

		mb.set_morph_weight(&animator, model, "Fcl_ALL_Joy", 1)
		mb.update_animator(&animator, model, delta_time)
		mb.render_model(model, animator, transform)

	The shapes are the Model's and shared; the weights are each character's own, in its Animator, so two characters wearing one
	Model pull different faces. A model with morphs and no skeleton takes an Animator too.

	A weight a clip drives is the clip's while it plays. Every other one is what the game set, or the file's own to begin with,
	and that is also what a fade to or from the clip meets.

	The blend is done here on the CPU and not in the vertex shader. Most weights are 0 and a shape moves few of its vertices (a
	VRoid face's 57 shapes touch a fifth of what they could), so there is little to add up, and none at all while a face holds
	still; a shader would read all of it for every vertex on every frame, and every skinned shader would need the code. What is
	paid is a mesh of its own for each character whose face is not at the file's weights, made when it is first drawn.

	PC and Android for now: a .mbm carries no shapes, so on the 3DS and Vita a model has no morphs and nothing here has work
*/

/*One morph of a model: a name, the glTF node its mesh hangs off (-1 for none) and the weight the file starts it at*/
Model_Morph :: struct {
	name:string,
	node:i32,
	weight:f32,
}

/*What one morph does to one part at a weight of 1: only the vertices it moves, and by how much*/
Morph_Shape :: struct {
	morph:u32, // into Model.morphs
	vertices:[]u32,
	positions:[][3]f32,
	normals:[][3]f32,
}

/*
	A part's shapes and the geometry they are added to, kept on the CPU to blend from. Empty for a part nothing morphs. Either
	`vertices` or `skinned_vertices` is used, and either `indices` or `wide_indices`, as in Model_Data_Part
*/
Part_Morphs :: struct {
	shapes:[]Morph_Shape,
	vertices:[]Lit_Vertex,
	skinned_vertices:[]Skinned_Vertex,
	indices:[]u16,
	wide_indices:[]u32,
}

/*
	A clip's weights for the morphs of one node: `count` of them from `first`, all keyed together. A key holds `count` values, or
	under .CUBIC three runs of `count`: the in-tangents, the values, the out-tangents
*/
Morph_Track :: struct {
	first:u32,
	count:u32,
	interpolation:Animation_Interpolation,
	times:[]f32,
	values:[]f32,
}

/*One character's weights, each slice as long as Model.morphs unless it says otherwise, and the meshes blended with them. Part of Animation_Pose*/
Morph_Pose :: struct {
	weights:[]f32, // what is drawn: `settled` and `added`
	settled:[]f32, // from the clips, the layers and what the game set
	added:[]f32, // from the expressions (expression.odin)
	expressions:[]f32, // how far each of Model.expressions is on, which is as long as those are
	set:[]f32, // what the game set, which a morph has when no clip drives it
	from:[]f32, // those of the pose being faded out
	sample, first:[]f32, // room to work a layer out in
	driven:[]bool, // a clip had the say in the last update
	meshes:[]Morph_Mesh, // one per part of the model
}

/*A part's mesh as this character wears it. Made when it is first drawn away from the file's weights, so a still face costs nothing*/
Morph_Mesh :: struct {
	mesh:Mesh,
	made:bool,
	drawn:[]f32, // the weight each of the part's shapes had when `mesh` was last blended
}

/*
	The index of a morph by name, for set_morph_weight_index. Exact match; the first wins when several meshes have a morph of one
	name, as a face and its teeth may both have "Smile", which set_morph_weight sets together
*/
get_morph_index :: proc(model:Model, name:string) -> (index:int, found:bool) {
	for morph, i in model.morphs do if morph.name == name do return i, true
	return -1, false
}

/*The morphs' names in the order set_morph_weight_index numbers them. The slice is temp-allocated; the strings are the model's own*/
get_morph_names :: proc(model:Model, allocator := context.temp_allocator) -> []string {
	names := make([]string, len(model.morphs), allocator)
	for morph, i in model.morphs do names[i] = morph.name
	return names
}

/*
	How far every morph called `name` is blended in: 0 for not at all, 1 for the whole shape. Below 0 and above 1 are allowed and
	push past it. It stays until set again. False, with nothing changed, when the model has no such morph
*/
set_morph_weight :: proc(animator:^Animator, model:Model, name:string, weight:f32) -> bool {
	found := false
	for morph, index in model.morphs {
		if morph.name != name do continue
		found = true
		set_morph_weight_index(animator, index, weight)
	}
	if found == false do log_message(.Error, "model has no morph named %q", name)
	return found
}

/*The same for one morph by index*/
set_morph_weight_index :: proc(animator:^Animator, index:int, weight:f32) {
	morphs := animator.pose.morphs
	if index < 0 || index >= len(morphs.set) do return
	morphs.set[index] = weight
	// Seen at once, even with no update before the draw, but not over a clip that has already spoken this frame
	if morphs.driven[index] == false {
		morphs.settled[index] = weight
		morphs.weights[index] = weight + morphs.added[index]
	}
}

/*The weight a morph is drawn with: what was set, or what the clip says, and what any expression adds. 0 for an index out of range*/
get_morph_weight :: proc(animator:Animator, index:int) -> f32 {
	if index < 0 || index >= len(animator.pose.morphs.weights) do return 0
	return animator.pose.morphs.weights[index]
}

@(private)
create_morph_pose :: proc(model:Model) -> (pose:Morph_Pose) {
	count := len(model.morphs)
	if count == 0 do return
	pose = Morph_Pose {
		weights = make([]f32, count),
		settled = make([]f32, count),
		added = make([]f32, count),
		expressions = make([]f32, len(model.expressions)),
		set = make([]f32, count),
		from = make([]f32, count),
		sample = make([]f32, count),
		first = make([]f32, count),
		driven = make([]bool, count),
		meshes = make([]Morph_Mesh, len(model.parts)),
	}
	for morph, index in model.morphs do pose.weights[index], pose.settled[index], pose.set[index] = morph.weight, morph.weight, morph.weight
	for part, index in model.parts do pose.meshes[index].drawn = make([]f32, len(part.morphs.shapes))
	return
}

@(private)
destroy_morph_pose :: proc(pose:Morph_Pose) {
	for entry in pose.meshes {
		if entry.made do destroy_mesh(entry.mesh)
		delete(entry.drawn)
	}
	delete(pose.weights)
	delete(pose.settled)
	delete(pose.added)
	delete(pose.expressions)
	delete(pose.set)
	delete(pose.from)
	delete(pose.sample)
	delete(pose.first)
	delete(pose.driven)
	delete(pose.meshes)
}

/*What a model's morphs own, for destroy_model and destroy_model_data*/
@(private)
destroy_model_morphs :: proc(morphs:[]Model_Morph) {
	for morph in morphs do delete(morph.name)
	delete(morphs)
}

@(private)
destroy_morph_shapes :: proc(shapes:[]Morph_Shape) {
	for shape in shapes {
		delete(shape.vertices)
		delete(shape.positions)
		delete(shape.normals)
	}
	delete(shapes)
}

@(private)
destroy_part_morphs :: proc(morphs:Part_Morphs) {
	destroy_morph_shapes(morphs.shapes)
	delete(morphs.vertices)
	delete(morphs.skinned_vertices)
	delete(morphs.indices)
	delete(morphs.wide_indices)
}

/*One clip's weights at `time` into `into`, over what the game set, and `driven` marked for each the clip has a track for*/
@(private)
sample_morph_weights :: proc(model:Model, clip:int, time:f32, morphs:Morph_Pose, into:[]f32) {
	copy(into, morphs.set)
	if clip < 0 || clip >= len(model.animations) do return
	for track in model.animations[clip].morph_tracks {
		if int(track.first + track.count) > len(into) do continue
		sample_morph_track(track, time, into)
		for index in track.first ..< track.first + track.count do morphs.driven[index] = true
	}
}

@(private)
sample_morph_track :: proc(track:Morph_Track, time:f32, into:[]f32) {
	if len(track.times) == 0 do return
	key, blend := calculate_track_frame(track.times, time)
	next := min(key + 1, len(track.times) - 1)
	count := int(track.count)
	out := into[track.first:][:count]
	switch track.interpolation {
	case .STEP:
		copy(out, track.values[key * count:][:count])
	case .LINEAR:
		for &weight, index in out {
			a, b := track.values[key * count + index], track.values[next * count + index]
			weight = a + (b - a) * blend
		}
	case .CUBIC:
		span := track.times[next] - track.times[key]
		for &weight, index in out {
			at, to := key * count * 3 + index, next * count * 3 + index
			weight = calculate_hermite(track.values[at + count], track.values[at + count * 2], track.values[to + count], track.values[to], blend, span)
		}
	}
}

/*
	A layer's weights onto the settled ones. A morph the layer's clip has no track for is left to what is under it, rather than sent
	to rest as a joint is: a wave with no face in it should not wipe a smile. The mask is by node, so it is the mesh's node that lets
	a face through
*/
@(private)
update_morph_layer :: proc(model:Model, layer:Animation_Layer, morphs:Morph_Pose, strength:f32) {
	if len(morphs.weights) != len(model.morphs) || layer.clip < 0 || layer.clip >= len(model.animations) do return
	for track in model.animations[layer.clip].morph_tracks {
		if int(track.first + track.count) > len(morphs.weights) do continue
		sample_morph_track(track, layer.time, morphs.sample)
		if layer.mode == .ADDITIVE do sample_morph_track(track, 0, morphs.first)
		for index in track.first ..< track.first + track.count {
			node := model.morphs[index].node
			if node < 0 || int(node) >= len(layer.mask) do continue
			amount := strength * layer.mask[node]
			if amount <= 0 do continue
			switch layer.mode {
			case .REPLACE: morphs.settled[index] += (morphs.sample[index] - morphs.settled[index]) * amount
			case .ADDITIVE: morphs.settled[index] += (morphs.sample[index] - morphs.first[index]) * amount
			}
			morphs.driven[index] = true
		}
	}
}

/*Adds `shapes` to `vertices` by their weights; to none, for the one of a part's two arrays that is empty. Normals are left unnormalised: every lit shader normalises its own*/
@(private)
blend_morph_shapes :: proc(vertices:[]$V, shapes:[]Morph_Shape, weights:[]f32) {
	if len(vertices) == 0 do return
	for shape in shapes {
		weight := weights[shape.morph]
		if weight == 0 do continue
		for vertex, index in shape.vertices {
			vertices[vertex].position += shape.positions[index] * weight
			vertices[vertex].normal += shape.normals[index] * weight
		}
	}
}

/*
	The mesh to draw a part with: the model's own while every weight that touches it is the file's, and otherwise this character's,
	blended again only when a weight has changed since. Done at the draw, so a character nobody sees is never blended
*/
@(private)
get_morphed_mesh :: proc(model:Model, part_index:int, morphs:Morph_Pose) -> Mesh {
	part := model.parts[part_index]
	if len(part.morphs.shapes) == 0 || part_index >= len(morphs.meshes) do return part.mesh
	entry := &morphs.meshes[part_index]
	if len(entry.drawn) != len(part.morphs.shapes) do return part.mesh

	at_file, changed := true, entry.made == false
	for shape, index in part.morphs.shapes {
		weight := morphs.weights[shape.morph]
		if weight != model.morphs[shape.morph].weight do at_file = false
		if weight != entry.drawn[index] do changed = true
	}
	if at_file do return part.mesh
	if changed == false do return entry.mesh

	when NRI_TARGET {
		if len(part.morphs.skinned_vertices) > 0 {
			update_morph_mesh(entry, part, part.morphs.skinned_vertices, morphs.weights)
		} else {
			update_morph_mesh(entry, part, part.morphs.vertices, morphs.weights)
		}
		for shape, index in part.morphs.shapes do entry.drawn[index] = morphs.weights[shape.morph]
		return entry.mesh
	} else {
		return part.mesh
	}
}

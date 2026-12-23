#+build windows, linux:android

package matchbox

/*
	Morphs -- loading them from glTF (PC)
	=====================================
	A mesh's `targets`, the names exporters keep for them in `extras.targetNames`, the weights they start at, and the clips' weights
	tracks. What is made of them is morph.odin's.

	A morph belongs to a node and not to a mesh, as glTF's weights do: one head on two nodes is two faces. A shape is stored per part,
	after the part has been cut to the joint limit or split for flat normals, so its vertex numbers are the part's
*/

import "base:runtime"
import "core:encoding/json"
import "core:math/linalg"
import "core:strings"

import gltf "./gltf2"

/*Adds a mesh's morphs to the model for the node it hangs off, and returns the first one's index. None for a mesh without*/
@(private)
gather_gltf_morphs :: proc(file:^gltf.Data, mesh:gltf.Mesh, node:int, data:^Model_Data) -> (first:int) {
	first = len(data.morphs)
	count := 0
	for primitive in mesh.primitives do count = max(count, len(primitive.targets))
	if count == 0 do return

	names := get_gltf_target_names(mesh.extras)
	// UniVRM's 0.0 exporter and some others write them on the primitives too, or only there
	if len(names) == 0 do names = get_gltf_target_names(mesh.primitives[0].extras)
	weights := mesh.weights
	if node >= 0 && len(file.nodes[node].weights) > 0 do weights = file.nodes[node].weights

	for index in 0 ..< count {
		morph := Model_Morph{node = i32(node)}
		if index < len(names) {
			name, _ := names[index].(json.String)
			morph.name = strings.clone(string(name))
		}
		if index < len(weights) do morph.weight = f32(weights[index])
		append(&data.morphs, morph)
	}
	return
}

@(private = "file")
get_gltf_target_names :: proc(extras:gltf.Extras) -> json.Array {
	object, _ := extras.(json.Object)
	names, _ := object["targetNames"].(json.Array)
	return names
}

/*
	The shapes of one primitive, for the parts it became. `sources[i]` is the primitive's own vertex behind each vertex of
	`parts[i]`, nil when they are the same. `world` is what was baked into the vertices, so the shapes are turned by it too. With
	`flat` the primitive had no normals and was split a triangle at a time, so a shape's are worked out from the triangles it makes
*/
@(private)
gather_gltf_morph_shapes :: proc(file:^gltf.Data, primitive:gltf.Mesh_Primitive, world:matrix[4, 4]f32, first_morph:int, base_normals:[][3]f32, parts:[]Model_Data_Part, sources:[][]u32, flat:bool) {
	if len(primitive.targets) == 0 do return
	count := len(base_normals)
	normal_matrix := cast(matrix[3, 3]f32)linalg.matrix4_inverse_transpose_f32(world)
	turn := cast(matrix[3, 3]f32)world

	gathered := make([][dynamic]Morph_Shape, len(parts), context.temp_allocator)
	for &shapes in gathered do shapes = make([dynamic]Morph_Shape)
	for target, target_index in primitive.targets {
		// A target at a time: a VRoid face's 57, read once for each of its 7 primitives, would hold 38 MB together
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		positions := read_gltf_morph_vectors(file, target, "POSITION", count)
		normals := read_gltf_morph_vectors(file, target, "NORMAL", count)
		for &position in positions do position = turn * position
		for &normal, vertex in normals {
			// The base normal was made one unit long after the turn, so what is added to it is divided by the same length
			length := linalg.length(normal_matrix * base_normals[vertex])
			normal = normal_matrix * normal / (length if length > 0 else 1)
		}

		for part, part_index in parts {
			source := sources[part_index]
			vertex_count := max(len(part.vertices), len(part.skinned_vertices))
			moved := make([]([3]f32), vertex_count, context.temp_allocator)
			leaned := make([]([3]f32), vertex_count, context.temp_allocator)
			for vertex in 0 ..< vertex_count {
				from := int(source[vertex]) if source != nil else vertex
				moved[vertex], leaned[vertex] = positions[from], normals[from]
			}
			if flat {
				for corner := 0; corner + 2 < vertex_count; corner += 3 {
					a := part.vertices[corner].position + moved[corner]
					b := part.vertices[corner + 1].position + moved[corner + 1]
					c := part.vertices[corner + 2].position + moved[corner + 2]
					normal := linalg.normalize0(linalg.cross(b - a, c - a)) - part.vertices[corner].normal
					leaned[corner], leaned[corner + 1], leaned[corner + 2] = normal, normal, normal
				}
			}

			used := 0
			for vertex in 0 ..< vertex_count do if moved[vertex] != {} || leaned[vertex] != {} do used += 1
			if used == 0 do continue
			shape := Morph_Shape {
				morph = u32(first_morph + target_index),
				vertices = make([]u32, used),
				positions = make([][3]f32, used),
				normals = make([][3]f32, used),
			}
			at := 0
			for vertex in 0 ..< vertex_count {
				if moved[vertex] == {} && leaned[vertex] == {} do continue
				shape.vertices[at], shape.positions[at], shape.normals[at] = u32(vertex), moved[vertex], leaned[vertex]
				at += 1
			}
			append(&gathered[part_index], shape)
		}
	}
	for &part, index in parts do part.shapes = gathered[index][:]
}

// A target's positions or normals, zero where it has none or they cannot be read: it then moves nothing. Temp-allocated
@(private = "file")
read_gltf_morph_vectors :: proc(file:^gltf.Data, target:map[string]gltf.Integer, name:string, count:int) -> [][3]f32 {
	if index, present := target[name]; present {
		if values, ok := read_gltf_vec3(file, index); ok && len(values) >= count do return values[:count]
	}
	return make([][3]f32, count, context.temp_allocator)
}

/*One weights channel as a track, or false when the node has no morphs or the numbers do not fit them*/
@(private)
build_gltf_morph_track :: proc(file:^gltf.Data, node:gltf.Integer, sampler:gltf.Animation_Sampler, morphs:[]Model_Morph) -> (track:Morph_Track, ok:bool) {
	for morph, index in morphs {
		if morph.node != i32(node) do continue
		if track.count == 0 do track.first = u32(index)
		track.count += 1
	}
	if track.count == 0 do return

	switch sampler.interpolation {
	case .Linear: track.interpolation = .LINEAR
	case .Step: track.interpolation = .STEP
	case .Cubic_Spline: track.interpolation = .CUBIC
	}
	track.times, _ = read_gltf_scalars(file, sampler.input)
	track.values, _ = read_gltf_scalars(file, sampler.output)
	per_key := int(track.count) * (3 if track.interpolation == .CUBIC else 1)
	if len(track.times) == 0 || len(track.values) != len(track.times) * per_key {
		delete(track.times)
		delete(track.values)
		return {}, false
	}
	return track, true
}

#+build windows, linux:android

package matchbox

/*
	Model -- loading glTF (PC)
	==========================
	Reads a `.gltf` or `.glb` from the assets' `models/` folder and puts it on the GPU.

	Two halves:
	- `read_gltf_model` turns the file into `Model_Data`, plain CPU-side parts and encoded
	  images, with nothing on the GPU. It is public because the handhelds' build-time converter
	  reads glTF through it too, so the two can't disagree about what a file means.
	- `load_model` uploads that: one Mesh per part, one Texture per image.

	The parsing is the vendored `matchbox/gltf2`'s. What is here is everything after it,
	ported from main's model_load.odin without its GPU code and PBR materials (skins and
	animations are model_skin_load.odin's, and what a .vrm adds is vrm_nri.odin's):
	- The node hierarchy is flattened. Every node's transform is accumulated down the tree and
	  baked into its vertices, so the model is in the file's own space. Without that, a model
	  built from parts (a stove with its doors as separate nodes) arrives as a heap at the origin.
	- Accessors are read here rather than with the package's buffer helper, which asserts on a
	  `byteStride`, and Blockbench writes one even on tightly packed data. Reading by stride
	  also handles interleaved vertices.
	- Read: positions, normals, the first texture coordinates and vertex colours, indices, and a
	  material's base colour factor and texture, alpha mode and cutoff, double-sidedness, its
	  emissive factor (times KHR_materials_emissive_strength) and texture, and its normal texture and
	  scale. A primitive's TANGENT is not read: the lit shaders build the tangents per pixel (mbsc's
	  light_normal_map), so the mesh needs none.
	  Skipped rather than failed on: cameras, line and point primitives, and the other
	  material channels. Morph targets are morph_load_nri.odin's. A skinned primitive keeps its vertices in the mesh's own space (see
	  model_skin_load.odin) and is cut into parts of at most the target's joint limit
*/

import "core:encoding/endian"
import "core:encoding/json"
import "core:image"
import "core:image/jpeg"
import "core:image/png"
import "core:math/linalg"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

import gltf "./gltf2"

// The decoders register themselves with core:image when imported; nothing else names them
_ :: jpeg
_ :: png

/*
	A model from `filename` in the assets' `models/` folder (the target's own first, then the
	shared one, as for images). Stops with a message when the file is missing, isn't glTF, or
	has nothing to draw: a model that half-loaded would draw nothing with no sign why.
	`filter` is how its textures are sampled; .POINT suits the low-poly, pixel-textured models
	most handheld games use
*/
load_model :: proc(filename:string, filter:Filter_Mode = .POINT) -> (model:Model) {
	ok:bool
	model, ok = load_model_checked(filename, filter)
	if ok == false do panic("Failed to load model")
	return
}

/*
	The same as load_model, but reports a file that is missing, isn't glTF or has nothing to draw as
	`ok` = false (with the reason printed) instead of stopping. For a level that would rather draw a
	placeholder than not start. Nothing is allocated when `ok` is false
*/
load_model_checked :: proc(filename:string, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool) {
	path, found := find_asset(filename, .MODEL)
	if found == false {
		print("No such model file:", filename)
		return {}, false
	}
	defer delete(path)
	return load_model_from_path_checked(path, filter)
}

/*
	A model from the `.gltf` or `.glb` at `path`, a real file path used as given rather than looked up in `models/`: a level's
	model next to the level, or one the player picked. Stops with a message where load_model_from_path_checked is not ok
*/
load_model_from_path :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model) {
	ok:bool
	model, ok = load_model_from_path_checked(path, filter)
	if ok == false do panic("Failed to load model")
	return
}

/*load_model_from_path, but a file that is missing, isn't glTF or has nothing to draw is `ok` = false (the reason printed)*/
load_model_from_path_checked :: proc(path:string, filter:Filter_Mode = .POINT) -> (model:Model, ok:bool) {
	return load_model_from_path_with_sway(path, filter, nil)
}

/*`sway` as load_model_with_sway_checked has it (sway_bones_nri.odin)*/
@(private)
load_model_from_path_with_sway :: proc(path:string, filter:Filter_Mode, sway:[]Model_Sway) -> (model:Model, ok:bool) {
	data, read_ok := read_gltf_model(path, mbi.skin_settings.joint_limit)
	defer destroy_model_data_leftovers(data)
	if read_ok == false {
		print("Could not read model", path)
		return {}, false
	}
	for entry in sway do add_model_sway(&data, entry)

	// A normal map holds directions, not colours, so its texture is made linear; an image that is also some part's colour or
	// glow stays sRGB, which leaves its normals a little off rather than its colours wrong
	linear := make([]bool, len(data.images), context.temp_allocator)
	for part in data.parts do if normal, has_normal := part.normal_image.?; has_normal && normal >= 0 do linear[normal] = true
	// So is a toon outline's width
	for part in data.parts do if outline, has_outline := part.outline_image.?; has_outline && outline >= 0 do linear[outline] = true
	for part in data.parts {
		if part.image >= 0 do linear[part.image] = false
		if shade, has_shade := part.shade_image.?; has_shade && shade >= 0 do linear[shade] = false
		if matcap, has_matcap := part.matcap_image.?; has_matcap && matcap >= 0 do linear[matcap] = false
		if emissive, has_emissive := part.emissive_image.?; has_emissive && emissive >= 0 do linear[emissive] = false
	}
	textures := make([]Texture, len(data.images))
	for encoded, index in data.images {
		decoded, err := image.load_from_bytes(encoded, options = {.alpha_add_if_missing})
		if err == nil && decoded.depth == 16 && decoded.channels == 4 {
			// A 16-bit PNG (Blender and some exporters write them): the top byte of each channel is the 8-bit value
			pixels := mem.slice_data_cast([]u16, decoded.pixels[:])
			narrow := make([]u8, len(pixels))
			defer delete(narrow)
			for value, byte_index in pixels do narrow[byte_index] = u8(value >> 8)
			textures[index] = create_texture_from_pixels(raw_data(narrow), i32(decoded.width), i32(decoded.height), filter, mipmaps = true, linear = linear[index])
			image.destroy(decoded)
			continue
		}
		if err != nil || decoded.depth != 8 || decoded.channels != 4 {
			// The geometry is still worth having: the part draws in its colour alone
			print("A texture in", path, "could not be decoded:", err)
			if decoded != nil do image.destroy(decoded)
			continue
		}
		// A model's texture is seen at every distance, so it has its smaller sizes
		textures[index] = create_texture_from_pixels(raw_data(decoded.pixels), i32(decoded.width), i32(decoded.height), filter, mipmaps = true, linear = linear[index])
		image.destroy(decoded)
	}
	return create_model_from_data(data, textures), true
}

/*
	Reads a `.gltf` or `.glb` at `path` (a real path, not an asset name) into Model_Data. `ok` is
	false, with a printed reason, when the file can't be read, isn't glTF, or has nothing to
	draw. A VRM 0.0 model is turned to face +Z, as every other glTF character does. Free the result with destroy_model_data. `joint_limit` is the most joints one skinned part may use,
	a target's (mbi.skin_settings); the handhelds' build passes the console's, so the file it writes is cut
	for it. 0 means no cut beyond 256, the most an 8-bit joint can name
*/
read_gltf_model :: proc(path:string, joint_limit:int = 0) -> (data:Model_Data, ok:bool) {
	joint_limit := joint_limit if joint_limit > 0 else 256
	bytes, read_error := os.read_entire_file(path, context.allocator)
	if read_error != nil {
		print("No such model file:", path)
		return
	}
	defer delete(bytes)

	// A .vrm is a GLB too; the extension says which container to unpack
	extension := filepath.ext(path)
	is_glb := strings.equal_fold(extension, ".glb") || strings.equal_fold(extension, ".vrm")

	// Borrowed, not owned: filepath.dir returns a slice of `path`, so it must not be deleted
	directory := filepath.dir(path)

	file, parse_error := gltf.parse(bytes, {is_glb = is_glb, gltf_dir = directory})
	if parse_error != nil {
		print("Not a glTF file:", path, parse_error)
		return
	}
	defer gltf.unload(file)

	data.bounds_min = {max(f32), max(f32), max(f32)}
	data.bounds_max = {-max(f32), -max(f32), -max(f32)}
	images := make(map[gltf.Integer]int, context.temp_allocator) // glTF image -> index in data.images

	// The default scene, or the first; a file with no scene at all, which is legal, has every
	// mesh at the origin
	scene := file.scene.? or_else 0
	if len(file.scenes) > 0 && int(scene) < len(file.scenes) {
		for root in file.scenes[scene].nodes do gather_gltf_node(file, root, linalg.MATRIX4F32_IDENTITY, &data, &images, joint_limit)
	} else {
		for _, mesh in file.meshes do gather_gltf_mesh(file, gltf.Integer(mesh), linalg.MATRIX4F32_IDENTITY, &data, &images, joint_limit)
	}
	data.skeleton = build_gltf_skeleton(file)
	data.animations = build_gltf_animations(file, data.morphs[:])
	turned := apply_vrm(file, &data.skeleton, data.animations)
	data.expressions = create_vrm_expressions(file, data.morphs[:])

	if len(data.parts) == 0 {
		print("Nothing to draw in", path, "(no triangle primitives)")
		destroy_model_data(data)
		return {}, false
	}
	if turned do turn_model_data_half_way(&data)
	return data, true
}

/*
	One node and everything under it. A glTF node carries a matrix or a translation, rotation
	and scale, never both, and the parser defaults the absent one to the identity, so
	multiplying both in is right either way
*/
@(private)
gather_gltf_node :: proc(file:^gltf.Data, index:gltf.Integer, parent:matrix[4, 4]f32, data:^Model_Data, images:^map[gltf.Integer]int, joint_limit:int) {
	if int(index) >= len(file.nodes) do return
	node := file.nodes[index]
	world := parent * node.mat * calculate_model_matrix(node.translation, node.rotation, node.scale)
	if mesh, has_mesh := node.mesh.?; has_mesh {
		// A skinned mesh ignores its node's transform (glTF), so it is read in its own space, not baked into the model's
		skin, is_skinned := node.skin.?
		if is_skinned && int(skin) < len(file.skins) {
			gather_gltf_mesh(file, mesh, linalg.MATRIX4F32_IDENTITY, data, images, joint_limit, int(skin), int(index), int(index))
		} else {
			gather_gltf_mesh(file, mesh, world, data, images, joint_limit, node_index = int(index))
		}
	}
	for child in node.children do gather_gltf_node(file, child, world, data, images, joint_limit)
}

/*One mesh's triangle primitives, each becoming a part with `world` baked into its vertices*/
@(private)
gather_gltf_mesh :: proc(file:^gltf.Data, index:gltf.Integer, world:matrix[4, 4]f32, data:^Model_Data, images:^map[gltf.Integer]int, joint_limit:int, skin:int = -1, mesh_node:int = -1, node_index:int = -1) {
	if int(index) >= len(file.meshes) do return

	// Normals are directions: no translation, and under an uneven scale the inverse transpose,
	// or they shear
	normal_matrix := linalg.matrix4_inverse_transpose_f32(world)

	first_morph := gather_gltf_morphs(file, file.meshes[index], node_index, data)

	for primitive in file.meshes[index].primitives {
		if primitive.mode != .Triangles do continue

		position_accessor, has_position := primitive.attributes["POSITION"]
		if has_position == false do continue
		positions, positions_ok := read_gltf_vec3(file, position_accessor)
		if positions_ok == false do continue
		count := len(positions)

		_, has_normals := primitive.attributes["NORMAL"]
		normals := read_gltf_vec3_optional(file, primitive.attributes, "NORMAL", count)
		uvs := read_gltf_vec2_optional(file, primitive.attributes, "TEXCOORD_0", count)
		colors := read_gltf_color_optional(file, primitive.attributes, "COLOR_0", count)

		part:Model_Data_Part
		part.vertices = make([]Lit_Vertex, count)
		for i in 0 ..< count {
			// Baked now: a node transform is the file's own arrangement, not where the game puts
			// the model, so folding it in leaves a part one buffer and one draw
			position := world * [4]f32{positions[i].x, positions[i].y, positions[i].z, 1}
			normal := normal_matrix * [4]f32{normals[i].x, normals[i].y, normals[i].z, 0}
			part.vertices[i] = Lit_Vertex {
				vertex = {position = position.xyz, uv = uvs[i], color = colors[i]},
				normal = linalg.normalize0(normal.xyz),
			}
			data.bounds_min = linalg.min(data.bounds_min, position.xyz)
			data.bounds_max = linalg.max(data.bounds_max, position.xyz)
		}

		indices, indices_ok := read_gltf_indices(file, primitive, count)
		if indices_ok == false {
			delete(part.vertices)
			continue
		}

		if skin >= 0 {
			first_part := len(data.parts)
			sources := make([dynamic][]u32, context.temp_allocator)
			if gather_gltf_skinned_primitive(file, primitive, &part, indices, skin, mesh_node, count, joint_limit, data, images, &sources) {
				gather_gltf_morph_shapes(file, primitive, world, first_morph, normals, data.parts[first_part:], sources[:], false)
				continue
			}
			// Nothing to skin it with: drawn as an ordinary part, in the mesh's own space
		}
		source:[]u32
		if has_normals == false {
			source = slice.clone(indices, context.temp_allocator) // each corner is about to become a vertex
			split_gltf_flat_normals(&part.vertices, indices)
		}
		set_gltf_part_indices(&part, indices, len(part.vertices))
		read_gltf_material(file, primitive.material, &part, data, images)
		if skin < 0 && node_index >= 0 do part.rigid_node = u32(node_index)
		append(&data.parts, part)
		gather_gltf_morph_shapes(file, primitive, world, first_morph, normals, data.parts[len(data.parts) - 1:], {source}, has_normals == false)
	}
}

/*
	glTF says a primitive with no normals is lit flat: every triangle its own face's normal.
	A vertex shared by two triangles can hold only one normal, so each corner becomes a vertex
	of its own (three per triangle) and the indices count straight up. The positions are
	already in the model's space, so the face normal is too. Past 65536 corners the part takes
	u32 indices (set_gltf_part_indices), which only the PC draws
*/
@(private)
split_gltf_flat_normals :: proc(vertices:^[]Lit_Vertex, indices:[]u32) {
	split := make([]Lit_Vertex, len(indices))
	for i := 0; i + 2 < len(indices); i += 3 {
		a := vertices[indices[i]]
		b := vertices[indices[i + 1]]
		c := vertices[indices[i + 2]]
		normal := linalg.normalize0(linalg.cross(b.position - a.position, c.position - a.position))
		a.normal, b.normal, c.normal = normal, normal, normal
		split[i], split[i + 1], split[i + 2] = a, b, c
	}
	for &index, i in indices do index = u32(i)
	delete(vertices^)
	vertices^ = split
}

/*
	Gives a part its indices, which it then owns: u16 when its vertices fit them, as every handheld draws and half the memory,
	and u32 past 65536, which the PC draws and a .mbm leaves out. Takes `indices` either way, freeing it when narrowed
*/
@(private)
set_gltf_part_indices :: proc(part:^Model_Data_Part, indices:[]u32, vertex_count:int) {
	if vertex_count > 65536 {
		part.wide_indices = indices
		return
	}
	part.indices = make([]u16, len(indices))
	for index, at in indices do part.indices[at] = u16(index)
	delete(indices)
}

/*
	A primitive's base colour, texture, alpha mode, sidedness and highlight. A primitive with no
	material is opaque white, single-sided, untextured, with the engine's default highlight
	(mbi.model_settings): glTF's own default material is fully rough and fully metallic, which
	would give no highlight at all to a model that never chose one
*/
@(private)
read_gltf_material :: proc(file:^gltf.Data, material:Maybe(gltf.Integer), part:^Model_Data_Part, data:^Model_Data, images:^map[gltf.Integer]int) {
	part.color = {1, 1, 1, 1}
	part.image = -1
	part.material = mbi.model_settings.default_material
	material_index, has_material := material.?
	if has_material == false || int(material_index) >= len(file.materials) do return
	source := file.materials[material_index]
	// A material without the block has glTF's defaults for it, roughness and metallic 1
	part.material = calculate_material_from_roughness(1, 1)
	read_vrm_toon(file, int(material_index), part, data, images)

	if source.double_sided do part.cull = .NONE
	read_gltf_emissive(file, source, part, data, images)
	if normal, has_normal := source.normal_texture.?; has_normal {
		part.normal_image = find_gltf_image(file, normal.index, data, images)
		part.normal_wrap = get_gltf_wrap(file, normal.index)
		part.normal_scale = f32(normal.scale)
	}
	switch source.alpha_mode {
	case .Opaque:
	case .Mask, .Alpha_Cutoff: // the vendored package's two names for glTF's MASK
		part.alpha_cutoff = f32(source.alpha_cutoff)
	case .Blend:
		part.blend = .ALPHA
	}

	pbr, has_pbr := source.metallic_roughness.?
	if has_pbr == false do return
	part.color = pbr.base_color_factor
	emissive := part.material.emissive
	part.material = calculate_material_from_roughness(f32(pbr.roughness_factor), f32(pbr.metallic_factor))
	part.material.emissive = emissive
	texture, has_texture := pbr.base_color_texture.?
	if has_texture {
		part.image = find_gltf_image(file, texture.index, data, images)
		part.wrap = get_gltf_wrap(file, texture.index)
	}
}

/*
	A glTF material's glow: emissiveFactor times KHR_materials_emissive_strength's emissiveStrength (the extension lets a
	factor go past 1, which the core format caps), encoded to sRGB like every API colour, and its emissiveTexture
*/
@(private = "file")
read_gltf_emissive :: proc(file:^gltf.Data, source:gltf.Material, part:^Model_Data_Part, data:^Model_Data, images:^map[gltf.Integer]int) {
	factor := [3]f32{f32(source.emissive_factor[0]), f32(source.emissive_factor[1]), f32(source.emissive_factor[2])}
	strength:f32 = 1
	if extensions, is_object := source.extensions.(json.Object); is_object {
		if extension, has_extension := extensions["KHR_materials_emissive_strength"].(json.Object); has_extension {
			if value, has_value := extension["emissiveStrength"].(json.Float); has_value do strength = f32(value)
		}
	}
	light := factor * strength
	encoded := calculate_srgb_color({light.r, light.g, light.b, 1})
	part.material.emissive = encoded.rgb
	if texture, has_texture := source.emissive_texture.?; has_texture {
		part.emissive_image = find_gltf_image(file, texture.index, data, images)
		part.emissive_wrap = get_gltf_wrap(file, texture.index)
	}
}

/*
	How a glTF texture's sampler wraps. glTF repeats unless told otherwise, a texture with no sampler included. Matchbox
	has one wrap for both directions, so it clamps only when both do, and a mirrored repeat repeats unmirrored
*/
@(private = "file")
get_gltf_wrap :: proc(file:^gltf.Data, texture:gltf.Integer) -> Wrap_Mode {
	if int(texture) >= len(file.textures) do return .REPEAT
	sampler, has_sampler := file.textures[texture].sampler.?
	if has_sampler == false || int(sampler) >= len(file.samplers) do return .REPEAT
	settings := file.samplers[sampler]
	if settings.wrapS == .Clamp_To_Edge && settings.wrapT == .Clamp_To_Edge do return .CLAMP
	return .REPEAT
}

/*
	A PNG without the bytes after its end; anything else as it came. three.js's exporter counts the padding after an image as part of it, and
	Odin's PNG reader refuses a byte past the IEND chunk since December 2026, so those parts drew white. The chunks are walked, each by its own
	length: trimming zeros, or searching for "IEND", could cut into the picture. A PNG with no whole IEND is left for the decoder to refuse
*/
@(private)
trim_png :: proc(encoded:[]u8) -> []u8 {
	if strings.has_prefix(string(encoded), "\x89PNG\r\n\x1a\n") == false do return encoded
	start := 8
	for start + 12 <= len(encoded) { // a chunk is its length, its name, its data and a checksum: 12 bytes besides the data
		length, _ := endian.get_u32(encoded[start:], .Big)
		end := start + 12 + int(length)
		if end > len(encoded) do break
		if string(encoded[start + 4:][:4]) == "IEND" do return encoded[:end]
		start = end
	}
	return encoded
}

/*
	The image a glTF texture shows, added to data.images the first time it is named, so parts
	sharing a texture share the copy. -1 when the image can't be found as bytes
*/
@(private)
find_gltf_image :: proc(file:^gltf.Data, texture:gltf.Integer, data:^Model_Data, images:^map[gltf.Integer]int) -> int {
	if int(texture) >= len(file.textures) do return -1
	source, has_source := file.textures[texture].source.?
	if has_source == false || int(source) >= len(file.images) do return -1
	if existing, found := images[source]; found do return existing

	// A .gltf keeps an image as a URI (the parser has turned a base64 or a file beside it into
	// bytes); a .glb as a buffer view into its binary chunk. Exactly one is used
	encoded, is_bytes := file.images[source].uri.([]byte)
	if is_bytes == false do encoded, is_bytes = read_gltf_image_view(file, source)
	if is_bytes == false {
		print("A model texture could not be found; that part draws untextured")
		return -1
	}

	encoded = trim_png(encoded)
	index := len(data.images)
	append(&data.images, make([]u8, len(encoded)))
	copy(data.images[index], encoded)
	images[source] = index
	return index
}

@(private)
read_gltf_image_view :: proc(file:^gltf.Data, source:gltf.Integer) -> (bytes:[]byte, ok:bool) {
	view_index := file.images[source].buffer_view.? or_return
	if int(view_index) >= len(file.buffer_views) do return nil, false
	view := file.buffer_views[view_index]
	if int(view.buffer) >= len(file.buffers) do return nil, false
	buffer := file.buffers[view.buffer].uri.([]byte) or_return
	start := int(view.byte_offset)
	end := start + int(view.byte_length)
	if end > len(buffer) do return nil, false
	return buffer[start:end], true
}

/*
	Where one accessor's elements start, how far apart they are, and how many. A buffer view's
	`byteStride`, when given, is the step between elements; otherwise the element's own size.

	A sparse accessor (a few elements written over a base, or over zeros: how Blender stores a shape key that moves little) comes back as
	a filled-in copy in the temp allocator, so no caller has to know
*/
@(private)
read_gltf_accessor :: proc(file:^gltf.Data, index:gltf.Integer) -> (bytes:[]byte, stride, count:int, ok:bool) {
	if int(index) >= len(file.accessors) do return
	accessor := file.accessors[index]
	element := calculate_gltf_component_size(accessor.component_type) * calculate_gltf_component_count(accessor.type)
	count = int(accessor.count)
	view_index, has_view := accessor.buffer_view.?
	sparse, is_sparse := accessor.sparse.?
	if has_view do bytes, stride = read_gltf_buffer_view(file, view_index, int(accessor.byte_offset), element, count) or_return
	if is_sparse == false do return bytes, stride, count, has_view

	index_size := calculate_gltf_component_size(sparse.indices.component_type)
	places, place_stride := read_gltf_buffer_view(file, sparse.indices.buffer_view, int(sparse.indices.byte_offset), index_size, int(sparse.count)) or_return
	values, value_stride := read_gltf_buffer_view(file, sparse.values.buffer_view, int(sparse.values.byte_offset), element, int(sparse.count)) or_return
	filled := make([]byte, count * element, context.temp_allocator)
	if has_view do for i in 0 ..< count do copy(filled[i * element:][:element], bytes[i * stride:])
	for i in 0 ..< int(sparse.count) {
		at := &places[i * place_stride]
		place:int
		#partial switch sparse.indices.component_type {
		case .Unsigned_Byte: place = int(at^)
		case .Unsigned_Short: place = int((cast(^u16)at)^)
		case .Unsigned_Int: place = int((cast(^u32)at)^)
		case: return nil, 0, 0, false
		}
		if place >= count do return nil, 0, 0, false
		copy(filled[place * element:][:element], values[i * value_stride:])
	}
	return filled, element, count, true
}

// `count` elements of a buffer view from `offset` into it, checked to lie inside the buffer
@(private = "file")
read_gltf_buffer_view :: proc(file:^gltf.Data, index:gltf.Integer, offset, element, count:int) -> (bytes:[]byte, stride:int, ok:bool) {
	if int(index) >= len(file.buffer_views) do return
	view := file.buffer_views[index]
	if int(view.buffer) >= len(file.buffers) do return
	buffer := file.buffers[view.buffer].uri.([]byte) or_return
	stride = int(view.byte_stride.? or_else gltf.Integer(element))
	start := offset + int(view.byte_offset)
	if count == 0 || start + (count - 1) * stride + element > len(buffer) do return nil, 0, false
	return buffer[start:], stride, true
}

@(private)
calculate_gltf_component_size :: proc(type:gltf.Component_Type) -> int {
	switch type {
	case .Byte, .Unsigned_Byte: return 1
	case .Short, .Unsigned_Short: return 2
	case .Unsigned_Int, .Float: return 4
	}
	return 0
}

@(private)
calculate_gltf_component_count :: proc(type:gltf.Accessor_Type) -> int {
	switch type {
	case .Scalar: return 1
	case .Vector2: return 2
	case .Vector3: return 3
	case .Vector4: return 4
	case .Matrix2: return 4
	case .Matrix3: return 9
	case .Matrix4: return 16
	}
	return 0
}

/*Three floats per element: what glTF requires of positions and normals. Temp-allocated*/
@(private)
read_gltf_vec3 :: proc(file:^gltf.Data, index:gltf.Integer) -> (values:[][3]f32, ok:bool) {
	bytes, stride, count := read_gltf_accessor(file, index) or_return
	if file.accessors[index].component_type != .Float do return nil, false
	values = make([][3]f32, count, context.temp_allocator)
	for i in 0 ..< count do values[i] = (cast(^[3]f32)&bytes[i * stride])^
	return values, true
}

/*A NORMAL that isn't there is legal, and gather_gltf_mesh lights it flat; up is filled in meanwhile, and stays only for one that can't be read*/
@(private)
read_gltf_vec3_optional :: proc(file:^gltf.Data, attributes:map[string]gltf.Integer, name:string, count:int) -> [][3]f32 {
	if index, present := attributes[name]; present {
		if values, ok := read_gltf_vec3(file, index); ok && len(values) >= count do return values
	}
	values := make([][3]f32, count, context.temp_allocator)
	for &value in values do value = {0, 1, 0}
	return values
}

/*
	Texture coordinates: floats, or bytes or shorts spread over the whole range of their type.
	glTF's are 0 at the image's top, as Matchbox's are, so they go in unchanged. All zero when
	absent: the part's colour alone shows
*/
@(private)
read_gltf_vec2_optional :: proc(file:^gltf.Data, attributes:map[string]gltf.Integer, name:string, count:int) -> [][2]f32 {
	values := make([][2]f32, count, context.temp_allocator)
	index, present := attributes[name]
	if present == false do return values
	bytes, stride, available, ok := read_gltf_accessor(file, index)
	if ok == false do return values
	for i in 0 ..< min(count, available) {
		at := &bytes[i * stride]
		#partial switch file.accessors[index].component_type {
		case .Float: values[i] = (cast(^[2]f32)at)^
		case .Unsigned_Byte: values[i] = {f32((cast(^[2]u8)at)[0]) / 255, f32((cast(^[2]u8)at)[1]) / 255}
		case .Unsigned_Short: values[i] = {f32((cast(^[2]u16)at)[0]) / 65535, f32((cast(^[2]u16)at)[1]) / 65535}
		}
	}
	return values
}

/*
	Vertex colours: three or four components, floats or normalised bytes or shorts. White when
	absent, so the material's colour and texture are what shows
*/
@(private)
read_gltf_color_optional :: proc(file:^gltf.Data, attributes:map[string]gltf.Integer, name:string, count:int) -> [][4]f32 {
	values := make([][4]f32, count, context.temp_allocator)
	for &value in values do value = {1, 1, 1, 1}
	index, present := attributes[name]
	if present == false do return values
	bytes, stride, available, ok := read_gltf_accessor(file, index)
	if ok == false do return values
	components := calculate_gltf_component_count(file.accessors[index].type)
	if components != 3 && components != 4 do return values
	for i in 0 ..< min(count, available) {
		at := &bytes[i * stride]
		for c in 0 ..< components {
			#partial switch file.accessors[index].component_type {
			case .Float: values[i][c] = (cast([^]f32)at)[c]
			case .Unsigned_Byte: values[i][c] = f32((cast([^]u8)at)[c]) / 255
			case .Unsigned_Short: values[i][c] = f32((cast([^]u16)at)[c]) / 65535
			}
		}
	}
	return values
}

/*
	A primitive's indices as u32, glTF's widest; set_gltf_part_indices narrows them when they fit.
	glTF stores bytes, shorts or ints. No indices at all is legal and means the vertices are
	already in order
*/
@(private)
read_gltf_indices :: proc(file:^gltf.Data, primitive:gltf.Mesh_Primitive, vertex_count:int) -> (indices:[]u32, ok:bool) {
	index, present := primitive.indices.?
	if present == false {
		indices = make([]u32, vertex_count)
		for i in 0 ..< vertex_count do indices[i] = u32(i)
		return indices, true
	}
	bytes, stride, count := read_gltf_accessor(file, index) or_return
	indices = make([]u32, count)
	for i in 0 ..< count {
		at := &bytes[i * stride]
		value:u32
		#partial switch file.accessors[index].component_type {
		case .Unsigned_Byte: value = u32(at^)
		case .Unsigned_Short: value = u32((cast(^u16)at)^)
		case .Unsigned_Int: value = (cast(^u32)at)^
		case:
			delete(indices)
			return nil, false
		}
		if int(value) >= vertex_count {
			print("A glTF index points past its primitive's vertices; that primitive is skipped")
			delete(indices)
			return nil, false
		}
		indices[i] = value
	}
	return indices, true
}

/*
	A skinned primitive: its influences read, quantised, and the primitive cut into parts of at most
	`joint_limit` joints, each appended to the model. True when it was handled (the parts are in `data`, and
	`part`'s own arrays are freed), false when the primitive has no joints and weights and should be drawn as
	an ordinary part
*/
@(private)
gather_gltf_skinned_primitive :: proc(file:^gltf.Data, primitive:gltf.Mesh_Primitive, part:^Model_Data_Part, indices:[]u32, skin, mesh_node, count, joint_limit:int, data:^Model_Data, images:^map[gltf.Integer]int, sources:^[dynamic][]u32) -> bool {
	influences, influences_ok := read_gltf_influences(file, primitive.attributes, count)
	if influences_ok == false do return false

	pieces, split_ok := split_skinned_primitive(part.vertices, influences, indices, len(file.skins[skin].joints), joint_limit)
	if split_ok == false {
		print("A skinned glTF primitive needs more joints in one triangle than this target's limit of", joint_limit, "allows; it is skipped")
		delete(part.vertices)
		delete(indices)
		return true
	}
	defer delete(pieces)

	read_gltf_material(file, primitive.material, part, data, images)
	for piece in pieces {
		piece_part := part^
		piece_part.vertices = nil
		set_gltf_part_indices(&piece_part, piece.indices, len(piece.vertices))
		piece_part.skinned_vertices = piece.vertices
		piece_part.skin = skin
		piece_part.mesh_node = mesh_node
		piece_part.joint_map = piece.joint_map
		append(&data.parts, piece_part)
		append(sources, slice.clone(piece.sources, context.temp_allocator))
		delete(piece.sources)
	}
	delete(part.vertices)
	delete(indices)
	return true
}

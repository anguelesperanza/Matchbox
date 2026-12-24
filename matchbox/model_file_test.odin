#+build windows

package matchbox

import "core:testing"

/*What the PC reads from glTF, written as a .mbm and read back, is the same model the handhelds get*/
@(test)
a_model_file_reads_back_what_was_written :: proc(t:^testing.T) {
	original, ok := read_gltf_model("development/testdata/models/test_crate.glb")
	defer destroy_model_data(original)
	if testing.expect(t, ok) == false do return

	names := []string{"models/test_crate_0.png"}
	bytes := write_model_file(original, names)
	defer delete(bytes)
	testing.expect_value(t, string(bytes[:4]), "MBM1")

	copy, copy_ok, problem := read_model_file(bytes)
	defer destroy_model_data(copy)
	if testing.expectf(t, copy_ok, "did not read back: %s", problem) == false do return

	testing.expect_value(t, copy.bounds_min, original.bounds_min)
	testing.expect_value(t, copy.bounds_max, original.bounds_max)
	if testing.expect_value(t, len(copy.image_names), 1) do testing.expect_value(t, copy.image_names[0], "models/test_crate_0.png")
	if testing.expect_value(t, len(copy.parts), len(original.parts)) == false do return
	for part, index in original.parts {
		read := copy.parts[index]
		testing.expect_value(t, read.color, calculate_srgb_color(part.color)) // the file holds sRGB (version 4)
		testing.expect_value(t, read.image, part.image)
		testing.expect_value(t, read.blend, part.blend)
		testing.expect_value(t, read.cull, part.cull)
		testing.expect_value(t, read.alpha_cutoff, part.alpha_cutoff)
		testing.expect_value(t, read.material, part.material)
		if testing.expect_value(t, len(read.vertices), len(part.vertices)) {
			for vertex, v in part.vertices {
				encoded := vertex
				encoded.color = calculate_srgb_color(vertex.color)
				testing.expect_value(t, read.vertices[v], encoded)
			}
		}
		if testing.expect_value(t, len(read.indices), len(part.indices)) {
			for value, i in part.indices do testing.expect_value(t, read.indices[i], value)
		}
	}
	free_all(context.temp_allocator)
}

/*
	glTF's linear colours reach the .mbm as sRGB, part colour and vertex colours, plain and skinned, so the handhelds,
	which write colours out as they are, show a linear 0.5 as 188 the way PC does; alpha is coverage and is left
*/
@(test)
a_model_file_holds_gltf_linear_colours_as_srgb :: proc(t:^testing.T) {
	half := [4]f32{0.5, 0.5, 0.5, 0.5}
	plain_vertices := []Lit_Vertex{{vertex = {color = half}}, {vertex = {color = half}}, {vertex = {color = half}}}
	skinned_vertices := []Skinned_Vertex{{lit = {vertex = {color = half}}}, {lit = {vertex = {color = half}}}, {lit = {vertex = {color = half}}}}
	indices := []u16{0, 1, 2}
	data:Model_Data
	defer delete(data.parts)
	append(&data.parts, Model_Data_Part{vertices = plain_vertices, indices = indices, color = half, image = -1})
	append(&data.parts, Model_Data_Part{skinned_vertices = skinned_vertices, indices = indices, color = half, image = -1, joint_map = []u32{0}})

	bytes := write_model_file(data, nil)
	defer delete(bytes)
	read, ok, problem := read_model_file(bytes)
	defer destroy_model_data(read)
	if testing.expectf(t, ok, "did not read back: %s", problem) == false do return

	// The sRGB curve at 0.5 from the standard's formula, not from calculate_srgb_color: 1.055 * 0.5^(1/2.4) - 0.055
	encoded:f32 = 0.735356983
	check :: proc(t:^testing.T, color:[4]f32, encoded:f32, what:string) {
		for channel in 0 ..< 3 do testing.expectf(t, abs(color[channel] - encoded) < 1e-5, "%s channel %d is %v, not %v", what, channel, color[channel], encoded)
		testing.expectf(t, color.a == 0.5, "%s alpha is %v, not left at 0.5", what, color.a)
		testing.expectf(t, int(color.r * 255 + 0.5) == 188, "%s reads %d, not 188", what, int(color.r * 255 + 0.5))
	}
	if testing.expect_value(t, len(read.parts), 2) == false do return
	check(t, read.parts[0].color, encoded, "plain part colour")
	check(t, read.parts[1].color, encoded, "skinned part colour")
	testing.expect_value(t, len(read.parts[0].vertices), 3)
	testing.expect_value(t, len(read.parts[1].skinned_vertices), 3)
	for vertex in read.parts[0].vertices do check(t, vertex.color, encoded, "plain vertex colour")
	for vertex in read.parts[1].skinned_vertices do check(t, vertex.color, encoded, "skinned vertex colour")
	// Written without changing `data`: what the PC loads from glTF stays linear
	testing.expect_value(t, data.parts[0].color, half)
	testing.expect_value(t, plain_vertices[0].color, half)
	testing.expect_value(t, skinned_vertices[0].color, half)
	free_all(context.temp_allocator)
}

/*A file cut short anywhere, or one that isn't a model, is refused rather than read as garbage*/
@(test)
a_short_or_foreign_model_file_is_refused :: proc(t:^testing.T) {
	original, ok := read_gltf_model("development/testdata/models/test_crate.glb")
	defer destroy_model_data(original)
	if testing.expect(t, ok) == false do return
	bytes := write_model_file(original, []string{"models/test_crate_0.png"})
	defer delete(bytes)

	for length := 0; length < len(bytes); length += 7 {
		data, short_ok, _ := read_model_file(bytes[:length])
		testing.expectf(t, short_ok == false, "a file cut to %v of %v bytes was read", length, len(bytes))
		destroy_model_data(data)
	}
	not_a_model := []u8{'P', 'N', 'G', 0, 1, 0, 0, 0}
	_, not_a_model_ok, _ := read_model_file(not_a_model)
	testing.expect(t, not_a_model_ok == false)
	free_all(context.temp_allocator)
}

/*A skinned model's skeleton, clips and cut parts survive the file the handhelds read (G6: .mbm version 3)*/
@(test)
a_skinned_model_file_reads_back_its_skeleton_clips_and_parts :: proc(t:^testing.T) {
	for path in ([?]string{"development/testdata/models/test_arm.glb", "development/testdata/models/test_rope.glb"}) {
		// The rope with the 3DS's limit, so there are several parts each with a joint map of its own
		original, ok := read_gltf_model(path, 22)
		defer destroy_model_data(original)
		if testing.expect(t, ok) == false do continue
		bytes := write_model_file(original, nil)
		defer delete(bytes)

		copy, copy_ok, problem := read_model_file(bytes)
		defer destroy_model_data(copy)
		if testing.expectf(t, copy_ok, "%s did not read back: %s", path, problem) == false do continue

		testing.expect_value(t, len(copy.skeleton.rest), len(original.skeleton.rest))
		testing.expect_value(t, len(copy.skeleton.skins), len(original.skeleton.skins))
		testing.expect_value(t, len(copy.animations), len(original.animations))
		for clip, index in original.animations {
			testing.expect_value(t, copy.animations[index].name, clip.name)
			testing.expect_value(t, copy.animations[index].duration, clip.duration)
			testing.expect_value(t, len(copy.animations[index].tracks), len(clip.tracks))
		}
		for node in 0 ..< len(original.skeleton.rest) {
			testing.expect_value(t, copy.skeleton.rest[node], original.skeleton.rest[node])
			testing.expect_value(t, copy.skeleton.parents[node], original.skeleton.parents[node])
			testing.expect_value(t, copy.skeleton.names[node], original.skeleton.names[node])
		}
		if testing.expect_value(t, len(copy.parts), len(original.parts)) == false do continue
		for part, index in original.parts {
			read := copy.parts[index]
			testing.expect_value(t, read.mesh_node, part.mesh_node)
			testing.expect_value(t, len(read.joint_map), len(part.joint_map))
			if testing.expect_value(t, len(read.skinned_vertices), len(part.skinned_vertices)) {
				for vertex, v in part.skinned_vertices {
					encoded := vertex
					encoded.color = calculate_srgb_color(vertex.color)
					testing.expect_value(t, read.skinned_vertices[v], encoded)
				}
			}
		}

		// Cut short anywhere, even in the skeleton at the end, it is refused
		for length := 0; length < len(bytes); length += 13 {
			short, short_ok, _ := read_model_file(bytes[:length])
			testing.expectf(t, short_ok == false, "%s cut to %v of %v bytes was read", path, length, len(bytes))
			destroy_model_data(short)
		}
	}
	free_all(context.temp_allocator)
}

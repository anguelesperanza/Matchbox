#+build windows

package matchbox

import "core:log"
import "core:math/linalg"
import "core:sync"
import "core:testing"
import nri "nri"

/*
	Morphs, on development/testdata/models/test_morph.glb. development/make_test_morph_model.py writes it and says what is in it; the numbers here are
	those, worked by hand
*/

@(private = "file")
Test_Morph :: struct {
	data:Model_Data,
	model:Model,
}

// A Model that borrows the data, with no mesh on a GPU. The test frees the data
@(private = "file")
load_morph_model :: proc(t:^testing.T) -> (test:Test_Morph, ok:bool) {
	test.data, ok = read_gltf_model("development/testdata/models/test_morph.glb")
	if testing.expect(t, ok, "test_morph.glb did not read") == false do return
	parts := make([]Model_Part, len(test.data.parts), context.temp_allocator)
	for part, index in test.data.parts {
		parts[index] = Model_Part{mesh = Mesh{skinned = len(part.skinned_vertices) > 0}, skin = part.skin, mesh_node = part.mesh_node, joint_map = part.joint_map, morphs = {shapes = part.shapes}}
	}
	test.model = Model{parts = parts, skeleton = test.data.skeleton, animations = test.data.animations, morphs = test.data.morphs[:]}
	return
}

@(private = "file")
expect_near :: proc(t:^testing.T, label:string, got, want:[3]f32) {
	testing.expectf(t, linalg.length(got - want) < 1e-5, "%s: %v, not %v", label, got, want)
}

@(private = "file")
expect_weights :: proc(t:^testing.T, label:string, animator:Animator, want:[3]f32) {
	expect_near(t, label, {get_morph_weight(animator, 0), get_morph_weight(animator, 1), get_morph_weight(animator, 2)}, want)
}

@(test)
morphs_read_with_their_names_weights_and_shapes :: proc(t:^testing.T) {
	test, ok := load_morph_model(t)
	defer destroy_model_data(test.data)
	if ok == false do return

	if testing.expect_value(t, len(test.model.morphs), 3) == false do return
	for want, index in ([3]Model_Morph{{"Smile", 0, 0}, {"Blink", 0, 0.25}, {"Smile", 5, 0.5}}) do testing.expect_value(t, test.model.morphs[index], want)
	if testing.expect_value(t, len(test.data.parts), 2) == false do return

	// A weight of 0 is the vertex as it was and 1 is the stored shape. The part numbers its vertices its own way, so they are found by place
	face := test.data.parts[0]
	if testing.expect_value(t, len(face.shapes), 2) == false do return
	testing.expect_value(t, len(face.shapes[0].vertices), 2) // the tip alone, not all six
	testing.expect_value(t, len(face.shapes[1].vertices), 1)
	for weight in ([]f32{0, 0.5, 1}) {
		blended := make([]Skinned_Vertex, len(face.skinned_vertices), context.temp_allocator)
		copy(blended, face.skinned_vertices)
		blend_morph_shapes(blended, face.shapes, {weight, weight, 0})
		for vertex, index in face.skinned_vertices {
			position, normal := vertex.position, vertex.normal
			if position.x == 2 do position, normal = position + {0, 0.5, 0} * weight, normal + {1, 0, -1} * weight
			if position == {1, 0.85, 0} do position.z = 0.25 * weight
			expect_near(t, "a face vertex", blended[index].position, position)
			expect_near(t, "a face normal", blended[index].normal, normal)
		}
	}

	// The teeth's node was baked in, turned and scaled, and they are lit flat: the shape follows both
	teeth := test.data.parts[1]
	if testing.expect_value(t, len(teeth.shapes), 1) == false do return
	blend_morph_shapes(teeth.vertices, teeth.shapes, {0, 0, 1})
	expect_near(t, "teeth 0", teeth.vertices[0].position, {0, 0, 1})
	expect_near(t, "teeth 1", teeth.vertices[1].position, {0, 2, 3})
	expect_near(t, "teeth 2", teeth.vertices[2].position, {-2, 0, 1})
	for vertex in teeth.vertices do expect_near(t, "a teeth normal", vertex.normal, {0, -0.70710678, 0.70710678})
}

/*A part cut to a joint limit renumbers its vertices, and each piece says which of the primitive's they were, which is how a shape follows*/
@(test)
a_cut_piece_knows_its_vertices_sources :: proc(t:^testing.T) {
	vertices:[9]Lit_Vertex
	influences:[9]Skin_Influences
	indices:[9]u32
	for index in 0 ..< 9 {
		vertices[index].position.x = f32(index)
		influences[index] = {joints = {u16(index / 3), 0, 0, 0}, weights = {1, 0, 0, 0}}
		indices[index] = u32(8 - index) // the last triangle first, so no piece's numbers are the primitive's
	}
	pieces, ok := split_skinned_primitive(vertices[:], influences[:], indices[:], 3, 1)
	defer {
		for piece in pieces do destroy_skinned_piece(piece)
		delete(pieces)
	}
	testing.expect(t, ok)
	testing.expect_value(t, len(pieces), 3)
	for piece in pieces {
		if testing.expect_value(t, len(piece.sources), len(piece.vertices)) == false do return
		for source, index in piece.sources do testing.expect_value(t, piece.vertices[index].position.x, f32(source))
	}
}

@(test)
a_clips_weights_play_and_the_rest_are_the_games :: proc(t:^testing.T) {
	test, ok := load_morph_model(t)
	defer destroy_model_data(test.data)
	if ok == false do return
	animator := create_animator(test.model, {})
	defer destroy_animator(&animator)
	expect_weights(t, "before anything, the file's", animator, {0, 0.25, 0.5})

	play_animation(&animator, test.model, "Talk")
	update_animator(&animator, test.model, 0.25)
	expect_weights(t, "Talk at 0.25", animator, {0.25, 0.75, 0})
	update_animator(&animator, test.model, 1.25)
	expect_weights(t, "Talk at 1.5", animator, {0.5, 0.5, 1})
	set_morph_weight(&animator, test.model, "Smile", 0.9) // the clip has the say
	expect_weights(t, "set over Talk", animator, {0.5, 0.5, 1})

	play_animation(&animator, test.model, "Ease")
	update_animator(&animator, test.model, 0.5)
	expect_weights(t, "Ease at 0.5, the teeth the game's", animator, {0.75, 0, 0.9})
	play_animation(&animator, test.model, "Bytes")
	update_animator(&animator, test.model, 0.5)
	expect_weights(t, "Bytes", animator, {1, 0.2, 0.9})
	play_animation(&animator, test.model, "Nod")
	update_animator(&animator, test.model, 0.5)
	expect_weights(t, "Nod drives none", animator, {0.9, 0.25, 0.9})
	set_morph_weight(&animator, test.model, "Smile", 0.1)
	expect_weights(t, "set while none are driven", animator, {0.1, 0.25, 0.1})
}

@(test)
morph_weights_fade_with_the_clip_and_mix_in_a_layer :: proc(t:^testing.T) {
	test, ok := load_morph_model(t)
	defer destroy_model_data(test.data)
	if ok == false do return
	animator := create_animator(test.model, {enabled = true, duration = 1})
	defer destroy_animator(&animator)
	play_animation(&animator, test.model, "Bytes")
	update_animator(&animator, test.model, 0)
	play_animation(&animator, test.model, "Nod")
	update_animator(&animator, test.model, 0.5)
	expect_weights(t, "half way out of Bytes", animator, {0.5, 0.225, 0.5})
	update_animator(&animator, test.model, 0.5)
	expect_weights(t, "all the way", animator, {0, 0.25, 0.5})

	// Over Nod, a talking layer at half strength; the mask is by node, so one without the face's node leaves the face alone
	animator.layers[0].fade.duration = 0
	set_animation_layer_weight(&animator, 0, 0.5)
	face_only := calculate_animation_mask_named(test.model, {"face"})
	play_animation_layer(&animator, test.model, 0, "Talk", face_only)
	update_animator(&animator, test.model, 1)
	expect_weights(t, "a layer over the face", animator, {0.5, 0.125, 0.5})
	play_animation_layer(&animator, test.model, 0, "Talk", face_only, .ADDITIVE)
	update_animator(&animator, test.model, 0)
	expect_weights(t, "the same added", animator, {0.5, -0.25, 0.5})
}

/*Two characters on one Model, drawn in one frame: each shows its own shape, and one at the file's weights uses the model's mesh*/
@(test)
two_characters_sharing_a_model_hold_different_shapes :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_backend, saved_opaque, saved_transparent := mbi.backend, mbi.opaque_items, mbi.transparent_items
	saved_camera, saved_targets, saved_lighting := mbi.camera_active, mbi.render_target_state, mbi.lighting
	defer {
		mbi.backend, mbi.opaque_items, mbi.transparent_items = saved_backend, saved_opaque, saved_transparent
		mbi.camera_active, mbi.render_target_state, mbi.lighting = saved_camera, saved_targets, saved_lighting
	}
	Api :: struct {
		api:nri.GraphicsAPIEnum,
		software:bool,
	}
	for entry in ([3]Api{{.D3D12, true}, {.D3D11, true}, {.VK, false}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if start_test_gpu({8, 8}, entry.api, entry.software) == false {
			log.infof("%v did not start, skipped", entry.api)
			continue
		}
		check_two_shapes(t, entry.api)
		stop_test_gpu()
	}
}

@(private = "file")
check_two_shapes :: proc(t:^testing.T, api:nri.GraphicsAPIEnum) {
	set_lighting({enabled = false})
	data, ok := read_gltf_model("development/testdata/models/test_morph.glb")
	if testing.expect(t, ok) == false do return
	model := create_model_from_data(data, nil)
	destroy_model_data_leftovers(data)
	defer destroy_model(model)
	one, two := create_animator(model), create_animator(model)
	defer destroy_animator(&one)
	defer destroy_animator(&two)
	target := create_render_target({width = 64, height = 64})
	defer destroy_render_target(&target)

	// The highest lit row of a column, seen flat on from +Z over x -1..3 and y -1..3; the teeth reach y = 2 at x = 0 only
	draw :: proc(target:^Render_Target, model:Model, first, second:Animator) -> [2]f32 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera := Camera{position = {1, 1, 10}, target = {1, 1, 0}, up = {0, 1, 0}, view_height = 4, near = 0.1, far = 100, zoom = 1, projection = .ORTHOGRAPHIC}
		camera_start(camera)
		render_model(model, first, create_transform([3]f32{0, 0, 0}))
		render_model(model, second, create_transform([3]f32{0, -1, 0}), {1, 0, 0, 1})
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target^, context.temp_allocator)
		tops := [2]f32{-9, -9}
		for row := 63; row >= 0; row -= 1 {
			at := (row * 64 + 47) * 4 // just inside the tip, x = 1.97
			height := 3 - f32(row) / 16
			if pixels[at + 1] > 128 do tops[0] = height
			else if pixels[at] > 128 do tops[1] = height
		}
		return tops
	}
	near :: proc(a, b:[2]f32) -> bool {return abs(a.x - b.x) < 0.1 && abs(a.y - b.y) < 0.1}

	still := draw(&target, model, one, two)
	testing.expectf(t, near(still, {1.15, 0.15}), "%v: at rest the tips are at %v", api, still)
	testing.expect(t, one.pose.morphs.meshes[0].made == false, "a face at the file's weights made a mesh")
	set_morph_weight(&one, model, "Smile", 1)
	set_morph_weight(&two, model, "Smile", -1)
	apart := draw(&target, model, one, two)
	testing.expectf(t, near(apart, {1.65, -0.35}), "%v: smiling up and down the tips are at %v", api, apart)
	set_morph_weight(&one, model, "Smile", 0.5)
	set_morph_weight(&two, model, "Smile", 0)
	after := draw(&target, model, one, two)
	testing.expectf(t, near(after, {1.4, 0.15}), "%v: changed again the tips are at %v", api, after)

	// Over several frames the buffers are written again rather than made: never one the GPU could still be reading, and no more than a few
	for frame in 0 ..< 8 {
		end_gpu_windowless_frame()
		begin_gpu_windowless_frame({8, 8})
		up := f32(frame % 3) * 0.5
		set_morph_weight(&one, model, "Smile", up)
		set_morph_weight(&two, model, "Smile", -up)
		tips := draw(&target, model, one, two)
		testing.expectf(t, near(tips, {1.15 + up * 0.5, 0.15 - up * 0.5}), "%v: in frame %v the tips are at %v", api, frame, tips)
	}
	kept := 0
	for spare in one.pose.morphs.meshes[0].mesh.gpu.spares do if spare.buffer != nil do kept += 1
	testing.expectf(t, kept <= 2, "%v: %v buffers were kept where frames never overlap", api, kept)
}

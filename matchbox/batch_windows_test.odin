#+build windows

package matchbox

/*
	Batching (batch_windows.odin) and instancing (instancing_windows.odin) on WARP: a frame drawn with batching on is the
	frame drawn with it off, byte for byte, in fewer draws; and render_mesh_instanced draws what a render_mesh a copy draws
*/

import "core:math/linalg"
import "core:sync"
import "core:testing"

@(private = "file")
SIZE :: 64

@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
	lighting:          Lighting_State,
	draw_state:        Draw_State,
}

@(private = "file")
start_device :: proc() -> (saved:Saved_Device, ok:bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.lighting, mbi.draw_state}
	if !start_test_gpu({SIZE, SIZE}) do return saved, false
	mbi.opaque_items = {}
	mbi.transparent_items = {}
	mbi.instances = {}
	return saved, true
}

@(private = "file")
stop_device :: proc(saved:Saved_Device) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items = saved.opaque_items
	mbi.transparent_items = saved.transparent_items
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	mbi.lighting = saved.lighting
	mbi.draw_state = saved.draw_state
	sync.mutex_unlock(&render_queue_lock)
}

/*
	A screen pass that leans on everything batching has to keep: sprites of one texture with their own uv rectangles and tints,
	solid and see-through items queued in turn at one depth (so paint order is queue order), forced blend modes, two clip
	rectangles, text, a tilemap and circles. Returns the pixels and the draws it took
*/
@(private = "file")
draw_screen_scene :: proc(texture:Texture, tilemap:Tilemap, font:Font) -> (pixels:[]u8, draws:int) {
	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	before := mbi.draw_count
	render_target_start(&target, [4]f32{0.1, 0.1, 0.1, 1})
	camera_start(create_screen_camera(SIZE))
	render_tilemap(tilemap)
	for index in 0 ..< 40 {
		x, y := f32(index % 8) * 7 - 30, f32(index / 8) * 7 - 30
		source := [4]f32{f32(index % 2) * 0.5, f32(index % 3 / 2) * 0.5, f32(index % 2) * 0.5 + 0.5, f32(index % 3 / 2) * 0.5 + 0.5}
		tint := [4]f32{1, 1 - f32(index) / 40, 0.5 + f32(index % 5) / 10, 1 if index % 4 != 0 else 0.6}
		render_texture_rectangle(texture, {x, y, 0}, {6.3, 5.7}, tint = tint, source = source, pivot = {0, 0})
		// A solid square between see-through sprites: it has to land over the one before and under the one after
		if index % 7 == 3 do render_rectangle({x + 2, y + 2, 0}, {4, 4}, {0.2, 0.9, 0.3, 1})
	}
	clip_start({-20, -20}, {5, 10})
	for index in 0 ..< 12 do render_circle({f32(index) * 4 - 24, f32(index % 3) * 6 - 6, 0}, 3.5, {0.9, 0.3, f32(index) / 12, 0.7})
	clip_end()
	clip_start({0, -30}, {30, 0})
	for index in 0 ..< 12 do render_circle({f32(index) * 4 - 24, f32(index % 3) * 6 - 6, 0}, 3.5, {0.3, 0.3, 0.9, 1})
	clip_end()
	set_blend_mode(.ADDITIVE)
	for index in 0 ..< 6 do render_rectangle({f32(index) * 9 - 25, 20, 0}, {8, 8}, {0.3, 0.1, 0.4, 1}, rotation = f32(index) * 0.3)
	set_blend_mode(.MULTIPLY)
	for index in 0 ..< 6 do render_rectangle({f32(index) * 9 - 25, 26, 0}, {8, 5}, {0.8, 0.5, 0.9, 1})
	set_blend_mode(nil)
	render_text(font, "Batch 0123", {-31, -10, 0}, {1, 1, 0.5, 0.9})
	camera_end()
	render_target_end()
	return read_render_target_pixels(target, context.temp_allocator), mbi.draw_count - before
}

/*
	A lit, shadowed world pass: crates drawn one render_mesh at a time (which batching merges) or by render_mesh_instanced,
	solid and see-through, on a floor
*/
@(private = "file")
draw_world_scene :: proc(cube, floor:Mesh, instanced:bool) -> (pixels:[]u8, draws:int) {
	sun := create_directional_light({1, -2, 0.5})
	sun.casts_shadow = true
	set_lights({sun})
	set_lighting({enabled = true, ambient = {0.2, 0.2, 0.2, 1}, shadow = {resolution = 256}})
	defer set_lighting({})

	models:[12]matrix[4, 4]f32
	tints:[12][4]f32
	for &model, index in models {
		model = linalg.matrix4_translate_f32({f32(index % 4) * 1.5 - 2.25, 0.5, f32(index / 4) * 1.5 - 1.5}) * linalg.matrix4_rotate_f32(f32(index) * 0.4, {0, 1, 0})
		tints[index] = {1, 0.4 + f32(index) / 20, 0.3, 1}
	}
	vertex_lit := Material{shininess = 16, specular_strength = 0.5, lighting = .PER_VERTEX}

	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	before := mbi.draw_count
	render_target_start(&target, [4]f32{0.1, 0.1, 0.3, 1})
	camera_start(create_camera_3d({5, 5, 6}, {0, 0, 0}, 50))
	set_shadow_casting(false)
	render_mesh(floor)
	set_shadow_casting(true)
	if instanced {
		render_mesh_instanced(cube, models[:8], tints[:8])
		render_mesh_instanced(cube, models[8:], tints[8:], material = vertex_lit)
		render_mesh_instanced(cube, {linalg.matrix4_translate_f32({0, 1.6, 0}), linalg.matrix4_translate_f32({1.5, 1.6, 0})}, tint = {0.3, 0.8, 1, 0.5}, blend = .ALPHA)
	} else {
		for model, index in models[:8] do render_mesh(cube, model, tints[index])
		for model, index in models[8:] do render_mesh(cube, model, tints[8 + index], material = vertex_lit)
		render_mesh(cube, linalg.matrix4_translate_f32({0, 1.6, 0}), {0.3, 0.8, 1, 0.5}, blend = .ALPHA)
		render_mesh(cube, linalg.matrix4_translate_f32({1.5, 1.6, 0}), {0.3, 0.8, 1, 0.5}, blend = .ALPHA)
	}
	set_shadow_casting(false)
	camera_end()
	render_target_end()
	return read_render_target_pixels(target, context.temp_allocator), mbi.draw_count - before
}

@(private = "file")
count_different_bytes :: proc(a, b:[]u8) -> int {
	if len(a) != len(b) do return max(len(a), len(b))
	different := 0
	for index in 0 ..< len(a) do if a[index] != b[index] do different += 1
	return different
}

@(test)
a_batched_screen_pass_draws_the_unbatched_pixels_in_fewer_draws :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	image := create_image(4, 4, {1, 0, 0, 1})
	defer destroy_image(&image)
	render_image_rectangle(&image, {2, 0}, {2, 2}, {0, 1, 0, 1})
	render_image_rectangle(&image, {0, 2}, {2, 2}, {0, 0, 1, 0.5})
	render_image_rectangle(&image, {2, 2}, {2, 2}, {1, 1, 1, 1})
	texture := create_texture_from_image(image, .POINT)
	defer destroy_texture(texture)
	tilemap := create_tilemap(texture, 12, 12, tile_size = {5, 5}, position = {-30, 30, 0}, tile_source_size = {2, 2})
	defer destroy_tilemap(&tilemap)
	for row in i32(0) ..< 12 do for column in i32(0) ..< 12 do set_tile(&tilemap, {column, row}, (column * 3 + row) % 4)
	font := create_font(DEFAULT_FONT_BYTES, 12)
	defer destroy_font(font)

	mbi.batch_settings.enabled = false
	alone, alone_draws := draw_screen_scene(texture, tilemap, font)
	mbi.batch_settings.enabled = true
	batched, batched_draws := draw_screen_scene(texture, tilemap, font)

	testing.expectf(t, count_different_bytes(alone, batched) == 0, "batching changed %v bytes of the frame", count_different_bytes(alone, batched))
	// Measured 2026-12-08: 235 draws alone, 35 batched; the scene breaks its runs on purpose, with a see-through sprite every fourth
	testing.expectf(t, batched_draws * 6 < alone_draws, "batching drew %v draws where alone took %v", batched_draws, alone_draws)
}

@(test)
batched_and_instanced_meshes_draw_the_unbatched_pixels :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	cube_vertices, cube_indices := create_cube_geometry(1, true, context.temp_allocator)
	cube := create_lit_mesh(cube_vertices, cube_indices)
	defer destroy_mesh(cube)
	floor_vertices, floor_indices := create_plane_geometry(12, context.temp_allocator)
	floor := create_lit_mesh(floor_vertices, floor_indices)
	defer destroy_mesh(floor)

	mbi.batch_settings.enabled = false
	alone, alone_draws := draw_world_scene(cube, floor, false)
	instanced, instanced_draws := draw_world_scene(cube, floor, true)
	mbi.batch_settings.enabled = true
	batched, batched_draws := draw_world_scene(cube, floor, false)

	testing.expectf(t, count_different_bytes(alone, instanced) == 0, "render_mesh_instanced changed %v bytes of the frame", count_different_bytes(alone, instanced))
	testing.expectf(t, count_different_bytes(alone, batched) == 0, "batching changed %v bytes of the frame", count_different_bytes(alone, batched))
	// The floor, the per-pixel crates, the per-vertex crates and the see-through pair
	testing.expect_value(t, alone_draws, 15)
	testing.expect_value(t, instanced_draws, 4)
	testing.expect_value(t, batched_draws, 4)
}

/*A copy's tint multiplies the call's, and an empty slice queues nothing*/
@(test)
render_mesh_instanced_queues_one_item_with_its_copies :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved_opaque, saved_transparent, saved_instances := mbi.opaque_items, mbi.transparent_items, mbi.instances
	saved_active, saved_view, saved_statistics := mbi.camera_active, mbi.view, mbi.render_statistics
	mbi.opaque_items, mbi.transparent_items, mbi.instances = {}, {}, {}
	mbi.camera_active = true
	mbi.view = linalg.MATRIX4F32_IDENTITY
	mbi.render_statistics = {}
	defer {
		delete(mbi.opaque_items)
		delete(mbi.transparent_items)
		delete(mbi.instances)
		mbi.opaque_items, mbi.transparent_items, mbi.instances = saved_opaque, saved_transparent, saved_instances
		mbi.camera_active, mbi.view, mbi.render_statistics = saved_active, saved_view, saved_statistics
	}

	models := []matrix[4, 4]f32{linalg.matrix4_translate_f32({1, 2, 3}), linalg.matrix4_translate_f32({4, 5, 6}), linalg.MATRIX4F32_IDENTITY}
	render_mesh_instanced({}, models, tints = {{1, 1, 1, 1}, {0, 0, 0, 1}, {1, 1, 1, 0.5}}, tint = {1, 1, 1, 0.5})
	render_mesh_instanced({}, {})

	testing.expect_value(t, len(mbi.opaque_items), 1)
	testing.expect_value(t, len(mbi.instances), 3)
	testing.expect_value(t, mbi.render_statistics.current.items, 3)
	if len(mbi.opaque_items) != 1 || len(mbi.instances) != 3 do return
	item := mbi.opaque_items[0]
	testing.expect_value(t, item.instance_count, 3)
	testing.expect_value(t, mbi.instances[1].model_w, [4]f32{4, 5, 6, 1})
	testing.expect_value(t, mbi.instances[0].tint, [4]f32{1, 1, 1, 0.5})
	testing.expect_value(t, mbi.instances[1].tint, [4]f32{0, 0, 0, 0.5})
	testing.expect_value(t, mbi.instances[2].tint, [4]f32{1, 1, 1, 0.25})
}

/*
	A thousand crates on a floor under two shadow-casting suns, with ambient occlusion: the shadow tiles and the occlusion depth draw the same
	pixels batched as one at a time. Returns the frame and the depth passes' draws
*/
@(private = "file")
draw_shadowed_crates :: proc(cube, floor:Mesh) -> (pixels:[]u8, depth_draws:int) {
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	set_lighting({enabled = true, ambient = {0.2, 0.2, 0.2, 1}, ambient_occlusion = {enabled = true}})
	set_lights({
		{kind = .DIRECTIONAL, direction = {-1, -2, -0.5}, diffuse = {0.6, 0.6, 0.6, 1}, casts_shadow = true},
		{kind = .DIRECTIONAL, direction = {1, -2, 0.7}, diffuse = {0.3, 0.3, 0.5, 1}, casts_shadow = true},
	})
	before := mbi.render_statistics.current.depth_draw_calls
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_3d({0, 30, 30}, {0, 0, 0}, 50))
	set_shadow_casting(true)
	render_mesh(floor, linalg.matrix4_translate_f32({0, -0.5, 0}))
	for index in 0 ..< 1000 {
		x, z := f32(index % 40) - 20, f32(index / 40) - 12
		render_mesh(cube, linalg.matrix4_translate_f32({x, f32(index % 3) * 0.3, z}) * linalg.matrix4_scale_f32(0.6))
	}
	set_shadow_casting(false)
	camera_end()
	render_target_end()
	return read_render_target_pixels(target, context.temp_allocator), mbi.render_statistics.current.depth_draw_calls - before
}

@(test)
the_shadow_and_occlusion_passes_batch_their_casters :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	cube_vertices, cube_indices := create_cube_geometry(1, true, context.temp_allocator)
	cube := create_lit_mesh(cube_vertices, cube_indices)
	defer destroy_mesh(cube)
	floor_vertices, floor_indices := create_plane_geometry(60, context.temp_allocator)
	floor := create_lit_mesh(floor_vertices, floor_indices)
	defer destroy_mesh(floor)

	mbi.batch_settings.enabled = false
	alone, alone_draws := draw_shadowed_crates(cube, floor)
	mbi.batch_settings.enabled = true
	batched, batched_draws := draw_shadowed_crates(cube, floor)

	shades := map[[3]u8]bool{}
	defer delete(shades)
	for at := 0; at < len(alone); at += 4 do shades[{alone[at], alone[at + 1], alone[at + 2]}] = true
	testing.expectf(t, len(shades) > 20, "the scene drew only %v colours, too few to compare", len(shades))
	testing.expectf(t, count_different_bytes(alone, batched) == 0, "batching the depth passes changed %v bytes of the frame", count_different_bytes(alone, batched))
	// Two tiles and the occlusion depth, each the floor and the crates: 3 * 1001 one at a time, 3 * 2 batched
	testing.expect_value(t, alone_draws, 3003)
	testing.expect_value(t, batched_draws, 6)
}

@(test)
create_mesh_with_nothing_given_is_the_unit_cube :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	cube := create_mesh()
	defer destroy_mesh(cube)
	vertices, indices := create_cube_geometry(allocator = context.temp_allocator)
	by_hand := create_lit_mesh(vertices, indices)
	defer destroy_mesh(by_hand)
	testing.expect(t, cube.lit, "a lit mesh, so it can be lit")
	testing.expect_value(t, cube.gpu.index_count, u32(36))

	// Both drawn from a corner, three faces showing, with lighting off: the same pixels, and the cube's own colours
	lighting := mbi.lighting
	defer mbi.lighting = lighting
	set_lighting({enabled = false})
	frames:[2][]u8
	for mesh, index in ([2]Mesh{cube, by_hand}) {
		target := create_render_target({width = SIZE, height = SIZE})
		defer destroy_render_target(&target)
		render_target_start(&target, [4]f32{0.5, 0.5, 0.5, 1})
		camera_start(create_camera_3d({2, 2, 2}, {0, 0, 0}, 50))
		render_mesh(mesh)
		camera_end()
		render_target_end()
		frames[index] = read_render_target_pixels(target, context.temp_allocator)
	}
	testing.expectf(t, count_different_bytes(frames[0], frames[1]) == 0, "create_mesh() differs from the cube made by hand in %v bytes", count_different_bytes(frames[0], frames[1]))
	centre := (SIZE / 2 * SIZE + SIZE / 2) * 4
	corner := frames[0][:4]
	middle := frames[0][centre:][:4]
	testing.expectf(t, middle[0] != corner[0] || middle[1] != corner[1] || middle[2] != corner[2], "the cube covers the middle of the frame: %v, the background %v", middle, corner)
}

@(test)
a_2d_camera_draws_z_from_1000_down_to_minus_1000 :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	// create_camera_2d sits at z 10 looking down -z, near -990 and far 1010: z from 1000 down to -1000 is drawn, the layer range.
	// 12 and -95 were past the old range, 9.9 to -90
	Layer :: struct {
		z:f32,
		drawn:bool,
	}
	layers := [?]Layer{{0, true}, {12, true}, {-95, true}, {999.9, true}, {1000.1, false}, {-999.9, true}, {-1000.1, false}}
	for screen in ([2]bool{false, true}) {
		for layer in layers {
			target := create_render_target({width = SIZE, height = SIZE})
			defer destroy_render_target(&target)
			render_target_start(&target, [4]f32{0, 0, 0, 1})
			camera_start(create_screen_camera(SIZE) if screen else create_camera_2d(SIZE))
			render_rectangle({0, 0, layer.z}, {SIZE, SIZE}, {1, 1, 1, 1})
			camera_end()
			render_target_end()
			centre := read_render_target_pixels(target, context.temp_allocator)[(SIZE / 2 * SIZE + SIZE / 2) * 4]
			testing.expectf(t, (centre == 255) == layer.drawn, "%v camera, z %v: centre %v, drawn wanted %v", "screen" if screen else "2D", layer.z, centre, layer.drawn)
		}
	}
}

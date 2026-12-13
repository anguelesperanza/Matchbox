#+build windows

package matchbox

/*
	update_texture, update_mesh and u32 indices (texture_windows.odin, render_windows.odin), drawn on D3D12 on WARP into a 16x16
	target through a screen camera 16 units tall, one unit a pixel, and read back
*/

import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "nri"

@(private = "file")
SIZE :: 16

@(private = "file")
Saved_State :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
	culling:           View_Culling,
}

@(private = "file")
start_device :: proc() -> (saved: Saved_State, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.view_culling}
	mbi.opaque_items, mbi.transparent_items = {}, {}
	mbi.render_target_state = {}
	mbi.view_culling = {}
	return saved, start_test_gpu({SIZE, SIZE})
}

@(private = "file")
stop_device :: proc(saved: Saved_State) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items, mbi.transparent_items = saved.opaque_items, saved.transparent_items
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	mbi.view_culling = saved.culling
	sync.mutex_unlock(&render_queue_lock)
}

// `texture` stretched over the whole target, read back
@(private = "file")
draw_texture :: proc(target: ^Render_Target, texture: Texture) -> []u8 {
	render_target_start(target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_texture_rectangle(texture, {0, 0, 0}, {SIZE, SIZE})
	camera_end()
	render_target_end()
	return read_render_target_pixels(target^, context.temp_allocator)
}

@(private = "file")
read_pixel :: proc(pixels: []u8, x, y: int) -> [3]u8 {
	at := (y * SIZE + x) * 4
	return {pixels[at], pixels[at + 1], pixels[at + 2]}
}

// A square over the whole target, its corners counter-clockwise from the bottom left
@(private = "file")
square_vertices :: proc(color: [4]f32) -> [4]Vertex {
	half: f32 = SIZE / 2
	return {
		{position = {-half, -half, 0}, color = color},
		{position = {half, -half, 0}, color = color},
		{position = {half, half, 0}, color = color},
		{position = {-half, half, 0}, color = color},
	}
}

/*
	A region updated mid-frame shows in what is drawn after the update and not in what was drawn before it: the copy lands
	between the two in the frame's commands. Between frames, the whole texture
*/
@(test)
update_texture_changes_a_region_in_order_and_a_whole_texture_between_frames :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	white: [16][4]u8
	for &pixel in white do pixel = {255, 255, 255, 255}
	texture := create_texture_from_pixels(&white, 4, 4, .POINT)
	defer destroy_texture(texture)
	before := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&before)
	after := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&after)

	// The top row's first two texels red: target pixels x 0..7, y 0..3
	red := [2][4]u8{{255, 0, 0, 255}, {255, 0, 0, 255}}
	render_target_start(&before, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_texture_rectangle(texture, {0, 0, 0}, {SIZE, SIZE})
	camera_end()
	render_target_end()
	update_texture(texture, &red, {0, 0, 2, 1})
	updated := draw_texture(&after, texture)
	old := read_render_target_pixels(before, context.temp_allocator)

	testing.expectf(t, read_pixel(old, 5, 1) == {255, 255, 255}, "drawn before the update: %v, want white", read_pixel(old, 5, 1))
	testing.expectf(t, read_pixel(updated, 5, 1) == {255, 0, 0}, "inside the region: %v, want red", read_pixel(updated, 5, 1))
	testing.expectf(t, read_pixel(updated, 10, 1) == {255, 255, 255}, "right of the region: %v, want white", read_pixel(updated, 10, 1))
	testing.expectf(t, read_pixel(updated, 5, 6) == {255, 255, 255}, "below the region: %v, want white", read_pixel(updated, 5, 6))

	// Between frames: nothing is being recorded, so update_texture lends a command buffer and waits
	end_gpu_windowless_frame()
	green: [16][4]u8
	for &pixel in green do pixel = {0, 255, 0, 255}
	update_texture(texture, &green)
	begin_gpu_windowless_frame({SIZE, SIZE})
	whole := draw_texture(&after, texture)
	testing.expectf(t, read_pixel(whole, 5, 1) == {0, 255, 0} && read_pixel(whole, 12, 12) == {0, 255, 0}, "updated whole between frames: %v and %v, want green", read_pixel(whole, 5, 1), read_pixel(whole, 12, 12))
}

/*An 8x8 texture with mipmaps drawn one pixel across samples its smallest level, which a whole update makes again*/
@(test)
update_texture_remakes_a_textures_mipmaps :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	white: [64][4]u8
	for &pixel in white do pixel = {255, 255, 255, 255}
	texture := create_texture_from_pixels(&white, 8, 8, .LINEAR, mipmaps = true)
	defer destroy_texture(texture)
	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	blue: [64][4]u8
	for &pixel in blue do pixel = {0, 0, 255, 255}
	update_texture(texture, &blue)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_texture_rectangle(texture, {0, 0, 0}, {1, 1}, pivot = {0, 0}) // pixel (8, 7)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)
	testing.expectf(t, read_pixel(pixels, 8, 7) == {0, 0, 255}, "the smallest level: %v, want blue", read_pixel(pixels, 8, 7))
}

/*
	A triangle over the bottom left half, copied, then updated in place to a square of twice the vertices with u32 indices: the
	copy draws the square, so the copy follows the update, and the buffers it replaced wait out the frame on the retired list
*/
@(test)
update_mesh_grows_a_mesh_and_every_copy_draws_it :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return
	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	square := square_vertices({0, 0, 1, 1})
	mesh := create_mesh(square[:3], []u16{0, 1, 3})
	defer destroy_mesh(mesh)
	copied := mesh

	retired := len(mbi.gpu.retired)
	red := square_vertices({1, 0, 0, 1})
	update_mesh(&mesh, red[:], []u32{0, 1, 2, 0, 2, 3})
	testing.expectf(t, len(mbi.gpu.retired) == retired + 2, "%v objects retired by the update, want the two buffers", len(mbi.gpu.retired) - retired)

	render_target_start(&target, [4]f32{1, 1, 1, 1})
	camera_start(create_screen_camera(SIZE))
	render_mesh(copied, cull = .NONE)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)
	testing.expectf(t, read_pixel(pixels, 2, 13) == {255, 0, 0}, "inside the old triangle: %v, want red", read_pixel(pixels, 2, 13))
	testing.expectf(t, read_pixel(pixels, 13, 2) == {255, 0, 0}, "outside the old triangle: %v, want red", read_pixel(pixels, 13, 2))
}

/*
	70,004 vertices, all at one point but the last four, which make a square over the target. Only u32 indices reach them: cut to
	16 bits they would name vertices 4,464 to 4,467, all at the point, and nothing would show
*/
@(test)
a_mesh_with_u32_indices_draws_past_65536_vertices :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return
	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)

	count :: 70004
	square := square_vertices({0, 1, 0, 1})
	vertices := make([]Vertex, count, context.temp_allocator)
	lit := make([]Lit_Vertex, count, context.temp_allocator)
	for &vertex in vertices do vertex.position = {100, 100, 0}
	for corner in 0 ..< 4 do vertices[count - 4 + corner] = square[corner]
	for vertex, index in vertices do lit[index] = {vertex = vertex, normal = {0, 0, 1}}
	last := u32(count - 4)
	indices := []u32{last, last + 1, last + 2, last, last + 2, last + 3}

	mesh := create_mesh(vertices, indices)
	defer destroy_mesh(mesh)
	model := create_model_from_mesh(lit, indices)
	defer destroy_model(model)

	for model_drawn in ([2]bool{false, true}) {
		render_target_start(&target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(SIZE))
		if model_drawn do render_model(model, [3]f32{0, 0, 0})
		else do render_mesh(mesh, cull = .NONE)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target, context.temp_allocator)
		testing.expectf(t, read_pixel(pixels, 8, 8) == {0, 255, 0}, "model %v: %v, want green", model_drawn, read_pixel(pixels, 8, 8))
	}
}

/*
	A glTF primitive of 70,002 corners without normals, split flat (a vertex per corner) and read: the part keeps them all, with
	u32 indices. A .mbm for the handhelds leaves it out
*/
@(test)
a_gltf_primitive_past_65536_vertices_is_kept_with_u32_indices :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	count :: 70002
	positions := make([][3]f32, count, context.temp_allocator)
	for &position, index in positions do position = {f32(index % 300), f32(index / 300), 0}
	encoded := base64.encode(mem.slice_to_bytes(positions), allocator = context.temp_allocator)
	byte_length := count * size_of([3]f32)
	json := fmt.tprintf(
		`{{"asset":{{"version":"2.0"}},"scene":0,"scenes":[{{"nodes":[0]}}],"nodes":[{{"mesh":0}}],"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"mode":4}}]}}],` +
		`"accessors":[{{"bufferView":0,"componentType":5126,"count":%v,"type":"VEC3","min":[0,0,0],"max":[299,233,0]}}],` +
		`"bufferViews":[{{"buffer":0,"byteLength":%v}}],"buffers":[{{"byteLength":%v,"uri":"data:application/octet-stream;base64,%v"}}]}}`,
		count, byte_length, byte_length, encoded,
	)
	directory, directory_error := os.temp_directory(context.temp_allocator)
	if !testing.expect(t, directory_error == nil, "no temp directory") do return
	path := strings.concatenate({directory, "/matchbox_wide_primitive_test.gltf"}, context.temp_allocator)
	if !testing.expect(t, os.write_entire_file(path, transmute([]u8)json) == nil, "could not write the test glTF") do return
	defer os.remove(path)

	data, read_ok := read_gltf_model(path)
	defer destroy_model_data(data)
	if !testing.expect(t, read_ok, "the glTF did not read") do return
	if !testing.expect_value(t, len(data.parts), 1) do return
	testing.expect_value(t, len(data.parts[0].vertices), count)
	testing.expect_value(t, len(data.parts[0].wide_indices), count)
	testing.expect_value(t, len(data.parts[0].indices), 0)
	testing.expect_value(t, data.parts[0].wide_indices[count - 1], u32(count - 1))

	packed := write_model_file(data, {})
	defer delete(packed)
	read, file_ok, problem := read_model_file(packed)
	defer destroy_model_data(read)
	testing.expectf(t, file_ok, "the .mbm did not read: %v", problem)
	testing.expect_value(t, len(read.parts), 0)
}

/*update_texture on a render target's own texture: the target reads back with the region changed, and a draw of it samples the change*/
@(test)
update_texture_changes_a_render_targets_own_texture :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{1, 0, 0, 1})
	render_target_end()

	// A 4x2 green block at (2, 3)
	green: [8][4]u8
	for &pixel in green do pixel = {0, 255, 0, 255}
	update_texture(target.texture, &green, {2, 3, 4, 2})
	own := read_render_target_pixels(target, context.temp_allocator)
	testing.expectf(t, read_pixel(own, 2, 3) == {0, 255, 0} && read_pixel(own, 5, 4) == {0, 255, 0}, "inside the region: %v %v, want green", read_pixel(own, 2, 3), read_pixel(own, 5, 4))
	testing.expectf(t, read_pixel(own, 1, 3) == {255, 0, 0} && read_pixel(own, 6, 4) == {255, 0, 0} && read_pixel(own, 2, 5) == {255, 0, 0}, "outside the region: %v %v %v, want red", read_pixel(own, 1, 3), read_pixel(own, 6, 4), read_pixel(own, 2, 5))

	// Drawn into another target, it samples the update; then the target is drawn into again, over the update
	other := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&other)
	drawn := draw_texture(&other, target.texture)
	testing.expectf(t, read_pixel(drawn, 3, 4) == {0, 255, 0} && read_pixel(drawn, 10, 10) == {255, 0, 0}, "drawn: %v %v, want green and red", read_pixel(drawn, 3, 4), read_pixel(drawn, 10, 10))
	render_target_start(&target, [4]f32{0, 0, 1, 1})
	render_target_end()
	again := read_render_target_pixels(target, context.temp_allocator)
	testing.expectf(t, read_pixel(again, 3, 4) == {0, 0, 255}, "cleared again: %v, want blue", read_pixel(again, 3, 4))

	// update_gpu_texture's guard goes by the texture's format: an RGBA16F target's is one it refuses (a stop can't be caught in a test)
	hdr := create_render_target({width = SIZE, height = SIZE, no_depth = true, format = .RGBA16F})
	defer destroy_render_target(&hdr)
	testing.expect_value(t, mbi.gpu.core.GetTextureDesc(hdr.texture.gpu_texture).format, nri.Format.RGBA16_SFLOAT)
}

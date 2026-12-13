#+build windows

package matchbox

import "core:log"
import "core:math/linalg"
import "core:sync"
import "core:testing"
import nri "nri"

/*
	One frame drawn on every graphics API NRI can open here, read back and compared, so a backend that drifts from the
	others fails a test instead of being found by eye.

	The frame covers what the pixel tests check one at a time: a multisampled render target, a lit mesh, a shadow, a
	skybox, flat 2D shapes, and the target drawn back into the frame through a screen camera; then down the frame's two
	sides an RGBA16F target and a depth texture, each drawn back the same way
*/

@(private="file")
Comparison_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool, // WARP; Vulkan has no software adapter on Windows, so it runs on the GPU
	name:string,
}

@(test)
every_graphics_api_draws_the_same_frame :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)

	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)

	saved_backend := mbi.backend
	saved_opaque, saved_transparent := mbi.opaque_items, mbi.transparent_items
	saved_camera_active, saved_target_state := mbi.camera_active, mbi.render_target_state
	saved_lighting, saved_culling, saved_window := mbi.lighting, mbi.view_culling, mbi.window_size
	defer {
		mbi.backend = saved_backend
		mbi.opaque_items, mbi.transparent_items = saved_opaque, saved_transparent
		mbi.camera_active, mbi.render_target_state = saved_camera_active, saved_target_state
		mbi.lighting, mbi.view_culling, mbi.window_size = saved_lighting, saved_culling, saved_window
	}

	apis := [?]Comparison_Api{
		{.D3D12, true, "D3D12 on WARP"},
		{.D3D11, true, "D3D11 on WARP"},
		{.VK, false, "Vulkan on the GPU"},
	}
	size :: 48 // small enough for WARP to draw quickly, big enough for the cube, its shadow and the sky to cover many pixels
	first:[]u8
	first_name:string
	drawn := 0
	for entry in apis {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.view_culling = {}
		mbi.render_target_state = {} // what render_start clears each frame: the last API's frame drew to the screen
		mbi.window_size = {size, size}
		if !start_test_gpu({size, size}, entry.api, entry.software) {
			// A machine without the API (Vulkan with no driver) has nothing to compare; not a failure
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		pixels := draw_comparison_frame(size)
		stop_test_gpu()
		drawn += 1

		if first == nil {
			first, first_name = pixels, entry.name
			continue
		}
		// Both ways round: a pixel only one of them drew would pass in one direction
		worst, outside := compare_frame_pixels(first, pixels, int(size))
		worst_back, outside_back := compare_frame_pixels(pixels, first, int(size))
		testing.expectf(t, outside == 0 && outside_back == 0,
			"%v drew a different frame from %v: %v and %v pixels outside their neighbours, by up to %v and %v levels",
			entry.name, first_name, outside, outside_back, worst, worst_back)
		delete(pixels)
	}
	delete(first)
	testing.expectf(t, drawn >= 2, "only %v API started: nothing was compared", drawn)
}

/*The frame each API draws. It returns the window's pixels, allocated with the context allocator*/
@(private="file")
draw_comparison_frame :: proc(size:i32) -> []u8 {
	sun := create_directional_light({1, -2, 0.5})
	sun.casts_shadow = true
	set_lights({sun})
	set_lighting({enabled = true, ambient = {0.2, 0.2, 0.2, 1}, shadow = {resolution = 256}})
	defer set_lighting({})

	faces:[6][16][4]u8
	colors := [6][4]u8{{200, 40, 40, 255}, {40, 200, 40, 255}, {40, 40, 200, 255}, {200, 200, 40, 255}, {200, 40, 200, 255}, {40, 200, 200, 255}}
	pointers:[6]rawptr
	for &face, index in faces {
		for &pixel in face do pixel = colors[index]
		pointers[index] = &face
	}
	sky := create_skybox_cubemap(pointers, 4)
	defer destroy_skybox(sky)

	floor_vertices, floor_indices := create_plane_geometry(20, context.temp_allocator)
	floor := create_lit_mesh(floor_vertices, floor_indices)
	defer destroy_mesh(floor)
	cube_vertices, cube_indices := create_cube_geometry(1, true, context.temp_allocator)
	cube := create_lit_mesh(cube_vertices, cube_indices)
	defer destroy_mesh(cube)

	// 32 square, as before the frame grew to 48 for the side panels: drawn at 48 and shrunk into 24x32, its edges alias and
	// Vulkan on the GPU moved 3 pixels past the comparison's allowance
	target := create_render_target({width = 32, height = 32, samples = 4})
	defer destroy_render_target(&target)

	render_target_start(&target, [4]f32{0.1, 0.1, 0.3, 1})
	camera_start(create_camera_3d({3, 2.5, 4}, {0, 0.3, 0}, 50))
	render_skybox(sky)
	set_shadow_casting(false)
	render_mesh(floor)
	set_shadow_casting(true)
	render_mesh(cube, linalg.matrix4_translate_f32({0, 0.6, 0}))
	// Instanced copies, read from a second vertex stream that each API binds its own way (instancing_windows.odin)
	render_mesh_instanced(cube, {linalg.matrix4_translate_f32({-1.5, 0.3, 1}) * linalg.matrix4_scale_f32(0.5), linalg.matrix4_translate_f32({1.5, 0.3, -1}) * linalg.matrix4_scale_f32(0.5)}, tints = {{1, 0.3, 0.3, 1}, {0.3, 0.3, 1, 1}})
	set_shadow_casting(false)
	camera_end()
	render_target_end()

	// An RGBA16F target cleared above 1 and drawn back dimmed, so a target that clamped would show darker: both colours are
	// sRGB, so it holds {25.3, 4.95, 0.214} and the tint is 0.0508, putting green at 0.25 (byte 137; clamped, 63). And the
	// depth of a target with depth_texture, in red. Both see the cube from the same camera
	view := create_camera_3d({3, 2.5, 4}, {0, 0.3, 0}, 50)
	bright := create_render_target({width = 8, height = size, format = .RGBA16F})
	defer destroy_render_target(&bright)
	render_target_start(&bright, [4]f32{4, 2, 0.5, 1})
	camera_start(view)
	render_mesh(cube, linalg.matrix4_translate_f32({0, 0.6, 0}))
	camera_end()
	render_target_end()
	deep := create_render_target({width = 8, height = size, depth_texture = true})
	defer destroy_render_target(&deep)
	render_target_start(&deep, [4]f32{0, 0, 0, 1})
	camera_start(view)
	render_mesh(floor)
	render_mesh(cube, linalg.matrix4_translate_f32({0, 0.6, 0}))
	camera_end()
	render_target_end()

	// The frame: a clear, the target drawn into the middle, flat shapes over it, and the two targets down the sides
	clear_background({0.9, 0.5, 0.1, 1})
	camera_start(create_screen_camera(f32(size)))
	render_texture_rectangle(bright.texture, {-24, -24, 0}, {8, 48}, tint = {0.25, 0.25, 0.25, 1}, pivot = {0, 0})
	render_texture_rectangle(deep.depth, {16, -24, 0}, {8, 48}, pivot = {0, 0})
	render_texture_rectangle(target.texture, {-16, -16, 0}, {24, 32}, pivot = {0, 0})
	render_rectangle({10, -8, 0}, {8, 8}, {0.2, 0.8, 0.3, 1})
	render_rectangle({10, 8, 0}, {6, 10}, {0.8, 0.2, 0.6, 0.5}, rotation = 0.4)
	for index in 0 ..< 4 do render_rectangle({f32(index) * 3 + 6, 13, 0}, {2, 2}, {0.2, 0.3 + f32(index) * 0.2, 0.9, 1}) // one batched draw
	camera_end()

	pixels, _ := read_window_pixels()
	return pixels
}

/*
	How many pixels of `drawn` fall outside the range of `reference` around them, and by how much at most.

	The obvious comparison, pixel against pixel, fails between WARP and a GPU: they rasterise the same triangle edge a
	pixel apart now and then, and the MSAA coverage of an edge pixel differs (measured: 61 pixels of this frame, up to
	93 levels, all on edges; without MSAA, 11 pixels by up to 207). So a pixel passes when each channel lies within the
	lowest and highest of the reference's 3x3 neighbourhood, 2 levels either side for rounding. That allows an edge to
	move by one pixel and nothing else. Measured on 2026-12-07: Vulkan on an RTX 5080 against D3D12 on WARP is within 1
	level everywhere, both ways round; the frame moved two pixels sideways puts 219 pixels outside, and a patch of the
	cube 60 levels too bright puts 23 outside. D3D11 on WARP matches D3D12 on WARP byte for byte
*/
@(private="file")
compare_frame_pixels :: proc(reference, drawn:[]u8, size:int) -> (worst:int, outside:int) {
	if len(reference) != len(drawn) || len(reference) != size * size * 4 do return 255, size * size
	for y in 0 ..< size {
		for x in 0 ..< size {
			largest := 0
			for channel in 0 ..< 4 {
				lowest, highest := 255, 0
				for near_y in max(y - 1, 0) ..= min(y + 1, size - 1) {
					for near_x in max(x - 1, 0) ..= min(x + 1, size - 1) {
						value := int(reference[(near_y * size + near_x) * 4 + channel])
						lowest, highest = min(lowest, value), max(highest, value)
					}
				}
				value := int(drawn[(y * size + x) * 4 + channel])
				largest = max(largest, lowest - value, value - highest)
			}
			worst = max(worst, largest)
			if largest > 2 do outside += 1
		}
	}
	return
}

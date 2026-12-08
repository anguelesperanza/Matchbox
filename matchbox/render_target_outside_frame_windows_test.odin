#+build windows

package matchbox

import "core:log"
import "core:math/linalg"
import "core:slice"
import "core:sync"
import "core:testing"
import nri "nri"

/*
	Render targets drawn outside a frame (render_target.odin), on every API NRI opens here: drawn before the frame and
	sampled in it with no frame between, drawn after it and read back, and a lit, shadowed scene that must come out the
	same as when drawn inside a frame. The targets are sent without waiting, so a missing order between submissions
	would show as the frame sampling an empty texture
*/

@(private="file")
Outside_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(test)
a_target_drawn_outside_a_frame_is_ready_in_the_next_one :: proc(t:^testing.T) {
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

	apis := [?]Outside_Api{
		{.D3D12, true, "D3D12 on WARP"},
		{.D3D11, true, "D3D11 on WARP"},
		{.VK, false, "Vulkan on the GPU"},
	}
	for entry in apis {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.view_culling = {}
		mbi.render_target_state = {}
		mbi.window_size = {16, 8, 0, 0}
		if !start_test_gpu({16, 8}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_outside_frame(t, entry.name)
		stop_test_gpu()
	}
}

@(private="file")
check_outside_frame :: proc(t:^testing.T, name:string) {
	// start_test_gpu opens a frame; this test wants the time between frames
	end_gpu_windowless_frame()

	quarters := create_render_target({width = 8, height = 4, no_depth = true})
	defer destroy_render_target(&quarters)
	draw_quarters :: proc(target:^Render_Target, top_left:[4]f32) {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(4)) // one unit a pixel
		render_rectangle({-2, 1, 0}, {4, 2}, top_left)
		render_rectangle({2, -1, 0}, {4, 2}, {0, 0, 1, 1}) // bottom right: blue
		camera_end()
		render_target_end()
	}

	// Several in a row, more than there are frame slots, so each waits for the slot two submissions back
	for _ in 0 ..< 4 do draw_quarters(&quarters, {0, 1, 0, 1})
	draw_quarters(&quarters, {1, 0, 0, 1}) // the last one wins: red
	testing.expectf(t, mbi.gpu.recording.active == false, "%v: the target's recording was left open", name)
	testing.expectf(t, mbi.render_target_state.own_recording == false, "%v: own_recording was left set", name)

	// A lit, shadowed scene outside a frame, to match against the same one inside it
	sun := create_directional_light({1, -1, 0})
	sun.specular = {}
	sun.casts_shadow = true
	set_lights({sun})
	set_lighting({enabled = true, shadow = {resolution = 512}})
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)
	small_vertices, small_indices := create_plane_geometry(1, context.temp_allocator)
	caster := create_lit_mesh(small_vertices, small_indices)
	defer destroy_mesh(caster)
	draw_lit :: proc(target:^Render_Target, floor, caster:Mesh) {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(false)
		render_mesh(floor)
		set_shadow_casting(true)
		render_mesh(caster, linalg.matrix4_translate_f32({-2, 2, 0}), cull = .NONE)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
	}
	outside := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&outside)
	inside := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&inside)
	draw_lit(&outside, floor, caster)

	// The frame: the quarters, drawn before it, scaled x2 over the whole of it
	begin_gpu_windowless_frame({16, 8})
	render_upscaled_target(quarters, .INTEGER)
	draw_lit(&inside, floor, caster)
	frame, _ := read_window_pixels(context.temp_allocator)
	testing.expectf(t, frame_pixel(frame, 16, 0, 0) == {255, 0, 0, 255}, "%v: top left is %v, wanted red", name, frame_pixel(frame, 16, 0, 0))
	testing.expectf(t, frame_pixel(frame, 16, 15, 7) == {0, 0, 255, 255}, "%v: bottom right is %v, wanted blue", name, frame_pixel(frame, 16, 15, 7))
	testing.expectf(t, frame_pixel(frame, 16, 15, 0) == {0, 0, 0, 255}, "%v: top right is %v, wanted the clear colour", name, frame_pixel(frame, 16, 15, 0))
	inside_pixels := slice.clone(read_render_target_pixels(inside, context.temp_allocator), context.temp_allocator)
	end_gpu_windowless_frame()

	outside_pixels := read_render_target_pixels(outside, context.temp_allocator)
	testing.expectf(t, slice.equal(outside_pixels, inside_pixels), "%v: the lit scene outside a frame differs from inside one", name)
	// It is lit and shadowed, not blank: the middle is in the caster's shadow, the corner is not
	testing.expectf(t, frame_pixel(outside_pixels, 8, 4, 4).x <= 3, "%v: the middle should be in shadow: %v", name, frame_pixel(outside_pixels, 8, 4, 4))
	testing.expectf(t, frame_pixel(outside_pixels, 8, 1, 1).x > 100, "%v: the corner should be lit: %v", name, frame_pixel(outside_pixels, 8, 1, 1))

	// After the frame, as after render_end, and read straight back
	draw_quarters(&quarters, {1, 1, 0, 1})
	after := read_render_target_pixels(quarters, context.temp_allocator)
	testing.expectf(t, frame_pixel(after, 8, 0, 0) == {255, 255, 0, 255}, "%v: after the frame, top left is %v, wanted yellow", name, frame_pixel(after, 8, 0, 0))

	// stop_test_gpu ends a frame; give it one to end
	begin_gpu_windowless_frame({16, 8})
}

@(private="file")
frame_pixel :: proc(pixels:[]u8, width, x, y:int) -> [4]u8 {
	offset := (y * width + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

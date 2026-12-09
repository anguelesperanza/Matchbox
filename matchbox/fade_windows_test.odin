#+build windows

package matchbox

/*
	render_model's `fade` on WARP: a red square over a blue floor, seen from above. The stipple is checked pixel by pixel against the
	4 x 4 Bayer matrix mbsc writes, so a pattern drawn the wrong way round or offset by a pixel fails, and the shadow is checked with
	the square faded out entirely
*/

import "core:log"
import "core:sync"

import "nri"
import "core:testing"

@(private = "file")
SIZE :: 32

// mbsc's mbs_fade_pattern, row by row: a pixel is left out when fade > (pattern + 0.5) / 16
@(private = "file")
PATTERN := [4][4]int{{0, 8, 2, 10}, {12, 4, 14, 6}, {3, 11, 1, 9}, {15, 7, 13, 5}}

@(private = "file")
Fade_Scene :: struct {
	target: Render_Target,
	floor:  Mesh,
	square: Model,
}

@(private = "file")
draw_faded :: proc(scene:^Fade_Scene, fade:f32, with_square := true) -> []u8 {
	render_target_start(&scene.target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
	set_shadow_casting(false)
	render_mesh(scene.floor, tint = {0, 0, 1, 1})
	set_shadow_casting(true)
	if with_square do render_model_at(scene.square, {0, 1, 0}, {1, 0, 0, 1}, fade)
	set_shadow_casting(false)
	camera_end()
	render_target_end()
	return read_render_target_pixels(scene.target, context.temp_allocator)
}

@(private = "file")
pixel_at :: proc(pixels:[]u8, x, y:int) -> [4]u8 {
	offset := (y * SIZE + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

@(test)
a_faded_model_is_a_screen_door_and_keeps_its_shadow :: proc(t:^testing.T) {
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
	// Every API, as the dither is integer maths each backend's compiler handles its own way
	for entry in ([3]struct{api:nri.GraphicsAPIEnum, software:bool, name:string}{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items, mbi.render_target_state = {}, {}, {}
		if !start_test_gpu({SIZE, SIZE}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_fade(t, entry.name)
		stop_test_gpu()
	}
}

@(private = "file")
check_fade :: proc(t:^testing.T, name:string) {
	scene:Fade_Scene
	scene.target = create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&scene.target)
	floor_vertices, floor_indices := create_plane_geometry(40, context.temp_allocator)
	scene.floor = create_lit_mesh(floor_vertices, floor_indices)
	defer destroy_mesh(scene.floor)
	square_vertices, square_indices := create_plane_geometry(4, context.temp_allocator)
	scene.square = create_model_from_mesh(square_vertices, square_indices)
	defer destroy_model(scene.square)

	// Unlit: the colours as they are
	set_lighting({})
	whole := draw_faded(&scene, 0)
	gone := draw_faded(&scene, 1)
	half := draw_faded(&scene, 0.5)
	quarter := draw_faded(&scene, 0.25)
	red := [4]u8{255, 0, 0, 255}
	blue := [4]u8{0, 0, 255, 255}
	wrong_whole, wrong_gone, wrong_half, wrong_quarter, half_red, quarter_red := 0, 0, 0, 0, 0, 0
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			if pixel_at(whole, x, y) != red do wrong_whole += 1
			// Behind a square faded out the floor shows, through its depth as much as its colour
			if pixel_at(gone, x, y) != blue do wrong_gone += 1
			threshold := (f32(PATTERN[y % 4][x % 4]) + 0.5) / 16
			if pixel_at(half, x, y) != (blue if 0.5 > threshold else red) do wrong_half += 1
			if pixel_at(quarter, x, y) != (blue if 0.25 > threshold else red) do wrong_quarter += 1
			if pixel_at(half, x, y) == red do half_red += 1
			if pixel_at(quarter, x, y) == red do quarter_red += 1
		}
	}
	testing.expectf(t, wrong_whole == 0, "%v: fade 0 left %d pixels not red", name, wrong_whole)
	testing.expectf(t, wrong_gone == 0, "%v: fade 1 left %d pixels not the floor", name, wrong_gone)
	testing.expectf(t, wrong_half == 0, "%v: fade 0.5 put %d pixels off the pattern", name, wrong_half)
	testing.expectf(t, wrong_quarter == 0, "%v: fade 0.25 put %d pixels off the pattern", name, wrong_quarter)
	testing.expectf(t, half_red == SIZE * SIZE / 2 && quarter_red == SIZE * SIZE * 3 / 4, "%v: %d and %d pixels red at 0.5 and 0.25", name, half_red, quarter_red)

	// Lit, under a sun straight above: the square faded out entirely still shades the floor's middle as it did whole
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	sun := create_directional_light({0, -1, 0})
	sun.specular = {}
	sun.casts_shadow = true
	set_lights({sun})
	open := pixel_at(draw_faded(&scene, 0, with_square = false), SIZE / 2, SIZE / 2).b
	shaded := pixel_at(draw_faded(&scene, 1), SIZE / 2, SIZE / 2).b
	testing.expectf(t, open > 100, "%v: the floor in the open is %v", name, open)
	testing.expectf(t, shaded <= 3, "%v: the floor under a faded-out square is %v: its shadow went with it", name, shaded)
}

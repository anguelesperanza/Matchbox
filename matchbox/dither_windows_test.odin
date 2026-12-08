#+build windows

package matchbox

/*
	Dithering drawn: a floor under a flat ambient whose colour is halfway between two of the screen's steps, 40.5 of 255 in sRGB. Without it
	every pixel rounds the same way; with it they split between 40 and 41, about half each, and none goes further. Drawn on each API NRI has
*/

import "core:log"
import "core:slice"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
Dither_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(private = "file")
SIDE :: 32

@(test)
dithering_splits_a_colour_between_the_steps_either_side :: proc(t:^testing.T) {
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

	for entry in ([3]Dither_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({SIDE, SIDE}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_dither(t, entry.name)
		stop_test_gpu()
	}
}

@(private = "file")
check_dither :: proc(t:^testing.T, name:string) {
	target := create_render_target({width = SIDE, height = SIDE})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)

	draw :: proc(target:^Render_Target, floor:Mesh, dither:bool) -> []u8 {
		set_lights({})
		// Colours are given in sRGB, as the screen stores them, so this is 40.5 of its steps
		set_lighting({enabled = true, ambient = {40.5 / 255, 40.5 / 255, 40.5 / 255, 1}, dither = dither})
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(floor)
		camera_end()
		render_target_end()
		return slice.clone(read_render_target_pixels(target^, context.temp_allocator))
	}

	plain := draw(&target, floor, false)
	defer delete(plain)
	dithered := draw(&target, floor, true)
	defer delete(dithered)

	plain_values: [256]int
	dithered_values: [256]int
	for index in 0 ..< SIDE * SIDE {
		plain_values[plain[index * 4]] += 1
		dithered_values[dithered[index * 4]] += 1
	}
	plain_kinds := 0
	for count in plain_values do if count > 0 do plain_kinds += 1
	testing.expectf(t, plain_kinds == 1 && (plain_values[40] == SIDE * SIDE || plain_values[41] == SIDE * SIDE), "%v: without dithering the floor took %d values", name, plain_kinds)
	low, high := dithered_values[40], dithered_values[41]
	testing.expectf(t, low + high == SIDE * SIDE, "%v: with dithering %d pixels were not 40 or 41", name, SIDE * SIDE - low - high)
	// Half each, give or take: the nudge is spread evenly over a step, so a colour halfway lands either side as often
	testing.expectf(t, low > SIDE * SIDE / 3 && high > SIDE * SIDE / 3, "%v: with dithering %d pixels were 40 and %d were 41", name, low, high)
}

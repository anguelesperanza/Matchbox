#+build windows

package matchbox

/*
	Ambient occlusion drawn: a cube on a floor under a white ambient, seen from above and in front. With it off every lit pixel is the
	same white, since a flat ambient does not care which way a surface faces. With it on the floor where it meets the cube darkens, the
	floor far from it does not, and a sun's light is left alone. Drawn on each API NRI has
*/

import "core:log"
import "core:math/linalg"
import "core:slice"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
Occlusion_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(private = "file")
SIZE :: 128

@(test)
ambient_occlusion_darkens_only_the_ambient_where_things_meet :: proc(t:^testing.T) {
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

	for entry in ([3]Occlusion_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({SIZE, SIZE}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_ambient_occlusion(t, entry.name)
		stop_test_gpu()
	}
}

@(private = "file")
check_ambient_occlusion :: proc(t:^testing.T, name:string) {
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	floor_vertices, floor_indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(floor_vertices, floor_indices)
	defer destroy_mesh(floor)
	cube_vertices, cube_indices := create_cube_geometry(1, false, context.temp_allocator)
	cube := create_lit_mesh(cube_vertices, cube_indices)
	defer destroy_mesh(cube)

	// The pixels are copied out of the temp allocator, which the frame's end resets, so one picture outlives the next draw
	draw :: proc(target:^Render_Target, floor, cube:Mesh) -> []u8 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 3}, {0, 0, 0}, 50))
		render_mesh(floor)
		render_mesh(cube, linalg.matrix4_translate_f32({0, 0.5, 0}))
		camera_end()
		render_target_end()
		return slice.clone(read_render_target_pixels(target^, context.temp_allocator))
	}
	red :: proc(pixels:[]u8, x, y:int) -> int {
		return int(pixels[(y * SIZE + x) * 4])
	}

	set_lights({})
	set_lighting({enabled = true, ambient = {1, 1, 1, 1}})
	plain := draw(&target, floor, cube)
	defer delete(plain)
	set_lighting({enabled = true, ambient = {1, 1, 1, 1}, ambient_occlusion = {enabled = true}})
	occluded := draw(&target, floor, cube)
	defer delete(occluded)

	// Off: the whole picture is the ambient's white. On: the darkest pixel is where the cube meets the floor, which is below the middle of
	// the picture (the base's front edge is nearer the camera than the middle of the floor), so a map read upside down would miss it
	darkest, darkest_row := 255, -1
	for y in 0 ..< SIZE do for x in 0 ..< SIZE {
		testing.expectf(t, red(plain, x, y) >= 253, "%v: without occlusion (%d, %d) is %d, not white", name, x, y, red(plain, x, y))
		if red(occluded, x, y) < darkest do darkest, darkest_row = red(occluded, x, y), y
	}
	// The target is sRGB: 225 is about 0.75 of the ambient. A 90 degree corner hides half the sky from a point in it, and the pixels next
	// to the base are a little way out of it and blurred with their neighbours, so a quarter darker is what a working map gives here
	testing.expectf(t, darkest <= 225, "%v: the darkest pixel with occlusion on is %d; the cube's base should be darker", name, darkest)
	testing.expectf(t, darkest_row >= SIZE / 2, "%v: the darkest pixel is on row %d, above the cube's base", name, darkest_row)
	// The floor in the bottom corners is two units from the cube, four times the radius: nothing hides it
	testing.expectf(t, red(occluded, 1, SIZE - 2) >= 250 && red(occluded, SIZE - 2, SIZE - 2) >= 250, "%v: the open floor darkened to %d and %d", name, red(occluded, 1, SIZE - 2), red(occluded, SIZE - 2, SIZE - 2))

	// A sun and no ambient: the occlusion has nothing to darken, so on and off draw the same
	sun := create_directional_light({0.3, -1, -0.2})
	sun.specular = {}
	set_lights({sun})
	set_lighting({enabled = true})
	sunlit := draw(&target, floor, cube)
	defer delete(sunlit)
	set_lighting({enabled = true, ambient_occlusion = {enabled = true}})
	sunlit_occluded := draw(&target, floor, cube)
	defer delete(sunlit_occluded)
	worst := 0
	for index in 0 ..< len(sunlit) do worst = max(worst, abs(int(sunlit[index]) - int(sunlit_occluded[index])))
	testing.expectf(t, worst <= 1, "%v: under a sun alone occlusion changed a pixel by %d", name, worst)
	set_lights({})
}

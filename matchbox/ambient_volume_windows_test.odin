#+build windows

package matchbox

/*
	Ambient volumes: a lit plane in a scene with no light, half of it inside a box of orange ambient. The half inside
	shows the volume's colour and the other half stays black. Drawn on each API NRI has
*/

import "core:log"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
Volume_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(test)
an_ambient_volume_lights_only_what_is_inside_it :: proc(t:^testing.T) {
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

	for entry in ([3]Volume_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({8, 8}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check_ambient_volume(t, entry.name)
		stop_test_gpu()
	}
}

@(private = "file")
check_ambient_volume :: proc(t:^testing.T, name:string) {
	set_lights({})
	set_lighting({enabled = true}) // no ambient and no lights: only the volume lights anything
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(4, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)

	draw :: proc(target:^Render_Target, plane:Mesh) -> []u8 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(plane)
		camera_end()
		render_target_end()
		return read_render_target_pixels(target^, context.temp_allocator)
	}
	pixel :: proc(pixels:[]u8, x:int) -> [4]u8 {
		at := (4 * 8 + x) * 4
		return {pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3]}
	}
	near :: proc(a, b:[4]u8) -> bool {
		for channel in 0 ..< 4 do if abs(int(a[channel]) - int(b[channel])) > 2 do return false
		return true
	}
	black := [4]u8{0, 0, 0, 255}
	orange := [4]u8{255, 128, 0, 255} // sRGB (1, 0.5, 0) decoded for the shader and encoded again by the target

	testing.expectf(t, pixel(draw(&target, plane), 4) == black, "%v: with no volume the plane should be black", name)

	// The box holds the half of the plane at negative x; the plane is at y = 0, and the point is looked up 0.1 above it
	set_ambient_volumes({{minimum = {-3, -1, -3}, maximum = {0, 1, 3}, color = {1, 0.5, 0, 1}}})
	halves := draw(&target, plane)
	left, right := pixel(halves, 1), pixel(halves, 6)
	inside_left := near(left, orange) && right == black
	inside_right := near(right, orange) && left == black
	testing.expectf(t, inside_left || inside_right, "%v: the halves gave %v and %v; one should be %v and the other black", name, left, right, orange)

	// Where two boxes hold a point, the first in the list counts
	set_ambient_volumes({{minimum = {-3, -1, -3}, maximum = {3, 1, 3}, color = {0, 0, 1, 1}}, {minimum = {-3, -1, -3}, maximum = {3, 1, 3}, color = {1, 0.5, 0, 1}}})
	first := pixel(draw(&target, plane), 4)
	testing.expectf(t, near(first, {0, 0, 255, 255}), "%v: overlapping boxes gave %v, wanted the first one's blue", name, first)

	// Above the box, the lookup misses it
	set_ambient_volumes({{minimum = {-3, -1, -3}, maximum = {3, -0.2, 3}, color = {1, 0.5, 0, 1}}})
	testing.expectf(t, pixel(draw(&target, plane), 4) == black, "%v: a box below the plane should light nothing", name)
	set_ambient_volumes({})
}

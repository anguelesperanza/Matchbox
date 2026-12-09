#+build windows

package matchbox

/*
	Volumetric fog on WARP: a spot shines straight down across the camera's view, in front of a wall it does not reach and with no ambient,
	so the wall is black but for light the fog scatters out of the beam. On, the middle of the frame glows; off it is black; with a caster
	between the light and the part of the beam the view crosses, that part is in shadow and the glow goes
*/

import "core:math"
import "core:math/linalg"
import "core:sync"
import "core:testing"

@(private = "file")
SIZE :: 16

@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
	lighting:          Lighting_State,
}

@(private = "file")
draw_beam :: proc(target:^Render_Target, wall, lid:Mesh, volumetric:Volumetric_Settings, lidded:bool) -> u8 {
	set_lighting({enabled = true, volumetric = volumetric, shadow = {resolution = 512, radius = 12}})
	beam := create_spot_light({0, 3, -5}, {0, -1, 0}, WHITE, 15, 20)
	beam.specular = {}
	beam.casts_shadow = true
	set_lights({beam})
	render_target_start(target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_3d({0, 0, 0}, {0, 0, -1}, 50))
	set_shadow_casting(false)
	// The wall, standing 10 away facing the camera: the spot points down 5 short of it, so none of its cone reaches it
	render_mesh(wall, linalg.matrix4_translate_f32({0, 0, -10}) * linalg.matrix4_rotate_f32(math.PI / 2, {1, 0, 0}))
	if lidded {
		// A board across the beam half way down, wide enough to cover the cone there: the ray at y = 0 is all below it
		set_shadow_casting(true)
		render_mesh(lid, linalg.matrix4_translate_f32({0, 1.5, -5}), cull = .NONE)
		set_shadow_casting(false)
	}
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target^, context.temp_allocator)
	return pixels[((SIZE / 2) * SIZE + SIZE / 2) * 4]
}

@(test)
volumetric_fog_lights_a_beam_and_its_shadow_cuts_it :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved := Saved_Device{mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.lighting}
	defer {
		mbi.backend, mbi.opaque_items, mbi.transparent_items = saved.backend, saved.opaque_items, saved.transparent_items
		mbi.camera_active, mbi.render_target_state, mbi.lighting = saved.camera_active, saved.state, saved.lighting
	}
	mbi.opaque_items, mbi.transparent_items, mbi.render_target_state = {}, {}, {}
	if !testing.expect(t, start_test_gpu({SIZE, SIZE}), "no D3D12 WARP device") do return
	defer stop_test_gpu()

	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)
	wall_vertices, wall_indices := create_plane_geometry(30, context.temp_allocator)
	wall := create_lit_mesh(wall_vertices, wall_indices)
	defer destroy_mesh(wall)
	lid_vertices, lid_indices := create_plane_geometry(2, context.temp_allocator)
	lid := create_lit_mesh(lid_vertices, lid_indices)
	defer destroy_mesh(lid)

	fog := Volumetric_Settings{enabled = true, density = 0.3}
	off := draw_beam(&target, wall, lid, {}, false)
	on := draw_beam(&target, wall, lid, fog, false)
	shadowed := draw_beam(&target, wall, lid, fog, true)
	brighter := draw_beam(&target, wall, lid, {enabled = true, density = 0.3, intensity = 2}, false)
	// Thicker fog is not brighter here: 0.6 dims the beam 5 units off to exp(-3) of itself, more than it scatters
	thicker := draw_beam(&target, wall, lid, {enabled = true, density = 0.6}, false)
	testing.expectf(t, off == 0, "the wall glowed with no fog: %v", off)
	testing.expectf(t, on > 30, "the beam through fog gave only %v", on)
	testing.expectf(t, shadowed < on / 4, "the beam's shadowed part gave %v against %v lit", shadowed, on)
	testing.expectf(t, brighter > on + 20, "intensity 2 gave %v against %v", brighter, on)
	testing.expectf(t, thicker < on, "twice the density gave %v against %v: the fog in front should hide more than it adds", thicker, on)
}

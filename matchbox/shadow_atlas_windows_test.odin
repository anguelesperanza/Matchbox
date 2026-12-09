#+build windows

package matchbox

/*
	The shadow atlas drawn: a point light's shadow through two faces of its cube, and two casting lights at once, each with its own tile.
	The camera looks straight down on a floor; casters sit out of its middle so the middle pixel is the floor. Drawn on each API NRI has
*/

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
Atlas_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(private = "file")
Atlas_Scene :: struct {
	target:Render_Target,
	floor:Mesh,
	caster:Mesh,
}

// Each caster is drawn at its matrix, casting or not as the flag says, in the group `groups` gives it (none when it is
// shorter); returns the floor's middle pixel's red
@(private = "file")
draw_middle :: proc(scene:^Atlas_Scene, casters:[]matrix[4, 4]f32, casting:[]bool, groups:[]int = nil) -> u8 {
	render_target_start(&scene.target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
	set_shadow_casting(false)
	render_mesh(scene.floor)
	for transform, index in casters {
		set_shadow_casting(casting[index])
		set_shadow_group(groups[index] if index < len(groups) else 0)
		render_mesh(scene.caster, transform, cull = .NONE)
	}
	set_shadow_casting(false)
	set_shadow_group(0)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(scene.target, context.temp_allocator)
	return pixels[(4 * 8 + 4) * 4]
}

@(test)
the_shadow_atlas_draws_on_every_api :: proc(t:^testing.T) {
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

	for entry in ([3]Atlas_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({8, 8}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		scene:Atlas_Scene
		scene.target = create_render_target({width = 8, height = 8})
		vertices, indices := create_plane_geometry(40, context.temp_allocator)
		scene.floor = create_lit_mesh(vertices, indices)
		small_vertices, small_indices := create_plane_geometry(1, context.temp_allocator)
		scene.caster = create_lit_mesh(small_vertices, small_indices)

		check_point_light_faces(t, &scene, entry.name)
		check_two_casting_lights(t, &scene, entry.name)
		check_skip_groups(t, &scene, entry.name)
		check_area_light_shadow(t, &scene, entry.name)
		check_wide_spot_shadow(t, &scene, entry.name)
		check_soft_shadow_edge(t, &scene, entry.name)
		check_thin_wall(t, &scene, entry.name)
		check_no_self_shadow(t, entry.name)
		check_skinned_caster(t, &scene, entry.name)

		destroy_mesh(scene.caster)
		destroy_mesh(scene.floor)
		destroy_render_target(&scene.target)
		stop_test_gpu()
	}
}

/*
	A bulb above and to the left, a flat caster between it and the floor's middle: the floor is below the bulb more than beside it, so the
	-Y face's tile answers. Then a bulb low on the left, a standing caster in the way: the floor is beside it, so +X answers
*/
@(private = "file")
check_point_light_faces :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})

	above := create_point_light({-2, 2.5, 0})
	above.specular = {}
	above.casts_shadow = true
	set_lights({above})
	flat := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1, 1, 0})}
	shadowed := draw_middle(scene, flat, {true})
	lit := draw_middle(scene, flat, {false})
	testing.expectf(t, shadowed <= 3 && lit > 40, "%v: below a bulb (-Y face) the middle was %v shadowed and %v lit", name, shadowed, lit)

	beside := create_point_light({-3, 0.6, 0})
	beside.specular = {}
	beside.casts_shadow = true
	set_lights({beside})
	// The plane turned to stand on its edge, facing the bulb, between x = -1.5 and the light: the ray to the middle crosses it at y = 0.3
	standing := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1.5, 0.5, 0}) * linalg.matrix4_rotate_f32(math.PI / 2, {0, 0, 1})}
	shadowed = draw_middle(scene, standing, {true})
	lit = draw_middle(scene, standing, {false})
	testing.expectf(t, shadowed <= 3 && lit > 20, "%v: beside a bulb (+X face) the middle was %v shadowed and %v lit", name, shadowed, lit)
}

/*
	A bulb on the left and a sun from the right, each with a caster between it and the floor's middle: seven tiles, a 3 x 3 grid. The middle
	is black only when both tiles shadow it, and each caster alone takes away only its own light
*/
@(private = "file")
check_two_casting_lights :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	bulb := create_point_light({-2, 2.5, 0})
	bulb.specular = {}
	bulb.casts_shadow = true
	sun := create_directional_light({-1, -1, 0})
	sun.specular = {}
	sun.casts_shadow = true
	set_lights({bulb, sun})
	casters := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1, 1, 0}), linalg.matrix4_translate_f32({2, 2, 0})}

	both := draw_middle(scene, casters, {true, true})
	neither := draw_middle(scene, casters, {false, false})
	only_bulb_blocked := draw_middle(scene, casters, {true, false})
	only_sun_blocked := draw_middle(scene, casters, {false, true})
	testing.expectf(t, both <= 3, "%v: both lights blocked gave %v", name, both)
	testing.expectf(t, only_bulb_blocked > 20 && only_bulb_blocked < neither, "%v: the sun alone gave %v, both lights %v", name, only_bulb_blocked, neither)
	testing.expectf(t, only_sun_blocked > 20 && only_sun_blocked < neither, "%v: the bulb alone gave %v, both lights %v", name, only_sun_blocked, neither)
}

/*
	A bulb whose caster is in the group it skips shines past it; skipping another group, or none, it is shadowed as before. A sun that skips
	nothing is still shadowed by a caster in a group: the group only says which light it does not cast for
*/
@(private = "file")
check_skip_groups :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	flat := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1, 1, 0})}
	bulb := create_point_light({-2, 2.5, 0})
	bulb.specular = {}
	bulb.casts_shadow = true
	for skip in ([3]int{0, 3, 7}) {
		bulb.skip_shadow_group = skip
		set_lights({bulb})
		middle := draw_middle(scene, flat, {true}, {7})
		if skip == 7 do testing.expectf(t, middle > 40, "%v: a bulb skipping its caster's group was shadowed to %v", name, middle)
		else do testing.expectf(t, middle <= 3, "%v: a bulb skipping group %d was lit to %v by a caster in group 7", name, skip, middle)
	}

	sun := create_directional_light({1, -1, 0})
	sun.specular = {}
	sun.casts_shadow = true
	set_lights({sun})
	grouped := draw_middle(scene, {linalg.matrix4_translate_f32({-2, 2, 0})}, {true}, {7})
	testing.expectf(t, grouped <= 3, "%v: a caster in a group no light skips shadowed the sun's light only to %v", name, grouped)
}

// A window of light up on the left facing the floor's middle, a caster between: shadowed from the light's centre, through the -Y face
@(private = "file")
check_area_light_shadow :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	window := create_area_rectangle_light({-2, 2.5, 0}, {0.62, -0.78, 0}, {0, 0, 1}, 0.4, 0.4)
	window.specular = {}
	window.casts_shadow = true
	set_lights({window})
	flat := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1, 1, 0})}
	shadowed := draw_middle(scene, flat, {true})
	lit := draw_middle(scene, flat, {false})
	testing.expectf(t, shadowed <= 3 && lit > 40, "%v: under a window light the middle was %v shadowed and %v lit", name, shadowed, lit)
}

// A ceiling light's wide cone up on the left, shining down past a caster to the floor's middle: shadowed through its cube's -Y face
@(private = "file")
check_wide_spot_shadow :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	ceiling := create_spot_light({-2, 2.5, 0}, {0, -1, 0}, WHITE, 55, 88)
	ceiling.specular = {}
	ceiling.casts_shadow = true
	set_lights({ceiling})
	flat := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-1, 1, 0})}
	shadowed := draw_middle(scene, flat, {true})
	lit := draw_middle(scene, flat, {false})
	testing.expectf(t, shadowed <= 3 && lit > 20, "%v: under a wide spot the middle was %v shadowed and %v lit", name, shadowed, lit)
}

/*
	A bulb low on the left, a 1 x 1 caster halfway to the floor and out of the camera's view: its shadow is x = -1 to 1, so both edges are in
	the picture. Along the middle row a hard shadow goes from lit to dark in a few pixels; a bulb of radius 0.4 spreads each edge over a
	penumbra the comment on calculate_shadow_softness puts at 0.4 of world either side of it (held to a twentieth of the tile), on a floor the light skims, longer still: ten
	pixels and more each side here, and the middle, half a unit inside both, stays dark
*/
@(private = "file")
check_soft_shadow_edge :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	SIDE :: 64
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	target := create_render_target({width = SIDE, height = SIDE})
	defer destroy_render_target(&target)
	caster := []matrix[4, 4]f32{linalg.matrix4_translate_f32({-2, 1.25, 0})}

	// How many pixels of the middle row are between the shadow's darkest and the open floor's light by more than a tenth of the gap
	count_partial :: proc(scene:^Atlas_Scene, target:^Render_Target, caster:[]matrix[4, 4]f32, radius:f32) -> (partial:int, middle:u8) {
		bulb := create_point_light({-4, 2.5, 0})
		bulb.specular = {}
		bulb.casts_shadow = true
		bulb.source_radius = radius
		set_lights({bulb})
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(false)
		render_mesh(scene.floor)
		set_shadow_casting(true)
		render_mesh(scene.caster, caster[0], cull = .NONE)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target^, context.temp_allocator)
		row := SIDE / 2
		darkest, lightest := 255, 0
		for x in 0 ..< SIDE {
			value := int(pixels[(row * SIDE + x) * 4])
			darkest, lightest = min(darkest, value), max(lightest, value)
		}
		margin := (lightest - darkest) / 10
		for x in 0 ..< SIDE {
			value := int(pixels[(row * SIDE + x) * 4])
			if value > darkest + margin && value < lightest - margin do partial += 1
		}
		return partial, pixels[(row * SIDE + SIDE / 2) * 4]
	}

	hard, hard_middle := count_partial(scene, &target, caster, 0)
	soft, soft_middle := count_partial(scene, &target, caster, 0.4)
	// Hard is about 15: 3 on the left, 9 on the right, where the light skims the floor and a texel lands long, and the floor's own fall-off
	testing.expectf(t, hard <= 20, "%v: a hard shadow's edges took %d pixels of the row", name, hard)
	testing.expectf(t, soft >= hard + 16, "%v: a bulb of radius 0.4 gave %d pixels of edge, a hard one %d", name, soft, hard)
	testing.expectf(t, hard_middle <= 3 && soft_middle <= 3, "%v: under the caster's middle was %v hard and %v soft", name, hard_middle, soft_middle)
}

/*
	A bulb 4 m off to the left at knee height, a wall 0.2 m thick standing between it and the floor's middle, which is 0.475 m past the wall's
	near face along the cube face's axis. Each wall in a house is like this, and the floor just behind it must be dark: when the bias was a
	step of the map's 1/z-shaped depth it came to 0.69 m out here, and the floor was as bright as with no wall at all (87). Hard and soft
*/
@(private = "file")
check_thin_wall :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	vertices, indices := create_cube_geometry(1, false, context.temp_allocator)
	box := create_lit_mesh(vertices, indices)
	defer destroy_mesh(box)
	wall := linalg.matrix4_translate_f32({-0.2, 0.5, 0}) * linalg.matrix4_scale_f32({0.2, 1, 2})

	for radius in ([2]f32{0, 0.1}) {
		bulb := create_point_light({-4, 0.8, 0})
		bulb.specular = {}
		bulb.casts_shadow = true
		bulb.source_radius = radius
		set_lights({bulb})
		middle: [2]u8
		for casting, index in ([2]bool{true, false}) {
			render_target_start(&scene.target, [4]f32{0, 0, 0, 1})
			camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
			set_shadow_casting(false)
			render_mesh(scene.floor)
			set_shadow_casting(casting)
			render_mesh(box, wall)
			set_shadow_casting(false)
			camera_end()
			render_target_end()
			middle[index] = read_render_target_pixels(scene.target, context.temp_allocator)[(4 * 8 + 4) * 4]
		}
		testing.expectf(t, middle[0] <= 3 && middle[1] > 20, "%v: behind a 0.2 m wall from a bulb of radius %v the floor was %v, %v without the wall's shadow", name, radius, middle[0], middle[1])
	}
}

/*
	A floor that casts, under a bulb low off to the side and then a sun low in the sky, so the light skims it: with nothing else in the
	scene it must look the same shadowed or not. The floor is its own entry in the map, and a point on it lands a little behind that entry
	wherever the light skims, by more the farther a soft shadow's samples reach; a bias too small for that stripes the floor with its own
	shadow, which is what dag's floor showed. Hard and soft
*/
@(private = "file")
check_no_self_shadow :: proc(t:^testing.T, name:string) {
	SIDE :: 64
	target := create_render_target({width = SIDE, height = SIDE})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)

	draw :: proc(target:^Render_Target, floor:Mesh, light:Light) -> []u8 {
		set_lights({light})
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(true)
		render_mesh(floor)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
		return slice.clone(read_render_target_pixels(target^, context.temp_allocator))
	}

	set_lighting({enabled = true, shadow = {resolution = 1024, radius = 12}})
	bulb := create_point_light({-4, 0.6, 0})
	sun := create_directional_light({1, -0.25, 0.3})
	for light, which in ([2]Light{bulb, sun}) {
		for radius in ([2]f32{0, 0.3 if which == 1 else 0.1}) {
			lit := light
			lit.specular = {}
			lit.source_radius = radius
			lit.casts_shadow = false
			plain := draw(&target, floor, lit)
			defer delete(plain)
			lit.casts_shadow = true
			shadowed := draw(&target, floor, lit)
			defer delete(shadowed)
			worst, worst_at := 0, 0
			for index in 0 ..< SIDE * SIDE {
				difference := int(plain[index * 4]) - int(shadowed[index * 4])
				if difference > worst do worst, worst_at = difference, index
			}
			testing.expectf(t, worst <= 2, "%v: a floor under a skimming %v of size %v shadowed itself by %d at (%d, %d), %d lit", name, light.kind, radius, worst, worst_at % SIDE, worst_at / SIDE, plain[worst_at * 4])
		}
	}
}

/*
	A skinned caster shadows in its pose, not its bind pose: one joint moves the whole plane. Bound far off to the side it blocks nothing;
	posed over the bulb's path to the floor's middle it shadows it, and with no palette at all (its bind pose) it does not
*/
@(private = "file")
check_skinned_caster :: proc(t:^testing.T, scene:^Atlas_Scene, name:string) {
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	bulb := create_point_light({-2, 2.5, 0})
	bulb.specular = {}
	bulb.casts_shadow = true
	set_lights({bulb})

	lit_vertices, indices := create_plane_geometry(1, context.temp_allocator)
	vertices := make([]Skinned_Vertex, len(lit_vertices), context.temp_allocator)
	for vertex, index in lit_vertices do vertices[index] = {lit = vertex, joints = {0, 0, 0, 0}, weights = {255, 0, 0, 0}}
	// Bound at (8, 1, 0): out of the camera's view and nowhere between the bulb and the floor's middle
	for &vertex in vertices do vertex.position += {8, 1, 0}
	caster := create_skinned_mesh(vertices, indices)
	defer destroy_mesh(caster)

	draw :: proc(scene:^Atlas_Scene, caster:Mesh, posed:bool) -> u8 {
		render_target_start(&scene.target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(false)
		render_mesh(scene.floor)
		set_shadow_casting(true)
		offset, count := 0, 0
		// The one joint carries the plane from (8, 1, 0) to (-1, 1, 0), between the bulb and the middle
		if posed do offset, count = push_skin_palette({linalg.matrix4_translate_f32({-9, 0, 0})})
		queue_render(caster, linalg.MATRIX4F32_IDENTITY, {1, 1, 1, 1}, .NONE, .NONE, {}, {0, 0, 1, 1}, 0, joint_offset = offset, joint_count = count)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(scene.target, context.temp_allocator)
		return pixels[(4 * 8 + 4) * 4]
	}
	posed := draw(scene, caster, true)
	bound := draw(scene, caster, false)
	testing.expectf(t, posed <= 3, "%v: a skinned caster posed over the bulb's path left the middle at %v", name, posed)
	testing.expectf(t, bound > 40, "%v: a skinned caster in its bind pose, off to the side, shadowed the middle to %v", name, bound)
}

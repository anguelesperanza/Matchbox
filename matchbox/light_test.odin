#+build windows

package matchbox

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:testing"

/*
	A light's direction reaches the shaders reversed and in eye space, with the camera's position
	left out. The expected values are worked by hand from where each camera stands, not from the
	view matrix, so they check calculate_lights_block rather than repeat it.
*/
@(test)
lights_reach_the_block_towards_the_light_in_eye_space :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.settings = {enabled = true, ambient = {0.1, 0.2, 0.3, 1}}
	lighting.lights[0] = create_directional_light({0, -2, 0}) // straight down, not unit length
	lighting.lights[1] = create_directional_light({0, 0, 1}, {1, 0, 0, 1})
	lighting.light_count = 2

	// Looking down -Z from z = 5: eye space is world space moved, so only the reversal shows,
	// and the 5 units of translation must not leak into a direction
	front := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}}))
	testing.expect_value(t, front.ambient, calculate_block_color({0.1, 0.2, 0.3, 1})) // decoded from sRGB on PC (P4), as given on the handhelds
	testing.expect_value(t, front.count, 2)
	testing.expect_value(t, front.direction[0], [4]f32{0, 1, 0, 0}) // unit length: the engine normalizes so the shaders needn't
	testing.expect_value(t, front.direction[1], [4]f32{0, 0, -1, 0})
	testing.expect_value(t, front.diffuse[1], [4]f32{1, 0, 0, 1})
	testing.expect_value(t, front.specular[1], [4]f32{1, 0, 0, 0}) // w is 1 / Light.range, which a sun never has

	// Standing at x = 5 looking at the origin: the eye's right is world -Z. The second light shines
	// along +Z, so it is towards world -Z, on the eye's right
	side := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {5, 0, 0}, target = {0, 0, 0}, up = {0, 1, 0}}))
	want := [4]f32{1, 0, 0, 0}
	for lane in 0 ..< 4 {
		testing.expectf(t, abs(side.direction[1][lane] - want[lane]) < 1e-6, "eye direction %v, want %v", side.direction[1], want)
	}

	// A bulb's range rides in its specular's w as 1 / range on PC; its intensity multiplies both colours
	bulb := create_point_light({0, 0, 0}, {0.5, 0.25, 1, 1})
	bulb.range = 4
	bulb.intensity = 3
	lighting.lights[2] = bulb
	lighting.light_count = 3
	ranged := calculate_lights_block(lighting, linalg.MATRIX4F32_IDENTITY)
	testing.expect_value(t, ranged.diffuse[2].rgb, calculate_block_color(bulb.diffuse).rgb * 3)
	testing.expect_value(t, ranged.specular[2].w, 0.25 when ODIN_OS == .Windows else 0)
	lighting.light_count = 2

	// Unused slots stay zero colour and zero direction, which the shaders read as no light
	for slot in 2 ..< MAX_PC_LIGHTS {
		testing.expect_value(t, side.direction[slot], [4]f32{})
		testing.expect_value(t, side.diffuse[slot], [4]f32{})
		testing.expect_value(t, side.specular[slot], [4]f32{})
	}
}

// Before a game calls set_lighting, lighting is off: models draw unlit, as they did before L4.
// This is the Windows build, so the limit is PC's
@(test)
lighting_starts_off :: proc(t:^testing.T) {
	testing.expect(t, !mbi.lighting.settings.enabled)
	testing.expect_value(t, get_max_lights(), MAX_PC_LIGHTS)
	testing.expect_value(t, MAX_LIGHTS, 8)
}

// Zero in an ambient occlusion setting is its default, and a strength past 1 is held at 1: more than all of the ambient cannot be taken away
@(test)
the_ambient_occlusion_defaults_fill_the_zeros :: proc(t:^testing.T) {
	testing.expect_value(t, calculate_ambient_occlusion_settings({enabled = true}), Ambient_Occlusion_Settings{enabled = true, radius = 0.5, strength = 1})
	testing.expect_value(t, calculate_ambient_occlusion_settings({radius = 2, strength = 0.25}), Ambient_Occlusion_Settings{radius = 2, strength = 0.25})
	testing.expect_value(t, calculate_ambient_occlusion_settings({strength = 3}).strength, 1)
}

// The block is laid out as mbsc's HLSL declares it: ambient, five arrays of 64 rows, the count, padding to a full row
@(test)
the_lights_block_matches_the_hlsl_layout :: proc(t:^testing.T) {
	testing.expect_value(t, offset_of(Lights_Block, count), 16 + 5 * MAX_PC_LIGHTS * 16)
	testing.expect_value(t, size_of(Lights_Block) % 16, 0)
	// then the scene rows, in mbsc's LIGHT_SCENE_NAMES order
	testing.expect_value(t, offset_of(Lights_Block, ground), 16 + 5 * MAX_PC_LIGHTS * 16 + 16)
	// then PC's own rows and arrays (mbsc's LIGHT_PC_ROW_NAMES and LIGHT_PC_ARRAYS), the shadow tiles' depth rows last
	testing.expect_value(t, offset_of(Lights_Block, shadow_parameters) + 16, offset_of(Lights_Block, eye_to_world_x))
	testing.expect_value(t, offset_of(Lights_Block, tile_depth) + MAX_SHADOW_TILES * 16, size_of(Lights_Block))
}

// The scene's settings reach the block as the shader reads them: a zero Lighting_Settings means "as before", and each setting is worked by hand
@(test)
scene_settings_reach_the_block :: proc(t:^testing.T) {
	view := calculate_camera_view_matrix({position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}})

	plain := calculate_lights_block({settings = {enabled = true}}, view)
	testing.expect_value(t, plain.up.w, 0) // no hemisphere
	testing.expect_value(t, plain.fog_color.w, 0) // no fog
	testing.expect_value(t, plain.fog_range.z, 1) // an exposure of 0 is read as 1
	testing.expect_value(t, plain.fog_range.w, 0) // no tonemap

	lighting := Lighting_State{settings = {
		enabled = true,
		hemisphere = true,
		ambient_ground = {0.1, 0.2, 0.3, 1},
		fog = {enabled = true, color = {0.5, 0.6, 0.7, 1}, start = 10, end = 50},
		exposure = 2,
		tonemap = .AGX,
	}}
	block := calculate_lights_block(lighting, view)
	testing.expect_value(t, block.ground, calculate_linear_color({0.1, 0.2, 0.3, 1})) // PC's lighting is linear, so the sRGB colours are decoded (P4)
	testing.expect_value(t, block.up, [4]f32{0, 1, 0, 1}) // looking along -Z, the world's up is the eye's up
	testing.expect_value(t, block.fog_color, calculate_linear_color({0.5, 0.6, 0.7, 1}))
	testing.expect_value(t, block.fog_range, [4]f32{10, 1.0 / 40.0, 2, 3})

	// Turned to look along +X, the world's up is still the eye's up, and a sideways look does not move it
	sideways := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {5, 0, 0}, target = {0, 0, 0}, up = {0, 1, 0}}))
	testing.expect_value(t, sideways.up, [4]f32{0, 1, 0, 1})

	// Looking straight down, up in the world is toward the camera's back: -Z of the eye
	down := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {0, 5, 0}, target = {0, 0, 0}, up = {0, 0, -1}}))
	testing.expect(t, abs(down.up.z - 1) < 1e-5 && abs(down.up.y) < 1e-5, "looking down, the world's up points back at the eye")
}

// A point light's place reaches the block in eye space with w = its kind, and a spot adds its axis and its cone's cosines; worked by hand from a camera at (0, 0, 5)
@(test)
point_and_spot_lights_reach_the_block_in_eye_space :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.lights[0] = create_point_light({1, 2, 3})
	lighting.lights[1] = create_spot_light({0, 4, 0}, {0, -1, 0}, {0, 1, 0, 1}, 60, 90)
	lighting.light_count = 2
	// looking down -Z from z = 5: eye space is world space moved 5 units towards -Z, so the origin is at z = -5
	block := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}}))
	testing.expect_value(t, block.position[0], [4]f32{1, 2, -2, 1})
	testing.expect_value(t, block.direction[0], [4]f32{})
	testing.expect_value(t, block.position[1], [4]f32{0, 4, -5, 2})
	testing.expect_value(t, block.direction[1], [4]f32{0, 1, 0, 0}) // back along the axis, like a sun's
	testing.expectf(t, abs(block.cone[1][0]) < 1e-6 && abs(block.cone[1][1] - 0.5) < 1e-6, "cone %v, want (cos 90, cos 60) = (0, 0.5)", block.cone[1])
	testing.expect_value(t, block.diffuse[1], [4]f32{0, 1, 0, 1})
	testing.expect_value(t, block.position[2], [4]f32{}) // an empty slot is kind 0 with nothing in it
}

// A material without a choice follows the scene, which starts per pixel; a material's own choice wins
@(test)
a_materials_lighting_mode_wins_over_the_scenes :: proc(t:^testing.T) {
	testing.expect_value(t, mbi.lighting.settings.mode, Lighting_Mode.PER_PIXEL)
	testing.expect_value(t, get_lighting_mode(Material{shininess = 16}), Lighting_Mode.PER_PIXEL)
	testing.expect_value(t, get_lighting_mode(Material{shininess = 16, lighting = .PER_VERTEX}), Lighting_Mode.PER_VERTEX)
	testing.expect_value(t, mbi.model_settings.default_material.lighting, nil)
}

// The Vita's per-pixel shader runs a loop per kind, so its block is put in the order suns, bulbs, spots (the game's order inside each kind)
@(test)
the_vita_block_sorts_lights_by_kind :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.lights[0] = create_spot_light({0, 4, 0}, {0, -1, 0}, {0, 0, 1, 1})
	lighting.lights[1] = create_point_light({1, 0, 0}, {1, 0, 0, 1})
	lighting.lights[2] = create_directional_light({0, -1, 0}, {0, 1, 0, 1})
	lighting.lights[3] = create_point_light({2, 0, 0}, {1, 1, 0, 1})
	lighting.light_count = 4
	block := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}}))
	sort_lights_block_by_kind(&block)
	testing.expect_value(t, block.sun_count, 1)
	testing.expect_value(t, block.point_count, 2)
	testing.expect_value(t, block.count, 4)
	kinds := [4]f32{block.position[0].w, block.position[1].w, block.position[2].w, block.position[3].w}
	testing.expect_value(t, kinds, [4]f32{0, 1, 1, 2})
	testing.expect_value(t, block.diffuse[0], [4]f32{0, 1, 0, 1}) // the sun
	testing.expect_value(t, block.diffuse[1], [4]f32{1, 0, 0, 1}) // the bulbs, in the game's order
	testing.expect_value(t, block.diffuse[2], [4]f32{1, 1, 0, 1})
	testing.expect_value(t, block.diffuse[3], [4]f32{0, 0, 1, 1}) // the spot, its cone with it
	testing.expect(t, block.cone[3][2] > 0)
	testing.expect_value(t, block.cone[0], [4]f32{})
}

// An area light reaches the block as PC's shader reads it: the centre with its kind, the facing (not reversed) with the half height, the right vector with the half width
@(test)
area_lights_reach_the_block_facing_outwards :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.lights[0] = create_area_rectangle_light({1, 2, 3}, {0, -1, 0}, {1, 0, 0}, 4, 2) // half sizes 2 and 1
	lighting.lights[1] = create_area_disk_light({0, 0, 0}, {0, 0, -1}, 1.5)
	lighting.light_count = 2
	block := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {0, 0, 5}, target = {0, 0, 0}, up = {0, 1, 0}}))

	// the camera looks along -Z from z = 5, so eye space is world space moved 5 toward -Z
	testing.expect_value(t, block.position[0], [4]f32{1, 2, -2, 3})
	testing.expect_value(t, block.direction[0], [4]f32{0, -1, 0, 1})
	testing.expect_value(t, block.cone[0], [4]f32{1, 0, 0, 2})
	testing.expect_value(t, block.position[1], [4]f32{0, 0, -5, 4})
	testing.expect_value(t, block.direction[1].xyz, [3]f32{0, 0, -1})
	testing.expect_value(t, block.direction[1].w, 0)
	testing.expect_value(t, block.cone[1].w, 1.5)
	// the disk's right is at right angles to its facing, and unit length
	right := block.cone[1].xyz
	testing.expect(t, abs(right.x * right.x + right.y * right.y + right.z * right.z - 1) < 1e-5 && abs(right.z) < 1e-5, "a disk's right vector is a unit vector across its face")
}

// More lights than slots: each camera gets the nearest, a sun counting as nearest, in the game's order, and the shadow caster keeps its slot
@(test)
more_lights_than_slots_keep_the_nearest :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.settings = {enabled = true}
	count := LIGHT_SLOT_COUNT + 6
	// Bulbs at x = 0, 1, 2, ...: from a camera at x = 1000 looking back, the farthest are the first ones
	for index in 0 ..< count - 1 do lighting.lights[index] = create_point_light({f32(index), 0, 0})
	sun := create_directional_light({0, -1, 0})
	sun.casts_shadow = true
	lighting.lights[count - 1] = sun
	lighting.light_count = count
	block := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {1000, 0, 0}, target = {0, 0, 0}, up = {0, 1, 0}}))
	testing.expect_value(t, block.count, i32(LIGHT_SLOT_COUNT))
	// The farthest six, bulbs 0 to 5, are dropped; bulb 6 comes first and the sun last, as the game listed them
	testing.expect_value(t, block.position[0].w, 1)
	testing.expect_value(t, block.position[LIGHT_SLOT_COUNT - 1].w, 0)
	// The sun keeps its shadow in the slot it moved to: its tile, the atlas's first
	testing.expect_value(t, block.shadow_light[LIGHT_SLOT_COUNT - 1], [4]f32{0, 1, 0, 0})
	near := calculate_lights_block(lighting, calculate_camera_view_matrix({position = {-1000, 0, 0}, target = {0, 0, 0}, up = {0, 1, 0}}))
	testing.expect_value(t, near.count, i32(LIGHT_SLOT_COUNT))
	testing.expectf(t, abs(near.position[0].z + 1000) < 0.01, "from the other side bulb 0 is kept first, at %v", near.position[0])
}

// The 3DS's depth map (render_3ds's set_depth_map) puts d along the view at (far - d) / (far - near), the depth its fog table is laid out on: a perspective camera's z through the PICA's depth range, w-buffered and scaled by -1 / near, and an orthographic one's z as it is
@(test)
the_3ds_depth_is_even_in_distance :: proc(t:^testing.T) {
	near, far:f32 = 0.1, 100
	worst:f64
	for projection in ([?]Projection{.PERSPECTIVE, .ORTHOGRAPHIC}) {
		camera := Camera{fov_y = 60, near = near, far = far, view_height = 10, projection = projection}
		clip_from_eye := calculate_camera_projection(camera, 400.0 / 240.0)
		for d in ([?]f32{0.1, 0.5, 2, 4, 6, 8, 11, 50, 99.9}) {
			clip := clip_from_eye * [4]f32{0.3, -0.2, -d, 1}
			z := 0.5 * clip.z - 0.5 * clip.w // GL_TO_PICA_DEPTH's third row
			depth := f64(z * (-1 / near)) if projection == .PERSPECTIVE else f64(-z / clip.w)
			worst = max(worst, abs(depth - f64((far - d) / (far - near))))
		}
	}
	// f32's rounding in the projection, made ten times bigger by the 1 / near scale: 0.003 units at 100, a fortieth of a fog table entry
	testing.expectf(t, worst < 1e-4, "the 3DS's depth is %v from (far - d) / (far - near) at worst", worst)
}

// The 3DS's fog table looked up as the fog unit does, against PC's ramp in f64: exact to 11 bits except within one entry of the start and end, whose kink costs at most slope * step / 4
@(test)
the_3ds_fog_table_follows_the_pc_fog_curve :: proc(t:^testing.T) {
	near, far:f32 = 0.1, 100
	step := f64(far - near) / 128
	Case :: struct {
		start, end:f32,
	}
	for fog_case in ([?]Case{{3, 10}, {40, 90}, {0.5, 2}, {10, 100}}) {
		fog := Fog_Settings{enabled = true, start = fog_case.start, end = fog_case.end}
		table := calculate_fog_table(fog, near, far)
		lookup :: proc(table:[256]f32, depth:f64) -> f64 {
			index := depth * 128
			entry := clamp(int(index), 0, 127)
			value := f64(u32(table[entry] * 0x800))
			step := f64(i32(table[128 + entry] * 0x800))
			return clamp((value + step * (index - f64(entry))) / 0x800, 0, 1)
		}
		worst, worst_away, worst_known:f64
		for sample in 0 ..= 20000 {
			d := f64(near) + f64(far - near) * f64(sample) / 20000
			want := 1 - clamp((d - f64(fog.start)) / f64(fog.end - fog.start), 0, 1)
			error := abs(lookup(table, (f64(far) - d) / f64(far - near)) - want)
			worst = max(worst, error)
			if abs(d - f64(fog.start)) > step && abs(d - f64(fog.end)) > step do worst_away = max(worst_away, error)
		}
		// fog-check's depths along the view
		for d in ([?]f64{2, 4, 6, 7, 8, 11}) {
			want := 1 - clamp((d - f64(fog.start)) / f64(fog.end - fog.start), 0, 1)
			worst_known = max(worst_known, abs(lookup(table, (f64(far) - d) / f64(far - near)) - want))
		}
		bound := step / f64(fog.end - fog.start) / 4 + 1.0 / 2048
		testing.expectf(t, worst <= bound, "fog %v..%v: the table is %v from PC's curve at worst, more than %v", fog.start, fog.end, worst, bound)
		testing.expectf(t, worst_away <= 1.0 / 2048, "fog %v..%v: %v from PC's curve away from its start and end", fog.start, fog.end, worst_away)
		if fog.start == 3 do testing.expectf(t, worst_known <= 1.0 / 2048, "fog-check's depths are %v from PC's curve", worst_known)
		fmt.printfln("3DS fog table %v..%v: worst %.2f/255 (bound %.2f/255), %.3f/255 away from the start and end", fog.start, fog.end, worst * 255, bound * 255, worst_away * 255)
		if fog.start == 3 do fmt.printfln("3DS fog table %v..%v: %.3f/255 at fog-check's depths", fog.start, fog.end, worst_known * 255)
	}
}

// The 3DS's exposure stage, a byte constant times a scale of 1, 2 or 4 on a byte colour, against the Vita's model of it (the colour times the exposure's 1 / 2.2 power, clamped), in 1/255
@(test)
the_3ds_exposure_stage_matches_the_model :: proc(t:^testing.T) {
	worst:f64
	for exposure in ([?]f64{0.25, 0.5, 0.8, 1.2, 1.5, 2, 3, 5, 8, 15}) {
		scaled := math.pow(exposure, 1 / 2.2)
		constant, scale := calculate_exposure_stage(f32(scaled))
		for byte in 0 ..= 255 {
			want := clamp(f64(byte) / 255 * scaled, 0, 1) * 255
			got := math.round(clamp(f64(byte) / 255 * f64(constant) * f64(scale), 0, 1) * 255)
			worst = max(worst, abs(got - want))
		}
	}
	testing.expectf(t, worst < 1.5, "the exposure stage is %v/255 from the model at worst", worst)
	fmt.printfln("3DS exposure stage: worst %.2f/255 from the model over exposures 0.25 to 15", worst)
}

// The per-vertex program's rows give the Vita's decoded hemisphere back as middle + half * (n . up), and a flat ambient as itself; the lighting unit's one ambient is that middle encoded
@(test)
the_3ds_hemisphere_rows_match_the_model :: proc(t:^testing.T) {
	settings := Lighting_Settings{enabled = true, ambient = {0.95, 0.85, 0.6, 1}, hemisphere = true, ambient_ground = {0.15, 0.25, 0.45, 1}}
	view := calculate_camera_view_matrix({position = {2, 3, 5}, target = {0, 0, 0}, up = {0, 1, 0}})
	middle, half, up := calculate_pica_hemisphere_rows(settings, view)
	worst:f64
	for normal_world in ([?][3]f32{{0, 1, 0}, {0, -1, 0}, {1, 0, 0}, {0, 0.6, 0.8}, {0.6, -0.8, 0}}) {
		normal := view * [4]f32{normal_world.x, normal_world.y, normal_world.z, 0}
		facing := f64(normal.x * up.x + normal.y * up.y + normal.z * up.z)
		h := f64(normal_world.y) * 0.5 + 0.5
		for lane in 0 ..< 3 {
			got := math.pow(f64(middle[lane]) + f64(half[lane]) * facing, 1 / 2.2)
			sky, ground := math.pow(f64(settings.ambient[lane]), 2.2), math.pow(f64(settings.ambient_ground[lane]), 2.2)
			worst = max(worst, abs(got - math.pow(ground + (sky - ground) * h, 1 / 2.2)))
		}
	}
	testing.expectf(t, worst < 1e-5, "the hemisphere rows are %v from the model", worst)
	flat := Lighting_Settings{enabled = true, ambient = {0.2, 0.3, 0.4, 1}}
	flat_middle, flat_half, flat_up := calculate_pica_hemisphere_rows(flat, view)
	testing.expect(t, flat_half == {} && flat_up == {}, "a flat ambient has no half difference and no up")
	testing.expectf(t, abs(math.pow(flat_middle.g, 1 / 2.2) - 0.3) < 1e-5, "a flat ambient comes back as itself, %v", flat_middle)
	unit := calculate_pica_unit_ambient(settings)
	testing.expectf(t, abs(f64(unit.r) - math.pow((math.pow(0.95, 2.2) + math.pow(0.15, 2.2)) / 2, 1 / 2.2)) < 1e-5, "the lighting unit's ambient is the middle encoded, %v", unit)
	testing.expect_value(t, calculate_pica_unit_ambient(flat), flat.ambient)
}

// The rate a light's size reaches the shader as, worked by hand from the comment on calculate_shadow_softness rather than from its code
@(test)
a_lights_size_reaches_its_shadow_tiles :: proc(t:^testing.T) {
	shadow := Shadow_Settings{radius = 12}
	hard := create_point_light({0, 0, 0})
	testing.expect_value(t, calculate_shadow_softness(hard, shadow, true).z, 0)

	bulb := hard
	bulb.source_radius = 0.1
	testing.expect_value(t, calculate_shadow_softness(bulb, shadow, true), [4]f32{0.05, 12, 0.05, 1})

	// A 90 degree spot's single tile is a cube face's: tan 45 is 1, so the same 0.05
	spot := create_spot_light({0, 0, 0}, {0, -1, 0}, WHITE, 30, 45)
	spot.source_radius = 0.1
	testing.expect(t, abs(calculate_shadow_softness(spot, shadow, false).z - 0.05) < 1e-6)

	sun := create_directional_light({0, -1, 0})
	sun.source_radius = 0.27
	softness := calculate_shadow_softness(sun, shadow, false)
	testing.expect(t, softness.x == 0 && softness.y == 24 && softness.w == 0)
	testing.expect(t, abs(softness.z - math.tan(f32(0.27) * math.PI / 180) / 24) < 1e-7)

	// A 0.4 x 0.4 window: half sides 0.2, so a radius of 0.2 whatever source_radius says
	window := create_area_rectangle_light({0, 0, 0}, {0, -1, 0}, {1, 0, 0}, 0.4, 0.4)
	window.source_radius = 5
	testing.expect(t, abs(calculate_shadow_softness(window, shadow, true).z - 0.1) < 1e-6)
}

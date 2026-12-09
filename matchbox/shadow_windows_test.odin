#+build windows

package matchbox

import "core:math/linalg"
import "core:testing"

@(private = "file")
lookup_tile :: proc(block:Lights_Block, tile:int, eye_point:[3]f32) -> [4]f32 {
	p := [4]f32{eye_point.x, eye_point.y, eye_point.z, 1}
	return {linalg.dot(block.tile_x[tile], p), linalg.dot(block.tile_y[tile], p), linalg.dot(block.tile_z[tile], p), linalg.dot(block.tile_w[tile], p)}
}

@(private = "file")
close :: proc(a, b:f32) -> bool {
	return abs(a - b) < 1e-4
}

// A tile's rows take an eye-space point to the light's clip space: the middle of what a sun looks at lands in the middle of its tile, half way
// through its depth (a box 2 * radius deep, centred on `center`), and a point `radius` off to the side lands on the tile's edge.
@(test)
the_suns_tile_puts_the_centre_of_the_box_in_the_middle :: proc(t:^testing.T) {
	lighting:Lighting_State
	sun := create_directional_light({0, -1, 0})
	sun.casts_shadow = true
	lighting.lights[0] = create_point_light({0, 5, 0}) // not a caster: it has no tiles
	lighting.lights[1] = sun
	lighting.light_count = 2
	lighting.settings.shadow = {center = {1, 2, 3}, radius = 10}

	// A camera 5 units back along +Z looking down -Z: its view moves the world 5 units further from it
	view := linalg.matrix4_translate_f32({0, 0, -5})
	block := calculate_lights_block(lighting, view)
	testing.expect_value(t, block.shadow_light[0].x, -1)
	testing.expect_value(t, block.shadow_light[1], [4]f32{0, 1, 0, 0})
	// One tile has the whole atlas
	testing.expect_value(t, block.tile_rectangle[0], [4]f32{0, 0, 1, 1})

	middle := lookup_tile(block, 0, {1, 2, 3 - 5})
	testing.expectf(t, close(middle.x / middle.w, 0) && close(middle.y / middle.w, 0) && close(middle.z / middle.w, 0.5), "middle: %v", middle)
	// 5 units to the world's +X of it: a quarter of the way along the 20 wide box (a down-looking sun keeps +X to its right)
	side := lookup_tile(block, 0, {1 + 5, 2, 3 - 5})
	testing.expectf(t, close(abs(side.x / side.w), 0.5), "side: %v", side)
	// Deeper than the box: past the far plane
	deep := lookup_tile(block, 0, {1, 2 - 11, 3 - 5})
	testing.expectf(t, deep.z / deep.w > 1, "deep: %v", deep)

	// No caster: every slot is -1, which the shader reads as "no shadow here"
	lighting.lights[1].casts_shadow = false
	testing.expect_value(t, calculate_lights_block(lighting, view).shadow_light[1].x, -1)
}

/*
	A point light has six tiles, one a face of a cube around it, in the order +X, -X, +Y, -Y, +Z, -Z, the one mbsc's shader picks a face by: a
	point straight along each axis from the light lands in the middle of that face's tile and nowhere near the middle of the others
*/
@(test)
a_point_light_has_a_tile_for_each_face_of_a_cube :: proc(t:^testing.T) {
	lighting:Lighting_State
	bulb := create_point_light({1, 2, 3})
	bulb.casts_shadow = true
	lighting.lights[0] = bulb
	lighting.light_count = 1
	lighting.settings.shadow = {radius = 10}
	view := linalg.MATRIX4F32_IDENTITY
	block := calculate_lights_block(lighting, view)
	testing.expect_value(t, block.shadow_light[0], [4]f32{0, 6, 0, 0})

	axes := [6][3]f32{{1, 0, 0}, {-1, 0, 0}, {0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0, 0, -1}}
	for axis, face in axes {
		p := bulb.position + axis * 4
		clip := lookup_tile(block, face, p)
		ndc := clip.xyz / clip.w
		testing.expectf(t, clip.w > 0 && close(ndc.x, 0) && close(ndc.y, 0) && ndc.z > 0 && ndc.z < 1, "face %d: %v", face, ndc)
	}
	// Six tiles make a 3 x 3 grid: the second tile is a third of the way across the top row
	third := f32(4096 / 3) / 4096
	testing.expectf(t, close(block.tile_rectangle[1].x, third) && block.tile_rectangle[1].y == 0 && close(block.tile_rectangle[1].z, third), "tile 1: %v", block.tile_rectangle[1])
}

// Tiles go to the casting lights in the list's order while they last; a light that would go past MAX_SHADOW_TILES gets none and shines unshadowed
@(test)
the_atlas_tiles_run_out_in_the_lists_order :: proc(t:^testing.T) {
	lighting:Lighting_State
	for index in 0 ..< 11 {
		bulb := create_point_light({f32(index), 2, 0})
		bulb.casts_shadow = true
		lighting.lights[index] = bulb
	}
	sun := create_directional_light({0, -1, 0})
	sun.casts_shadow = true
	lighting.lights[11] = sun
	lighting.light_count = 12

	chosen, count := calculate_nearest_lights(lighting, linalg.MATRIX4F32_IDENTITY)
	plan := calculate_shadow_plan(lighting, chosen, count)
	// Ten bulbs are 60 tiles; the eleventh would need 66, so it is dropped, and the sun after it still fits
	testing.expect_value(t, plan.first_tile[9], 54)
	testing.expect_value(t, plan.first_tile[10], -1)
	testing.expect_value(t, plan.first_tile[11], 60)
	testing.expect_value(t, plan.tile_count, 61)
	testing.expect(t, plan.dropped)
	testing.expect_value(t, plan.grid, 8)
}

// An area light takes a cube of tiles at its centre, as a bulb does, and every tile carries the group its light skips
@(test)
an_area_light_casts_from_a_cube_of_tiles :: proc(t:^testing.T) {
	lighting:Lighting_State
	window := create_area_rectangle_light({0, 2, 0}, {0, -1, 0}, {1, 0, 0}, 1, 1)
	window.casts_shadow = true
	window.skip_shadow_group = 7
	sun := create_directional_light({0, -1, 0})
	sun.casts_shadow = true
	lighting.lights[0] = window
	lighting.lights[1] = sun
	lighting.light_count = 2
	chosen, count := calculate_nearest_lights(lighting, linalg.MATRIX4F32_IDENTITY)
	plan := calculate_shadow_plan(lighting, chosen, count)
	testing.expect_value(t, plan.tile_count, 7)
	for tile in 0 ..< 6 do testing.expect_value(t, plan.tile_skip_group[tile], 7)
	testing.expect_value(t, plan.tile_skip_group[6], 0)
	block := calculate_lights_block(lighting, linalg.MATRIX4F32_IDENTITY)
	testing.expect_value(t, block.shadow_light[0], [4]f32{0, 6, 0, 0})
	// Straight below the light is the -Y face, the fourth
	below := lookup_tile(block, 3, {0, 1, 0})
	centred := abs(below.x / below.w) < 1e-4 && abs(below.y / below.w) < 1e-4
	testing.expectf(t, centred, "below the light: %v", below)
}

/*
	A spot wider than 45 degrees from its axis takes a cube of tiles, a narrower one a single tile. Measured as texels a step of 10 cm takes
	on the floor 2.5 m under a ceiling light with an 88 degree cone: through one 170 degree tile with the whole atlas it was about 7, through
	the cube's downward face, a third of the atlas across, it is about 27
*/
@(test)
a_wide_spot_casts_through_a_cube :: proc(t:^testing.T) {
	lighting:Lighting_State
	lighting.settings.shadow = {radius = 12}
	ceiling := create_spot_light({0, 2.5, 0}, {0, -1, 0}, WHITE, 55, 88)
	ceiling.casts_shadow = true
	torch := create_spot_light({3, 2.5, 0}, {0, -1, 0}, WHITE, 20, 30)
	torch.casts_shadow = true
	lighting.lights[0] = ceiling
	lighting.lights[1] = torch
	lighting.light_count = 2
	chosen, count := calculate_nearest_lights(lighting, linalg.MATRIX4F32_IDENTITY)
	plan := calculate_shadow_plan(lighting, chosen, count)
	testing.expect_value(t, plan.tile_count_of[0], 6)
	testing.expect_value(t, plan.tile_count_of[1], 1)

	block := calculate_lights_block(lighting, linalg.MATRIX4F32_IDENTITY)
	texels :: proc(block:Lights_Block, tile:int, a, b:[3]f32) -> f32 {
		clip_a, clip_b := lookup_tile(block, tile, a), lookup_tile(block, tile, b)
		step := clip_a.xy / clip_a.w - clip_b.xy / clip_b.w
		// clip space is 2 across a tile; the tile is its rectangle's width of a 4096 atlas
		return linalg.length(step) * 0.5 * block.tile_rectangle[tile].z * 4096
	}
	// The -Y face is the fourth of the ceiling light's
	sharp := texels(block, 3, {0, 0, 0}, {0.1, 0, 0})
	testing.expectf(t, sharp > 20, "10 cm under the ceiling light is %v texels", sharp)
}

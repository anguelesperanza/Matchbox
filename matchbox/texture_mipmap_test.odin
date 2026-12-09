#+build windows

package matchbox

/*The CPU's mipmap levels (texture_mipmap.odin), checked against sums worked out by hand*/

import "core:testing"

@(test)
mip_counts_and_sizes_halve_down_to_one_pixel :: proc(t:^testing.T) {
	testing.expect_value(t, calculate_mip_count(1, 1), 1)
	testing.expect_value(t, calculate_mip_count(256, 64), 9) // 256, 128 ... 1 along the longer side
	testing.expect_value(t, calculate_mip_count(5, 3), 3) // 5x3, 2x1, 1x1
	testing.expect_value(t, calculate_mip_size(256, 64, 7), [2]i32{2, 1}) // the short side stops at 1 while the long one goes on
	testing.expect_value(t, calculate_mip_size(5, 3, 1), [2]i32{2, 1})
}

@(test)
a_black_and_white_check_halves_to_the_grey_of_their_mixed_light :: proc(t:^testing.T) {
	check := [16]u8{0, 0, 0, 255, 255, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 255}
	levels := create_mipmap_levels(check[:], 2, 2)
	defer destroy_mipmap_levels(levels)
	testing.expect_value(t, len(levels), 1)
	// Half the light is 0.5 linear, sRGB 188. Averaging the bytes would give 128, a much darker grey
	testing.expect_value(t, [4]u8{levels[0][0], levels[0][1], levels[0][2], levels[0][3]}, [4]u8{188, 188, 188, 255})
}

@(test)
a_see_through_neighbour_does_not_darken_a_colour :: proc(t:^testing.T) {
	// A red pixel and three clear black ones: the level is the red, a quarter covered, not a dark red
	pixels := [16]u8{255, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	levels := create_mipmap_levels(pixels[:], 2, 2)
	defer destroy_mipmap_levels(levels)
	testing.expect_value(t, [4]u8{levels[0][0], levels[0][1], levels[0][2], levels[0][3]}, [4]u8{255, 0, 0, 64})
}

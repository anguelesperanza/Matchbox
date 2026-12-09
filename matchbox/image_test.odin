#+build windows

package matchbox

/*
	CPU images (image.odin): which pixels each shape takes, and the blending, by counting pixels and by numbers worked
	out by hand. Half black (alpha 128, as an image stores 0.5) over white is 0.498 in linear light, 187 as an sRGB byte;
	blended as bytes it would be 128. The GPU, which keeps alpha as a float, gets 188
*/

import "core:math"
import "core:testing"

@(private = "file")
count_changed :: proc(image:Image, background:[4]u8) -> (count:int) {
	for pixel in image.pixels do if pixel != background do count += 1
	return
}

@(private = "file")
pixel_of :: proc(image:Image, x, y:int) -> [4]u8 {
	return image.pixels[y * int(image.width) + x]
}

@(test)
a_rectangle_on_whole_numbers_takes_exactly_its_pixels :: proc(t:^testing.T) {
	image := create_image(32, 32, {1, 1, 1, 1})
	defer destroy_image(&image)
	render_image_rectangle(&image, {2, 3}, {10, 5}, {1, 0, 0, 1})
	testing.expect_value(t, count_changed(image, 255), 50)
	testing.expect_value(t, pixel_of(image, 2, 3), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_of(image, 11, 7), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_of(image, 12, 3), [4]u8{255, 255, 255, 255})
	testing.expect_value(t, pixel_of(image, 2, 8), [4]u8{255, 255, 255, 255})
}

@(test)
see_through_colour_blends_in_linear_light_and_neighbours_share_no_pixel :: proc(t:^testing.T) {
	image := create_image(20, 4, {1, 1, 1, 1})
	defer destroy_image(&image)
	half_black := [4]f32{0, 0, 0, 0.5}
	render_image_rectangle(&image, {0, 0}, {7.5, 4}, half_black)
	render_image_rectangle(&image, {7.5, 0}, {7.5, 4}, half_black) // meets the first between pixel centres
	render_image_line(&image, {15, 0}, {15, 4}, 1, half_black) // a line down x = 15, one pixel: the column before it
	for x in 0 ..< 14 do testing.expectf(t, pixel_of(image, x, 1) == {187, 187, 187, 255}, "column %v: %v", x, pixel_of(image, x, 1))
	// The line took column 14, already drawn once: twice there is 0.248 linear, 136. It is the column before 15
	testing.expect_value(t, pixel_of(image, 14, 2), [4]u8{136, 136, 136, 255})
	testing.expect_value(t, pixel_of(image, 15, 2), [4]u8{255, 255, 255, 255})
	// A line across takes the row before it too
	render_image_line(&image, {16, 2}, {20, 2}, 1, {0, 0, 0, 1})
	testing.expect_value(t, pixel_of(image, 17, 1), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, pixel_of(image, 17, 2), [4]u8{255, 255, 255, 255})
}

@(test)
over_a_clear_image_a_colour_keeps_its_own_alpha :: proc(t:^testing.T) {
	image := create_image(4, 4)
	defer destroy_image(&image)
	render_image_pixel(&image, {1, 1}, {1, 0, 0, 0.5})
	testing.expect_value(t, pixel_of(image, 1, 1), [4]u8{255, 0, 0, 128})
	// Again over itself: alpha 128/255 + 128/255 * 127/255, 192, and the colour still red
	render_image_pixel(&image, {1, 1}, {1, 0, 0, 0.5})
	testing.expect_value(t, pixel_of(image, 1, 1), [4]u8{255, 0, 0, 192})
}

@(test)
circles_rings_triangles_and_slanted_lines_cover_about_their_area :: proc(t:^testing.T) {
	image := create_image(64, 64)
	defer destroy_image(&image)
	expect_area :: proc(t:^testing.T, image:^Image, want:f32, name:string) {
		got := f32(count_changed(image^, 0))
		testing.expectf(t, abs(got - want) <= want * 0.04, "%v: %v pixels, wanted about %v", name, got, want)
		for &pixel in image.pixels do pixel = 0
	}
	render_image_circle(&image, {32, 32}, 20, {1, 1, 1, 1})
	expect_area(t, &image, math.PI * 400, "circle")
	render_image_circle_outline(&image, {32, 32}, 20, 4, {1, 1, 1, 1})
	expect_area(t, &image, math.PI * (400 - 256), "ring")
	render_image_triangle(&image, {4, 4}, {60, 4}, {4, 44}, {1, 1, 1, 1})
	expect_area(t, &image, 56 * 40 / 2, "triangle")
	// Not at 45 degrees: there the edges run along rows of pixel centres, and whether a whole row is in decides the count
	render_image_line(&image, {8, 10}, {56, 40}, 5, {1, 1, 1, 1})
	expect_area(t, &image, math.sqrt(f32(48 * 48 + 30 * 30)) * 5, "slanted line")

	// The other winding takes the same pixels
	render_image_triangle(&image, {4, 4}, {60, 4}, {4, 44}, {1, 1, 1, 1})
	one := count_changed(image, 0)
	for &pixel in image.pixels do pixel = 0
	render_image_triangle(&image, {4, 44}, {60, 4}, {4, 4}, {1, 1, 1, 1})
	testing.expect_value(t, count_changed(image, 0), one)
}

@(test)
an_outline_is_inside_its_rectangle_and_an_image_lands_where_it_is_put :: proc(t:^testing.T) {
	image := create_image(16, 16, {1, 1, 1, 1})
	defer destroy_image(&image)
	render_image_rectangle_outline(&image, {2, 2}, {10, 8}, 2, {0, 0, 0, 0.5})
	// 10 x 8 less the 6 x 4 inside, each pixel blended once
	testing.expect_value(t, count_changed(image, 255), 80 - 24)
	for pixel in image.pixels do testing.expect(t, pixel == 255 || pixel == {187, 187, 187, 255})

	stamp := create_image(3, 2, {0, 0, 1, 1})
	defer destroy_image(&stamp)
	render_image_onto(&image, stamp, {14, 15}) // hangs off the corner: only (14, 15) and (15, 15) land
	testing.expect_value(t, pixel_of(image, 14, 15), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, pixel_of(image, 15, 15), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, pixel_of(image, 13, 15), [4]u8{255, 255, 255, 255})
}

#+build windows

package matchbox

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

import stbi "vendor:stb/image"

@(test)
text_in_an_image_stays_in_its_box_and_grows_with_its_size :: proc(t:^testing.T) {
	font, ok := create_image_font(DEFAULT_FONT_BYTES)
	testing.expect(t, ok)
	defer destroy_image_font(&font)

	small := calculate_image_text_size(font, "Drills 42", 20)
	large := calculate_image_text_size(font, "Drills 42", 40)
	testing.expectf(t, small.x > 40 && small.y == 20, "%v", small)
	testing.expectf(t, abs(large.x - small.x * 2) <= 1, "twice the size should be twice as wide: %v and %v", small.x, large.x)

	image := create_image(160, 60, {1, 1, 1, 1})
	defer destroy_image(&image)
	position := [2]f32{10, 12}
	render_image_text(&image, font, "Drills 42", position, 20, {0, 0, 0, 1})
	inked, outside, darkest := 0, 0, 255
	for y in 0 ..< 60 {
		for x in 0 ..< 160 {
			value := int(image.pixels[y * 160 + x].r)
			if value == 255 do continue
			inked += 1
			darkest = min(darkest, value)
			// The box is the measured size, with a pixel of slack for edges that round outwards
			if f32(x) < position.x - 1 || f32(x) > position.x + small.x + 1 || f32(y) < position.y - 1 || f32(y) > position.y + small.y + 1 do outside += 1
		}
	}
	testing.expectf(t, inked > 100, "only %v pixels inked", inked)
	testing.expect_value(t, darkest, 0) // the strokes' middles are covered whole
	testing.expect_value(t, outside, 0)
}

@(test)
a_png_written_reads_back_byte_for_byte :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	image := create_image(7, 5, {0.2, 0.4, 0.6, 1})
	defer destroy_image(&image)
	render_image_pixel(&image, {3, 2}, {1, 0, 0, 0.5})
	image.pixels[0] = {1, 2, 3, 0} // a clear pixel keeps its colour bytes: the file is not premultiplied

	path := fmt.tprintf("%s/matchbox_image_test.png", os.get_env_alloc("TEMP", context.temp_allocator))
	defer os.remove(path)
	testing.expect(t, write_image_png(image, path))

	width, height, channels:i32
	loaded := stbi.load(strings.clone_to_cstring(path, context.temp_allocator), &width, &height, &channels, 4)
	testing.expect(t, loaded != nil)
	if loaded == nil do return
	defer stbi.image_free(loaded)
	testing.expect_value(t, [2]i32{width, height}, [2]i32{7, 5})
	read := slice.reinterpret([][4]u8, loaded[:7 * 5 * 4])
	testing.expect(t, slice.equal(read, image.pixels))
}

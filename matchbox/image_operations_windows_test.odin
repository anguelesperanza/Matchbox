#+build windows

package matchbox

/*
	Making, reading and reshaping images (image.odin) and loading them (image_windows.odin), pixel by pixel. The bilinear
	values were worked out apart from the code, in Python with the sRGB formulas: a quarter of white in linear light is 137,
	three quarters 225
*/

import "base:runtime"
import "core:fmt"
import core_image "core:image"
import "core:image/qoi"
import "core:mem"
import "core:os"
import "core:sync"
import "core:testing"
import stbi "vendor:stb/image"

// A width x height image whose pixel (x, y) is {x, y, 10 * x + y, 255}, so any pixel says where it came from
@(private = "file")
create_numbered_image :: proc(width, height:i32) -> Image {
	image := create_image(width, height)
	for y in 0 ..< height {
		for x in 0 ..< width do image.pixels[int(y) * int(width) + int(x)] = {u8(x), u8(y), u8(10 * x + y), 255}
	}
	return image
}

@(private = "file")
numbered :: proc(x, y:i32) -> [4]u8 {
	return {u8(x), u8(y), u8(10 * x + y), 255}
}

@(test)
an_image_from_pixels_is_a_copy_and_reads_back_with_clear_off_the_edge :: proc(t:^testing.T) {
	pixels := [?][4]u8{{1, 2, 3, 4}, {5, 6, 7, 8}, {9, 10, 11, 12}, {13, 14, 15, 16}, {17, 18, 19, 20}, {21, 22, 23, 24}}
	image := create_image_from_pixels(pixels[:], 3, 2)
	defer destroy_image(&image)
	pixels[0] = {99, 99, 99, 99} // the image has its own
	testing.expect_value(t, get_image_pixel(image, {0, 0}), [4]u8{1, 2, 3, 4})
	testing.expect_value(t, get_image_pixel(image, {2, 0}), [4]u8{9, 10, 11, 12})
	testing.expect_value(t, get_image_pixel(image, {0, 1}), [4]u8{13, 14, 15, 16})
	testing.expect_value(t, get_image_pixel(image, {2, 1}), [4]u8{21, 22, 23, 24})
	testing.expect_value(t, get_image_pixel(image, {3, 0}), [4]u8{})
	testing.expect_value(t, get_image_pixel(image, {-1, 0}), [4]u8{})
	testing.expect_value(t, get_image_pixel(image, {0, 2}), [4]u8{})
}

@(test)
a_crop_keeps_its_size_and_is_clear_past_the_source :: proc(t:^testing.T) {
	source := create_numbered_image(3, 3)
	defer destroy_image(&source)
	cropped := crop_image(source, {1, 1}, {3, 3})
	defer destroy_image(&cropped)
	testing.expect_value(t, cropped.width, 3)
	testing.expect_value(t, cropped.height, 3)
	testing.expect_value(t, get_image_pixel(cropped, {0, 0}), numbered(1, 1))
	testing.expect_value(t, get_image_pixel(cropped, {1, 1}), numbered(2, 2))
	testing.expect_value(t, get_image_pixel(cropped, {2, 0}), [4]u8{}) // source x 3: past the edge
	testing.expect_value(t, get_image_pixel(cropped, {0, 2}), [4]u8{})
	testing.expect_value(t, get_image_pixel(source, {1, 1}), numbered(1, 1)) // the source is untouched
}

@(test)
flips_mirror_and_quarter_turns_go_counter_clockwise :: proc(t:^testing.T) {
	source := create_numbered_image(3, 2)
	defer destroy_image(&source)

	across := flip_image(source, .HORIZONTAL)
	defer destroy_image(&across)
	down := flip_image(source, .VERTICAL)
	defer destroy_image(&down)
	for y in i32(0) ..< 2 {
		for x in i32(0) ..< 3 {
			testing.expect_value(t, get_image_pixel(across, {x, y}), numbered(2 - x, y))
			testing.expect_value(t, get_image_pixel(down, {x, y}), numbered(x, 1 - y))
		}
	}

	// A quarter turn counter-clockwise: 2 wide, 3 tall, the source's right column along the top, its left along the bottom
	turned := rotate_image(source, 1)
	defer destroy_image(&turned)
	testing.expect_value(t, turned.width, 2)
	testing.expect_value(t, turned.height, 3)
	testing.expect_value(t, get_image_pixel(turned, {0, 0}), numbered(2, 0))
	testing.expect_value(t, get_image_pixel(turned, {1, 0}), numbered(2, 1))
	testing.expect_value(t, get_image_pixel(turned, {0, 2}), numbered(0, 0))
	testing.expect_value(t, get_image_pixel(turned, {1, 2}), numbered(0, 1))

	// Half a turn is both flips; -1 is 3; a whole turn is the source
	half := rotate_image(source, 2)
	defer destroy_image(&half)
	clockwise := rotate_image(source, -1)
	defer destroy_image(&clockwise)
	three := rotate_image(source, 3)
	defer destroy_image(&three)
	whole := rotate_image(source, 4)
	defer destroy_image(&whole)
	back := rotate_image(turned, -1)
	defer destroy_image(&back)
	testing.expect_value(t, clockwise.width, 2)
	for y in i32(0) ..< 2 {
		for x in i32(0) ..< 3 {
			testing.expect_value(t, get_image_pixel(half, {x, y}), numbered(2 - x, 1 - y))
			testing.expect_value(t, get_image_pixel(whole, {x, y}), numbered(x, y))
			testing.expect_value(t, get_image_pixel(back, {x, y}), numbered(x, y))
		}
	}
	for y in i32(0) ..< 3 {
		for x in i32(0) ..< 2 do testing.expect_value(t, get_image_pixel(clockwise, {x, y}), get_image_pixel(three, {x, y}))
	}
	// Clockwise brings the left column to the top, bottom first
	testing.expect_value(t, get_image_pixel(clockwise, {0, 0}), numbered(0, 1))
}

@(test)
nearest_resizing_repeats_and_skips_whole_pixels :: proc(t:^testing.T) {
	source := create_numbered_image(2, 2)
	defer destroy_image(&source)
	bigger := resize_image(source, 4, 4, .POINT)
	defer destroy_image(&bigger)
	for y in i32(0) ..< 4 {
		for x in i32(0) ..< 4 do testing.expect_value(t, get_image_pixel(bigger, {x, y}), numbered(x / 2, y / 2))
	}

	wide := create_numbered_image(4, 1)
	defer destroy_image(&wide)
	smaller := resize_image(wide, 2, 1, .POINT)
	defer destroy_image(&smaller)
	// Pixel 0's centre lands on source x 1.0, pixel 1's on 3.0
	testing.expect_value(t, get_image_pixel(smaller, {0, 0}), numbered(1, 0))
	testing.expect_value(t, get_image_pixel(smaller, {1, 0}), numbered(3, 0))
}

@(test)
bilinear_resizing_blends_in_linear_light_weighted_by_alpha :: proc(t:^testing.T) {
	black_white := [?][4]u8{{0, 0, 0, 255}, {255, 255, 255, 255}}
	source := create_image_from_pixels(black_white[:], 2, 1)
	defer destroy_image(&source)
	resized := resize_image(source, 4, 1)
	defer destroy_image(&resized)
	// Centres at source x -0.25 (the edge pixel), 0.25, 0.75 and 1.25: none, a quarter, three quarters and all white
	testing.expect_value(t, get_image_pixel(resized, {0, 0}), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, get_image_pixel(resized, {1, 0}), [4]u8{137, 137, 137, 255})
	testing.expect_value(t, get_image_pixel(resized, {2, 0}), [4]u8{225, 225, 225, 255})
	testing.expect_value(t, get_image_pixel(resized, {3, 0}), [4]u8{255, 255, 255, 255})

	// Red beside clear: the edge fades out in alpha but stays red, where blending the bytes would darken it to 191
	red_clear := [?][4]u8{{255, 0, 0, 255}, {0, 0, 0, 0}}
	edge := create_image_from_pixels(red_clear[:], 2, 1)
	defer destroy_image(&edge)
	faded := resize_image(edge, 4, 1)
	defer destroy_image(&faded)
	testing.expect_value(t, get_image_pixel(faded, {1, 0}), [4]u8{255, 0, 0, 191})
	testing.expect_value(t, get_image_pixel(faded, {2, 0}), [4]u8{255, 0, 0, 64})
	testing.expect_value(t, get_image_pixel(faded, {3, 0}), [4]u8{})
}

// Every image made through an allocator of its own is freed back to it by destroy alone: nothing left, nothing freed twice
// or to the wrong place. The test's own context.allocator is tracked too, so a free sent there would show as a bad free
@(test)
images_are_freed_through_the_allocator_they_were_made_with :: proc(t:^testing.T) {
	tracking:mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, runtime.heap_allocator())
	defer mem.tracking_allocator_destroy(&tracking)
	allocator := mem.tracking_allocator(&tracking)

	pixels := [?][4]u8{{1, 2, 3, 4}, {5, 6, 7, 8}}
	images := [?]Image{
		create_image(3, 2, allocator = allocator),
		create_image_from_pixels(pixels[:], 2, 1, allocator),
		{},
		{},
		{},
		{},
	}
	images[2] = crop_image(images[0], {1, 0}, {2, 2}, allocator)
	images[3] = resize_image(images[0], 6, 4, allocator = allocator)
	images[4] = flip_image(images[0], .VERTICAL, allocator)
	images[5] = rotate_image(images[0], 1, allocator)
	testing.expect_value(t, len(tracking.allocation_map), 6)
	for &image in images {
		testing.expect(t, image.allocator.data == allocator.data, "an image did not record its allocator")
		destroy(&image)
	}
	testing.expect_value(t, len(tracking.allocation_map), 0)
	testing.expect_value(t, len(tracking.bad_free_array), 0)

	empty:Image
	destroy_image(&empty) // a zero image has nothing to free and no allocator to free it to
}

@(test)
an_image_written_as_a_png_loads_back_the_same_from_the_images_folder :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	// The asset folders are mbi's: the lock order the asset tests use
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_asset, saved_target := mbi.asset_path, mbi.target_asset_path
	defer mbi.asset_path, mbi.target_asset_path = saved_asset, saved_target

	root := fmt.tprintf("%s/matchbox_load_image_test/", os.get_env_alloc("TEMP", context.temp_allocator))
	defer os.remove_all(root)
	os.remove_all(root)
	_ = os.make_directory_all(fmt.tprintf("%sshared/images", root))
	mbi.asset_path = fmt.tprintf("%sshared/", root)
	mbi.target_asset_path = fmt.tprintf("%spc/", root)

	source := create_numbered_image(5, 3)
	defer destroy_image(&source)
	source.pixels[7].a = 40 // see-through survives too
	testing.expect(t, write_image_png(source, fmt.tprintf("%sshared/images/numbered.png", root)), "the PNG was not written")

	// Loaded through an allocator of its own, which destroy gives the pixels back to
	tracking:mem.Tracking_Allocator
	mem.tracking_allocator_init(&tracking, runtime.heap_allocator())
	defer mem.tracking_allocator_destroy(&tracking)
	loaded, ok := load_image_checked("numbered.png", mem.tracking_allocator(&tracking))
	defer {
		destroy_image(&loaded)
		testing.expect_value(t, len(tracking.allocation_map), 0)
		testing.expect_value(t, len(tracking.bad_free_array), 0)
	}
	testing.expect(t, ok, "the PNG did not load")
	testing.expect_value(t, loaded.width, 5)
	testing.expect_value(t, loaded.height, 3)
	if ok && len(loaded.pixels) == len(source.pixels) {
		for pixel, index in source.pixels do testing.expectf(t, loaded.pixels[index] == pixel, "pixel %v: %v, wanted %v", index, loaded.pixels[index], pixel)
	}

	_, ok = load_image_checked("missing.png")
	testing.expect(t, !ok, "a missing image was ok")
}

@(test)
jpeg_bmp_tga_and_qoi_files_load_like_a_png :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_asset, saved_target := mbi.asset_path, mbi.target_asset_path
	defer mbi.asset_path, mbi.target_asset_path = saved_asset, saved_target

	root := fmt.tprintf("%s/matchbox_load_image_formats_test/", os.get_env_alloc("TEMP", context.temp_allocator))
	defer os.remove_all(root)
	os.remove_all(root)
	_ = os.make_directory_all(fmt.tprintf("%sshared/images", root))
	mbi.asset_path = fmt.tprintf("%sshared/", root)
	mbi.target_asset_path = fmt.tprintf("%spc/", root)

	// A smooth image, so JPEG's loss stays small; see-through where the format keeps alpha
	WIDTH :: 16
	HEIGHT :: 8
	rgba:[WIDTH * HEIGHT][4]u8
	for y in 0 ..< HEIGHT {
		for x in 0 ..< WIDTH do rgba[y * WIDTH + x] = {u8(x * 16), u8(y * 32), 128, u8(255 - x * 8)}
	}
	rgb:[WIDTH * HEIGHT][3]u8
	grey:[WIDTH * HEIGHT]u8
	for pixel, index in rgba {
		rgb[index] = pixel.rgb
		grey[index] = pixel.r
	}
	folder := fmt.tprintf("%sshared/images/", root)
	path :: proc(folder, name:string) -> cstring {
		return fmt.ctprintf("%s%s", folder, name)
	}
	// stb writes these, an encoder other than the core:image decoders load_image reads them with. TGA is run-length coded
	testing.expect(t, stbi.write_bmp(path(folder, "rgb.bmp"), WIDTH, HEIGHT, 3, &rgb) != 0)
	testing.expect(t, stbi.write_tga(path(folder, "rgba.tga"), WIDTH, HEIGHT, 4, &rgba) != 0)
	testing.expect(t, stbi.write_jpg(path(folder, "rgb.jpg"), WIDTH, HEIGHT, 3, &rgb, 100) != 0)
	testing.expect(t, stbi.write_jpg(path(folder, "grey.jpg"), WIDTH, HEIGHT, 1, &grey, 100) != 0)
	// stb has no QOI writer
	qoi_source := core_image.Image{width = WIDTH, height = HEIGHT, channels = 4, depth = 8}
	append(&qoi_source.pixels, ..([^]u8)(&rgba[0])[:len(rgba) * 4])
	defer delete(qoi_source.pixels)
	testing.expect_value(t, qoi.save_to_file(string(path(folder, "rgba.qoi")), &qoi_source), nil)

	Case :: struct {
		name:string,
		alpha:bool, // the format kept it; otherwise opaque
		grey:bool,
		tolerance:int, // JPEG is lossy: at quality 100 measured 2 for RGB, 0 for grey
	}
	for file in ([?]Case{{"rgb.bmp", false, false, 0}, {"rgba.tga", true, false, 0}, {"rgba.qoi", true, false, 0}, {"rgb.jpg", false, false, 4}, {"grey.jpg", false, true, 2}}) {
		loaded, ok := load_image_checked(file.name)
		defer destroy_image(&loaded)
		if !testing.expectf(t, ok, "%v did not load", file.name) do continue
		testing.expectf(t, loaded.width == WIDTH && loaded.height == HEIGHT, "%v: %v x %v", file.name, loaded.width, loaded.height)
		if len(loaded.pixels) != len(rgba) do continue
		worst := 0
		for pixel, index in rgba {
			want := pixel
			if !file.alpha do want.a = 255
			if file.grey do want.rgb = pixel.r
			for channel in 0 ..< 4 do worst = max(worst, abs(int(loaded.pixels[index][channel]) - int(want[channel])))
		}
		testing.expectf(t, worst <= file.tolerance, "%v: off by up to %v, allowed %v", file.name, worst, file.tolerance)
	}
}

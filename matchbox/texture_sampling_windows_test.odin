#+build windows

package matchbox

/*
	Wrap modes, uv rectangles and mipmaps drawn on each API NRI has (D3D12 and D3D11 on WARP, Vulkan on the GPU when there
	is one) and read back. The textures are a few flat colours drawn with POINT, so which texel lands on which pixel is
	sums by hand; the mipmap checks expect the grey of black and white light mixed, sRGB 188
*/

import "core:log"
import "core:math/linalg"
import "core:sync"
import "core:testing"

import nri "nri"

@(private="file")
Sampling_Api :: struct {
	api:nri.GraphicsAPIEnum,
	software:bool,
	name:string,
}

@(private="file")
SAMPLING_APIS :: [3]Sampling_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}

// What a check changes in `mbi`, put back afterwards
@(private="file")
Saved_Sampling :: struct {
	backend:Backend_State,
	opaque_items:[dynamic]Render_Item,
	transparent_items:[dynamic]Render_Item,
	camera_active:bool,
	state:Render_Target_State,
}

/*Runs `check` once on each API that starts, with the device up. Skipped APIs are logged, not failed*/
@(private="file")
run_on_each_api :: proc(t:^testing.T, check:proc(t:^testing.T, name:string)) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved := Saved_Sampling{mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state}
	for entry in SAMPLING_APIS {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		if !start_test_gpu({16, 16}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check(t, entry.name)
		stop_test_gpu()
	}
	mbi.backend = saved.backend
	mbi.opaque_items, mbi.transparent_items = saved.opaque_items, saved.transparent_items
	mbi.camera_active, mbi.render_target_state = saved.camera_active, saved.state
}

@(private="file")
read_row :: proc(target:Render_Target, y:int) -> [][4]u8 {
	pixels := read_render_target_pixels(target, context.temp_allocator)
	row := make([][4]u8, target.width, context.temp_allocator)
	for &pixel, x in row {
		at := (y * int(target.width) + x) * 4
		pixel = {pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3]}
	}
	return row
}

/*`texture` over the whole of a `width` x `height` target with no depth, its uvs `uv_rectangle`*/
@(private="file")
draw_texture_over_target :: proc(target:^Render_Target, texture:Texture, uv_rectangle:[4]f32 = {0, 0, 1, 1}) {
	render_target_start(target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(f32(target.height))) // one unit a pixel
	model := calculate_model_matrix({0, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {f32(target.width), f32(target.height), 1})
	render_mesh(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, texture, uv_rectangle)
	camera_end()
	render_target_end()
}

@(private="file")
RED_PIXEL :: [4]u8{255, 0, 0, 255}
@(private="file")
BLUE_PIXEL :: [4]u8{0, 0, 255, 255}

@(test)
repeat_tiles_past_the_edge_and_clamp_carries_the_edge_on :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t:^testing.T, name:string) {
		pixels := [2][4]u8{RED_PIXEL, BLUE_PIXEL}
		texture := create_texture_from_pixels(&pixels, 2, 1, .POINT)
		defer destroy_texture(texture)
		target := create_render_target({width = 8, height = 2, no_depth = true})
		defer destroy_render_target(&target)

		// u from 0 to 2 across eight pixels: two pixels a texel
		texture.wrap = .REPEAT
		draw_texture_over_target(&target, texture, {0, 0, 2, 1})
		repeated := read_row(target, 0)
		testing.expectf(t, repeated[1] == RED_PIXEL && repeated[3] == BLUE_PIXEL && repeated[5] == RED_PIXEL && repeated[7] == BLUE_PIXEL, "%v: REPEAT gave %v", name, repeated)

		texture.wrap = .CLAMP
		draw_texture_over_target(&target, texture, {0, 0, 2, 1})
		clamped := read_row(target, 0)
		testing.expectf(t, clamped[1] == RED_PIXEL && clamped[3] == BLUE_PIXEL && clamped[5] == BLUE_PIXEL && clamped[7] == BLUE_PIXEL, "%v: CLAMP gave %v", name, clamped)
	})
}

@(test)
a_uv_rectangle_shows_only_its_part_of_the_texture :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t:^testing.T, name:string) {
		green := [4]u8{0, 255, 0, 255}
		white := [4]u8{255, 255, 255, 255}
		pixels := [4][4]u8{RED_PIXEL, green, BLUE_PIXEL, white}
		texture := create_texture_from_pixels(&pixels, 4, 1, .POINT)
		defer destroy_texture(texture)
		target := create_render_target({width = 4, height = 2, no_depth = true})
		defer destroy_render_target(&target)

		// The right half, pixels 2 and 3, stretched over four: blue, blue, white, white
		region := calculate_texture_uv_rectangle(texture, {2, 0, 2, 1})
		testing.expect_value(t, region, [4]f32{0.5, 0, 1, 1})
		draw_texture_over_target(&target, texture, region)
		row := read_row(target, 0)
		testing.expectf(t, row[0] == BLUE_PIXEL && row[1] == BLUE_PIXEL && row[2] == white && row[3] == white, "%v: the region gave %v", name, row)
	})
}

/*Whether every channel of the pixel is the 188 of a black and white check averaged in linear light, give or take rounding*/
@(private="file")
is_mixed_grey :: proc(pixel:[4]u8) -> bool {
	for channel in pixel.rgb do if channel < 185 || channel > 191 do return false
	return true
}

@(test)
a_mipmapped_texture_drawn_small_is_the_average_of_its_pixels :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t:^testing.T, name:string) {
		// A one-pixel black and white check, 16x16, drawn 2x2: level 3 is what is read, every pixel of it grey
		check:[16 * 16][4]u8
		for &pixel, index in check do pixel = {255, 255, 255, 255} if (index % 16 + index / 16) % 2 == 0 else {0, 0, 0, 255}
		texture := create_texture_from_pixels(&check, 16, 16, .LINEAR, mipmaps = true)
		defer destroy_texture(texture)
		testing.expect_value(t, texture.mip_count, 5)
		target := create_render_target({width = 2, height = 2, no_depth = true})
		defer destroy_render_target(&target)
		draw_texture_over_target(&target, texture)
		row := read_row(target, 0)
		testing.expectf(t, is_mixed_grey(row[0]) && is_mixed_grey(row[1]), "%v: the small check gave %v", name, row)
	})
}

/*An 8x8 one-pixel check drawn into `target`'s whole picture, then the target drawn 1x1: its last level, made on the GPU*/
@(private="file")
check_target_mipmaps :: proc(t:^testing.T, name:string, samples:i32) {
	checked := create_render_target({width = 8, height = 8, no_depth = true, mipmaps = true, samples = samples})
	defer destroy_render_target(&checked)
	testing.expect_value(t, checked.texture.mip_count, 4)
	render_target_start(&checked, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(8))
	for y in 0 ..< 8 do for x in 0 ..< 8 {
		if (x + y) % 2 == 0 do render_rectangle({f32(x) - 3.5, 3.5 - f32(y), 0}, {1, 1}, {1, 1, 1, 1})
	}
	camera_end()
	render_target_end()
	full := read_row(checked, 0)
	testing.expectf(t, full[0] == [4]u8{255, 255, 255, 255} && full[1] == [4]u8{0, 0, 0, 255}, "%v: the check itself is %v", name, full[:2])

	checked.texture.filter = .LINEAR
	small := create_render_target({width = 1, height = 1, no_depth = true})
	defer destroy_render_target(&small)
	draw_texture_over_target(&small, checked.texture)
	pixel := read_row(small, 0)[0]
	testing.expectf(t, is_mixed_grey(pixel), "%v, %v samples: the target drawn 1x1 gave %v", name, samples, pixel)
}

@(test)
a_render_target_with_mipmaps_makes_its_small_levels_on_the_gpu :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t:^testing.T, name:string) {
		check_target_mipmaps(t, name, 1)
		check_target_mipmaps(t, name, 4) // resolved into the first level, then the chain as before
	})
}

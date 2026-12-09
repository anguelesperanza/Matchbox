#+build windows

package matchbox

/*
	render_post_processed_target on WARP, read back from the windowless frame's own target, the "screen". The scene is a 32 x 32 RGBA16F
	target: a white square drawn ADDITIVE four times is 4.0 in linear light, brighter than any colour can be, which is what blooms
*/

import "core:sync"
import "core:testing"

@(private = "file")
SIZE :: 32

@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
	draw_state:        Draw_State,
	window_size:       [2]i32,
}

// The scene: black, with a 4 x 4 square in the middle `layers` times as bright as `color`
@(private = "file")
draw_scene :: proc(scene:^Render_Target, color:[4]f32, layers:int) {
	render_target_start(scene, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	set_blend_mode(.ADDITIVE)
	for _ in 0 ..< layers do render_rectangle({0, 0, 0}, {4, 4}, color)
	set_blend_mode(nil)
	camera_end()
	render_target_end()
}

@(private = "file")
draw_post :: proc(scene:Render_Target, settings:Post_Settings) -> []u8 {
	end_gpu_windowless_frame()
	begin_gpu_windowless_frame({SIZE, SIZE})
	render_post_processed_target(scene, settings, .STRETCH)
	pixels, _ := read_window_pixels(context.temp_allocator)
	return pixels
}

@(test)
post_processing_blooms_grades_and_passes_through :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved := Saved_Device{mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.draw_state, mbi.window_size}
	defer {
		mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active = saved.backend, saved.opaque_items, saved.transparent_items, saved.camera_active
		mbi.render_target_state, mbi.draw_state, mbi.window_size = saved.state, saved.draw_state, saved.window_size
	}
	mbi.opaque_items, mbi.transparent_items, mbi.render_target_state = {}, {}, {}
	mbi.window_size = {SIZE, SIZE}
	if !testing.expect(t, start_test_gpu({SIZE, SIZE}), "no D3D12 WARP device") do return
	defer stop_test_gpu()

	scene := create_render_target({width = SIZE, height = SIZE, no_depth = true, format = .RGBA16F})
	defer destroy_render_target(&scene)

	// Nothing on: the scene as it is, clamped at white
	draw_scene(&scene, {0.5, 0.25, 1, 1}, 1)
	plain := draw_post(scene, {})
	end_gpu_windowless_frame()
	begin_gpu_windowless_frame({SIZE, SIZE})
	render_upscaled_target(scene, .STRETCH)
	upscaled, _ := read_window_pixels(context.temp_allocator)
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			if pixel_at(plain, SIZE, x, y) != pixel_at(upscaled, SIZE, x, y) {
				testing.expectf(t, false, "(%d, %d): the post pass gave %v, render_upscaled_target %v", x, y, pixel_at(plain, SIZE, x, y), pixel_at(upscaled, SIZE, x, y))
				break
			}
		}
	}
	testing.expect_value(t, pixel_at(plain, SIZE, 16, 16), [4]u8{127, 64, 255, 255}) // sRGB 0.5 and 0.25 in, the same out
	testing.expect_value(t, pixel_at(plain, SIZE, 8, 16), [4]u8{0, 0, 0, 255})

	// A square at 4.0 glows past its edges with bloom, and not without; Reinhard brings its middle to 4 / 5
	draw_scene(&scene, WHITE, 4)
	sharp := draw_post(scene, {tonemap = .REINHARD})
	glowing := draw_post(scene, {bloom = {enabled = true}, tonemap = .REINHARD})
	testing.expectf(t, pixel_at(sharp, SIZE, 16, 16).r == 231, "Reinhard on 4.0 gave %v", pixel_at(sharp, SIZE, 16, 16))
	testing.expect_value(t, pixel_at(sharp, SIZE, 16 + 5, 16), [4]u8{0, 0, 0, 255})
	near := pixel_at(glowing, SIZE, 16 + 4, 16).r
	far := pixel_at(glowing, SIZE, 16 + 9, 16).r
	testing.expectf(t, near > 40 && far > 0 && far < near, "the glow round the square: %v two texels out, %v seven", near, far)
	testing.expectf(t, pixel_at(glowing, SIZE, 16, 16).r > 231, "the square's own middle did not gain from its glow: %v", pixel_at(glowing, SIZE, 16, 16))
	// The glow is round the square, not off to one side: the four sides alike
	left, up, down := pixel_at(glowing, SIZE, 16 - 5, 16).r, pixel_at(glowing, SIZE, 16, 16 - 5).r, pixel_at(glowing, SIZE, 16, 16 + 4).r
	testing.expectf(t, abs(int(left) - int(near)) <= 12 && abs(int(up) - int(near)) <= 12 && abs(int(down) - int(near)) <= 12, "the glow is lopsided: right %v left %v up %v down %v", near, left, up, down)

	// Under the threshold nothing glows: a square at 0.8 with the default threshold of 1 and a knee of 0.1
	draw_scene(&scene, {0.9, 0.9, 0.9, 1}, 1)
	dim := draw_post(scene, {bloom = {enabled = true, knee = 0.1}})
	testing.expect_value(t, pixel_at(dim, SIZE, 16 + 4, 16), [4]u8{0, 0, 0, 255})

	// The grade: no saturation leaves grey, half the gain darkens, and a grade left at its defaults changes nothing
	draw_scene(&scene, {1, 0.25, 0.25, 1}, 1)
	ungraded := pixel_at(draw_post(scene, {}), SIZE, 16, 16)
	neutral := pixel_at(draw_post(scene, {grade = {enabled = true}}), SIZE, 16, 16)
	grey := pixel_at(draw_post(scene, {grade = {enabled = true, saturation = 0.001}}), SIZE, 16, 16)
	darker := pixel_at(draw_post(scene, {grade = {enabled = true, gain = {0.5, 0.5, 0.5}}}), SIZE, 16, 16)
	for channel in 0 ..< 3 {
		testing.expectf(t, abs(int(neutral[channel]) - int(ungraded[channel])) <= 1, "a neutral grade changed %v to %v", ungraded, neutral)
	}
	testing.expectf(t, abs(int(grey.r) - int(grey.g)) <= 1 && abs(int(grey.g) - int(grey.b)) <= 1, "saturation 0.001 left colour: %v", grey)
	// Half the gain in display space is half the shown value
	testing.expectf(t, abs(int(darker.r) - int(ungraded.r) / 2) <= 2, "gain 0.5 gave %v from %v", darker, ungraded)
}

/*
	Tonemap.POST: a white floor under a sun of intensity 4 is 4.0 in the target, which the post pass's Reinhard brings to 0.8 (231). Under
	NONE the lit shader clamps it to 1 first, which Reinhard makes 0.5 (188)
*/
@(test)
tonemap_post_leaves_bright_light_for_the_post_pass :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved := Saved_Device{mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.draw_state, mbi.window_size}
	saved_lighting := mbi.lighting
	defer {
		mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active = saved.backend, saved.opaque_items, saved.transparent_items, saved.camera_active
		mbi.render_target_state, mbi.draw_state, mbi.window_size = saved.state, saved.draw_state, saved.window_size
		mbi.lighting = saved_lighting
	}
	mbi.opaque_items, mbi.transparent_items, mbi.render_target_state = {}, {}, {}
	mbi.window_size = {SIZE, SIZE}
	if !testing.expect(t, start_test_gpu({SIZE, SIZE}), "no D3D12 WARP device") do return
	defer stop_test_gpu()

	scene := create_render_target({width = SIZE, height = SIZE, format = .RGBA16F})
	defer destroy_render_target(&scene)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)
	sun := create_directional_light({0, -1, 0})
	sun.specular = {}
	sun.intensity = 4
	set_lights({sun})

	middles:[2]u8
	for tonemap, index in ([2]Tonemap{.POST, .NONE}) {
		set_lighting({enabled = true, tonemap = tonemap})
		render_target_start(&scene, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(floor)
		camera_end()
		render_target_end()
		middles[index] = pixel_at(draw_post(scene, {tonemap = .REINHARD}), SIZE, 16, 16).r
	}
	testing.expectf(t, abs(int(middles[0]) - 231) <= 2, "POST then Reinhard gave %v, wanted 4 / 5 (231)", middles[0])
	testing.expectf(t, abs(int(middles[1]) - 188) <= 2, "NONE then Reinhard gave %v, wanted 1 / 2 (188)", middles[1])
}

@(test)
bloom_levels_halve_until_they_would_be_too_small :: proc(t:^testing.T) {
	sizes, count := calculate_bloom_level_sizes({1280, 720}, 5)
	testing.expect_value(t, count, 5)
	testing.expect_value(t, sizes[0], [2]i32{640, 360})
	testing.expect_value(t, sizes[4], [2]i32{40, 23}) // 360, 180, 90, 45, 23: rounded up, so an odd size loses no row
	_, small := calculate_bloom_level_sizes({16, 16}, 8)
	testing.expect_value(t, small, 3) // 8, 4, 2; 1 would blur nothing more
	filled := calculate_post_settings({bloom = {levels = 99}, grade = {gain = {0, 2, 0}}})
	testing.expect_value(t, filled.bloom.levels, MAX_BLOOM_LEVELS)
	testing.expect_value(t, filled.grade.gain, [3]f32{1, 2, 1})
	testing.expect_value(t, filled.grade.saturation, 1)
}

@(private = "file")
pixel_at :: proc(pixels:[]u8, width, x, y:int) -> [4]u8 {
	offset := (y * width + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

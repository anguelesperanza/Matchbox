#+build windows

package matchbox

/*
	Render targets drawn on a real device (D3D12 on WARP, the software one; gpu_test_device_windows_test.odin) and read back pixel by pixel.
	The expected colours are chosen so the maths is by hand: channels are 0 or 1 (which sRGB leaves alone), and the
	one grey is checked against the sRGB curve worked out separately (an API colour of 0.5 is sRGB since P4, and reads 127 or 128)
*/

import "core:math"
import "core:math/linalg"
import "core:log"
import "core:sync"
import "core:testing"
import "core:time"

import win "core:sys/windows"

// What the test changes in `mbi`, put back afterwards
@(private="file")
Saved_Device :: struct {
	backend:Backend_State,
	opaque_items:[dynamic]Render_Item,
	transparent_items:[dynamic]Render_Item,
	sprite_mesh:Mesh,
	camera_active:bool,
	state:Render_Target_State,
}

@(private="file")
start_device :: proc() -> (saved:Saved_Device, ok:bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.sprite_mesh, mbi.camera_active, mbi.render_target_state}
	if !start_test_gpu() do return saved, false
	mbi.opaque_items = {}
	mbi.transparent_items = {}
	return saved, true
}

@(private="file")
stop_device :: proc(saved:Saved_Device) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items = saved.opaque_items
	mbi.transparent_items = saved.transparent_items
	mbi.sprite_mesh = saved.sprite_mesh
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	sync.mutex_unlock(&render_queue_lock)
}

@(private="file")
read_target :: proc(target:Render_Target) -> []u8 {
	return read_render_target_pixels(target, context.temp_allocator)
}

@(private="file")
pixel_at :: proc(pixels:[]u8, width, x, y:int) -> [4]u8 {
	offset := (y * width + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

@(test)
a_scene_drawn_into_a_target_reads_back_exactly :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return // no software device: nothing to check here

	// 64x32 pixels, a camera 32 units tall: one unit a pixel, x from -32 to 32 and y from 16 to -16
	scene := create_render_target({width = 64, height = 32})
	defer destroy_render_target(&scene)

	render_target_start(&scene, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_2d(32))
	// Four quadrants at the back (z -5), each 32x16 pixels
	render_rectangle({-16, 8, -5}, {32, 16}, {1, 0, 0, 1}) // top left: red
	render_rectangle({16, 8, -5}, {32, 16}, {0, 1, 0, 1}) // top right: green
	render_rectangle({-16, -8, -5}, {32, 16}, {0, 0, 1, 1}) // bottom left: blue
	render_rectangle({16, -8, -5}, {32, 16}, {1, 1, 1, 1}) // bottom right: white
	// Depth decides these two, not the order: the near yellow (z 1) is drawn first, the far magenta (z -1) second.
	// Yellow covers x -4..4, magenta x -2..6, both y -4..4, so x -2..4 is yellow and x 4..6 is magenta
	render_rectangle({0, 0, 1}, {8, 8}, {1, 1, 0, 1})
	render_rectangle({2, 0, -1}, {8, 8}, {1, 0, 1, 1})
	camera_end()
	render_target_end()

	pixels := read_target(scene)
	testing.expect_value(t, pixel_at(pixels, 64, 8, 4), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 64, 56, 4), [4]u8{0, 255, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 64, 8, 28), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, pixel_at(pixels, 64, 56, 28), [4]u8{255, 255, 255, 255})
	// Corners: the first and last pixel are the quadrants' own
	testing.expect_value(t, pixel_at(pixels, 64, 0, 0), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 64, 63, 31), [4]u8{255, 255, 255, 255})
	// The pair at the middle: pixel (35, 16) is world x 3.5: yellow; pixel (37, 16) is world x 5.5: magenta
	testing.expect_value(t, pixel_at(pixels, 64, 35, 16), [4]u8{255, 255, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 64, 37, 16), [4]u8{255, 0, 255, 255})
	// Pixel (31, 16), world x -0.5: both cover it, and the near one wins: yellow, though magenta was drawn after
	testing.expect_value(t, pixel_at(pixels, 64, 31, 16), [4]u8{255, 255, 0, 255})
}

@(test)
upscaling_by_two_repeats_every_pixel_and_a_grey_survives_the_round_trip :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	small := create_render_target({width = 8, height = 4, no_depth = true})
	defer destroy_render_target(&small)
	render_target_start(&small, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(4)) // one unit a pixel; a screen camera, since this target has no depth
	render_rectangle({-2, 1, 0}, {4, 2}, {1, 0, 0, 1}) // top left quarter
	render_rectangle({2, 1, 0}, {4, 2}, {0.5, 0.5, 0.5, 1}) // top right quarter: mid grey, sRGB 0.5 like every API colour
	render_rectangle({-3, -1, 0}, {2, 2}, {0, 0, 1, 1}) // bottom left, the first two columns
	camera_end()
	render_target_end()

	// Into a second target, 16x8: the draw size is the one being drawn into, so INTEGER is exactly x2
	big := create_render_target({width = 16, height = 8, no_depth = true})
	defer destroy_render_target(&big)
	render_target_start(&big, [4]f32{0, 0, 0, 1})
	render_upscaled_target(small, .INTEGER)
	render_target_end()

	source := read_target(small)
	result := read_target(big)
	for y in 0 ..< 8 {
		for x in 0 ..< 16 {
			testing.expect_value(t, pixel_at(result, 16, x, y), pixel_at(source, 8, x / 2, y / 2))
		}
	}
	testing.expect_value(t, pixel_at(source, 8, 1, 1), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_at(source, 8, 0, 3), [4]u8{0, 0, 255, 255})
	testing.expect_value(t, pixel_at(source, 8, 7, 3), [4]u8{0, 0, 0, 255}) // untouched: the clear colour

	// sRGB 0.5 is decoded to 0.214 and encoded back to 127.5. It went in once and came out once:
	// a target that did not decode on the way back would give 0.5 encoded again, 188
	grey := pixel_at(result, 16, 12, 2)
	testing.expect(t, int(grey.r) >= 127 && int(grey.r) <= 128, "the grey's red")
	testing.expect_value(t, grey.r, grey.g)
	testing.expect_value(t, grey.g, grey.b)
	testing.expect_value(t, grey, pixel_at(source, 8, 6, 1))
}

@(test)
linear_sampling_blends_where_point_sampling_does_not :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// Two pixels, red then blue, drawn into 8x1 targets of each filter
	for filter in Filter_Mode {
		pair := create_render_target({width = 2, height = 1, no_depth = true, filter = filter})
		render_target_start(&pair, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(1))
		render_rectangle({-0.5, 0, 0}, {1, 1}, {1, 0, 0, 1})
		render_rectangle({0.5, 0, 0}, {1, 1}, {0, 0, 1, 1})
		camera_end()
		render_target_end()

		wide := create_render_target({width = 8, height = 1, no_depth = true})
		render_target_start(&wide, [4]f32{0, 0, 0, 1})
		render_upscaled_target(pair, .STRETCH)
		render_target_end()

		pixels := read_target(wide)
		// Pixel 3 samples u = 3.5 / 8 = 0.4375, texel 0.875: between the two texel centres (0.5 and 1.5), mostly red
		middle := pixel_at(pixels, 8, 3, 0)
		if filter == .POINT {
			testing.expect_value(t, middle, [4]u8{255, 0, 0, 255})
			testing.expect_value(t, pixel_at(pixels, 8, 4, 0), [4]u8{0, 0, 255, 255})
		} else {
			testing.expect(t, middle.r > 0 && middle.b > 0 && middle.r < 255 && middle.b < 255, "a linear upscale blends the two")
			testing.expect(t, middle.r > middle.b, "and is closer to the nearer pixel")
		}
		destroy_render_target(&wide)
		destroy_render_target(&pair)
	}
}

@(test)
a_frame_with_an_internal_resolution_reaches_the_screen_scaled :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// A 16x8 "screen": the windowless frame's own target
	end_gpu_windowless_frame()
	begin_gpu_windowless_frame({16, 8})

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_window := mbi.window_size
	defer mbi.window_size = saved_window
	mbi.window_size = {16, 8}

	// 8x4 internal, scaled x2 to fill the screen exactly
	set_internal_resolution({width = 8, height = 4, fit = .INTEGER})
	begin_internal_frame()
	testing.expect_value(t, get_draw_size(), [2]i32{8, 4})
	camera_start(create_screen_camera(4)) // a unit an internal pixel
	render_rectangle({-2, 1, 0}, {4, 2}, {1, 0, 0, 1}) // the top left quarter, red
	camera_end()
	end_internal_frame()
	testing.expect_value(t, mbi.render_target_state.is_active, false)

	pixels, _ := read_window_pixels(context.temp_allocator)
	testing.expect_value(t, pixel_at(pixels, 16, 0, 0), [4]u8{255, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 16, 7, 3), [4]u8{255, 0, 0, 255}) // the last pixel of the red quarter
	testing.expect_value(t, pixel_at(pixels, 16, 8, 0), [4]u8{0, 0, 0, 255}) // beside it: the clear colour
	testing.expect_value(t, pixel_at(pixels, 16, 0, 4), [4]u8{0, 0, 0, 255})

	destroy_render_target(&mbi.render_target_state.internal_target)
	set_internal_resolution({})
}

@(test)
resizing_a_target_between_frames_keeps_it_drawable_and_costs_little :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	target := create_render_target({width = 64, height = 48, filter = .LINEAR})
	defer destroy_render_target(&target)

	testing.expect(t, resize_render_target(&target, 64, 48) == false, "the same size should do nothing")

	// A splitter being dragged: a new size every frame, drawn into each time and read back so the GPU has to finish
	started := time.now()
	FRAMES :: 120
	for frame in 0 ..< FRAMES {
		width := i32(65 + frame % 40)
		height := i32(48 + frame % 24)
		testing.expect(t, resize_render_target(&target, width, height), "a new size should resize")
		testing.expect_value(t, target.width, width)
		testing.expect_value(t, target.height, height)
		testing.expect_value(t, target.texture.filter, Filter_Mode.LINEAR) // kept across the resize

		render_target_start(&target, [4]f32{0, 0, 1, 1})
		camera_start(create_screen_camera(f32(height)))
		render_rectangle({0, 0, 0}, {4, 4}, {1, 0, 0, 1})
		camera_end()
		render_target_end()

		pixels := read_render_target_pixels(target, context.temp_allocator)
		middle := (int(height / 2) * int(width) + int(width / 2)) * 4
		if frame == FRAMES - 1 do testing.expect_value(t, [4]u8{pixels[middle], pixels[middle + 1], pixels[middle + 2], pixels[middle + 3]}, [4]u8{255, 0, 0, 255})
		free_all(context.temp_allocator)
	}
	per_frame := time.duration_milliseconds(time.since(started)) / FRAMES
	// Not an assertion on speed (a software device's numbers are not a GPU's): the figure goes in the plan, and a generous bound
	// only catches something gone badly wrong
	log.infof("resize + draw + read back: %.3f ms a frame on the software device", per_frame)
	testing.expect(t, per_frame < 50, "resizing a small target every frame should be cheap")
}

@(test)
the_window_screenshot_is_red_first_and_the_right_size :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// A 4x2 frame target, blue first as it is with a BGRA swapchain (get_frame_format), cleared to orange. The
	// clear goes through the sRGB encode, so the half comes back as either neighbour of 127.5
	end_gpu_windowless_frame()
	mbi.gpu.swapchain.format = .BGRA8_UNORM
	begin_gpu_windowless_frame({4, 2})
	clear_background({1, 0.5, 0, 1})
	pixels, size := read_window_pixels(context.temp_allocator)
	testing.expect_value(t, size, [2]i32{4, 2})
	testing.expect_value(t, len(pixels), 4 * 2 * 4)
	corner := pixel_at(pixels, 4, 3, 1)
	testing.expectf(t, corner.r == 255 && corner.b == 0 && corner.a == 255 && (corner.g == 127 || corner.g == 128), "red first, not blue first: %v", corner)
}

@(test)
the_minimum_window_size_is_grown_by_the_frame :: proc(t:^testing.T) {
	// A drawing area of 640x400 needs a window bigger than that by its borders and title bar, and by the same amount for any area
	style := i32(win.WS_OVERLAPPEDWINDOW)
	small := calculate_minimum_tracking_size({640, 400}, style)
	large := calculate_minimum_tracking_size({1280, 800}, style)
	testing.expect(t, small.x > 640 && small.y > 400)
	testing.expect_value(t, large.x - small.x, i32(640))
	testing.expect_value(t, large.y - small.y, i32(400))
}

// How many pixels of a picture are neither the black behind nor the white drawn: the ones an edge only half covers
count_blended_pixels :: proc(pixels:[]u8) -> int {
	count := 0
	for index := 0; index < len(pixels); index += 4 {
		if pixels[index] != 0 && pixels[index] != 255 do count += 1
	}
	return count
}

@(test)
a_multisampled_target_smooths_a_slanted_edge_and_a_plain_one_does_not :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	blended:[2]int
	for samples, index in ([2]i32{1, 4}) {
		target := create_render_target({width = 32, height = 32, samples = samples})
		defer destroy_render_target(&target)
		if samples == 4 do testing.expect(t, target.samples > 1, "WARP should do at least 2 samples")

		render_target_start(&target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(32))
		render_line({-12, -12, 0}, {12, 12, 0}, 6, {1, 1, 1, 1}) // a thick diagonal: two slanted edges
		camera_end()
		render_target_end()

		pixels := read_render_target_pixels(target, context.temp_allocator)
		blended[index] = count_blended_pixels(pixels)
		testing.expect_value(t, pixel_at(pixels, 32, 16, 16), [4]u8{255, 255, 255, 255}) // the middle of the line
		testing.expect_value(t, pixel_at(pixels, 32, 28, 3), [4]u8{0, 0, 0, 255}) // far from it
		free_all(context.temp_allocator)
	}
	testing.expect_value(t, blended[0], 0)
	testing.expect(t, blended[1] >= 20, "two slanted edges 34 pixels long should leave many half-covered pixels")

	// A resize keeps the sample count, and the new size is drawable
	target := create_render_target({width = 32, height = 32, samples = 4})
	defer destroy_render_target(&target)
	counted := target.samples
	testing.expect(t, resize_render_target(&target, 40, 24))
	testing.expect_value(t, target.samples, counted)
	render_target_start(&target, [4]f32{1, 0, 0, 1})
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)
	testing.expect_value(t, pixel_at(pixels, 40, 39, 23), [4]u8{255, 0, 0, 255})
}

// A lit white plane filling a small target, lit by the ambient alone (no lights), read back as its middle pixel
read_lit_plane :: proc(t:^testing.T, settings:Lighting_Settings) -> [4]u8 {
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)

	set_lights({})
	set_lighting(settings)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50)) // looking straight down at a plane whose normal is up: facing the eye
	render_mesh(plane)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)
	return pixel_at(pixels, 8, 4, 4)
}

@(test)
a_lit_model_gets_the_scenes_exposure_tonemap_fog_and_hemisphere :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	// The ambient is an sRGB colour decoded to linear (P4), and the target encodes it back: 0.5 is 127.5, which the hardware rounds to 127
	half := Lighting_Settings{enabled = true, ambient = {0.5, 0.5, 0.5, 1}}
	testing.expect_value(t, read_lit_plane(t, half), [4]u8{127, 127, 127, 255})

	// exposure 2 doubles the linear light, 0.214 to 0.428, which is 175 once encoded; 0.5 stays what it was when exposure is left at its zero
	doubled := half
	doubled.exposure = 2
	testing.expect_value(t, read_lit_plane(t, doubled), [4]u8{175, 175, 175, 255})

	// an ambient of 3 decodes to 12.83 linear: clamped to 1 with no tonemap, and brought to 12.83 / 13.83 = 0.928 by Reinhard, 247 once encoded
	bright := Lighting_Settings{enabled = true, ambient = {3, 3, 3, 1}}
	testing.expect_value(t, read_lit_plane(t, bright), [4]u8{255, 255, 255, 255})
	bright.tonemap = .REINHARD
	testing.expect_value(t, read_lit_plane(t, bright), [4]u8{247, 247, 247, 255})

	// fog that is complete at once replaces the surface with its own colour
	fogged := half
	fogged.fog = {enabled = true, color = {0, 0, 1, 1}, start = 0, end = 0.001}
	testing.expect_value(t, read_lit_plane(t, fogged), [4]u8{0, 0, 255, 255})

	// a hemisphere: this plane faces up, so it gets the sky's colour and none of the ground's
	hemisphere := Lighting_Settings{enabled = true, ambient = {1, 0, 0, 1}, hemisphere = true, ambient_ground = {0, 0, 1, 1}}
	testing.expect_value(t, read_lit_plane(t, hemisphere), [4]u8{255, 0, 0, 255})
}

@(test)
an_area_light_lights_what_is_in_front_of_it_and_not_what_is_behind :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	// A unit disk 2 above the floor's middle, shining down: the nearest point to the middle is the disk's centre, 2 away
	fade := 1 / (1 + 2 * (0.09 + 0.032 * 2.0))
	want := math.pow(f32(fade), 1 / 2.4) * 1.055 - 0.055 // linear to sRGB, which the target encodes on the way in
	below := create_area_disk_light({0, 2, 0}, {0, -1, 0}, 1)
	below.specular = {} // the diffuse alone: a highlight straight under a light would saturate
	set_lights({below})
	set_lighting({enabled = true})
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)

	draw :: proc(target:^Render_Target, plane:Mesh) -> [4]u8 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(plane)
		camera_end()
		render_target_end()
		return pixel_at(read_render_target_pixels(target^, context.temp_allocator), 8, 4, 4)
	}

	lit := draw(&target, plane)
	testing.expectf(t, abs(f32(lit.x) - want * 255) <= 3, "lit from in front: %v, wanted about %v", lit.x, want * 255)

	// the same light turned to face up shines away from the floor: black
	set_lights({create_area_disk_light({0, 2, 0}, {0, 1, 0}, 1)})
	testing.expect_value(t, draw(&target, plane), [4]u8{0, 0, 0, 255})
}

// A small plane high up and off to one side, in the line of a sun, puts the middle of the floor in shadow. The floor beyond it stays lit, and
// with set_shadow_casting left off the same plane casts nothing
@(test)
a_caster_shadows_the_floor_under_a_sun :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	// Straight down at 45 degrees: the plane at (-2, 2) throws its shadow on (0, 0), where the camera looks. Specular off: a highlight would saturate
	sun := create_directional_light({1, -1, 0})
	sun.specular = {}
	sun.casts_shadow = true
	set_lights({sun})
	set_lighting({enabled = true, shadow = {resolution = 512}})
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)
	small_vertices, small_indices := create_plane_geometry(1, context.temp_allocator)
	caster := create_lit_mesh(small_vertices, small_indices)
	defer destroy_mesh(caster)

	draw :: proc(target:^Render_Target, floor, caster:Mesh, casting:bool) -> (middle, corner:[4]u8) {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(false)
		render_mesh(floor)
		set_shadow_casting(casting)
		render_mesh(caster, linalg.matrix4_translate_f32({-2, 2, 0}), cull = .NONE)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target^, context.temp_allocator)
		return pixel_at(pixels, 8, 4, 4), pixel_at(pixels, 8, 1, 1)
	}

	// The sun at 45 degrees on a floor facing up: cos 45 of white, sRGB encoded on its way into the target
	want := math.pow(f32(math.cos(math.PI / 4)), 1 / 2.4) * 1.055 - 0.055

	middle, corner := draw(&target, floor, caster, true)
	testing.expectf(t, middle.x <= 3, "in the shadow: %v", middle.x)
	testing.expectf(t, abs(f32(corner.x) - want * 255) <= 4, "out of it: %v, wanted about %v", corner.x, want * 255)

	middle, corner = draw(&target, floor, caster, false)
	testing.expectf(t, abs(f32(middle.x) - want * 255) <= 4, "nothing casting: %v, wanted about %v", middle.x, want * 255)
}

// The same through a spot's cone, which makes its map with a perspective matrix: a plane on the line from the torch to the floor's middle
@(test)
a_caster_shadows_the_floor_under_a_spot :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	torch := create_spot_light({-3, 3, 0}, {1, -1, 0}, WHITE, 25, 40)
	torch.specular = {}
	torch.casts_shadow = true
	set_lights({torch})
	set_lighting({enabled = true, shadow = {resolution = 512, radius = 12}})
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	floor := create_lit_mesh(vertices, indices)
	defer destroy_mesh(floor)
	small_vertices, small_indices := create_plane_geometry(1, context.temp_allocator)
	caster := create_lit_mesh(small_vertices, small_indices)
	defer destroy_mesh(caster)

	draw :: proc(target:^Render_Target, floor, caster:Mesh, casting:bool) -> [4]u8 {
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		set_shadow_casting(false)
		render_mesh(floor)
		set_shadow_casting(casting)
		render_mesh(caster, linalg.matrix4_translate_f32({-1.5, 1.5, 0}), cull = .NONE)
		set_shadow_casting(false)
		camera_end()
		render_target_end()
		return pixel_at(read_render_target_pixels(target^, context.temp_allocator), 8, 4, 4)
	}

	testing.expect_value(t, draw(&target, floor, caster, true).x, 0)
	// The floor's middle is on the torch's axis, 4.2 away: bright enough that "lit" is not a rounding of black
	testing.expectf(t, draw(&target, floor, caster, false).x > 40, "nothing casting: %v", draw(&target, floor, caster, false).x)
}

// P4: every way a game gives a colour reads back as the sRGB number it wrote, as on the handhelds; before P4 a 0.5 read 188
@(test)
a_half_grey_given_any_way_reads_back_as_128 :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	grey := [4]f32{0.5, 0.5, 0.5, 1}
	font := create_font(DEFAULT_FONT_BYTES, 32, 1)
	defer destroy_texture(font.texture)
	quad, quad_indices := create_quad_geometry(24, grey, context.temp_allocator)
	vertex_mesh := create_mesh(quad, quad_indices)
	defer destroy_mesh(vertex_mesh)
	white, white_indices := create_quad_geometry(24, allocator = context.temp_allocator)
	lit := make([]Lit_Vertex, len(white), context.temp_allocator)
	for vertex, index in white do lit[index] = {vertex = vertex, normal = {0, 0, 1}}
	model := create_model_from_mesh(lit, white_indices)
	defer destroy_model(model)
	model.parts[0].color = grey

	cleared := create_render_target({width = 4, height = 4})
	defer destroy_render_target(&cleared)
	render_target_start(&cleared, grey)
	render_target_end()
	clear_pixel := pixel_at(read_target(cleared), 4, 2, 2)
	testing.expectf(t, abs(int(clear_pixel.r) - 128) <= 1 && clear_pixel.r == clear_pixel.b, "clear: got %v, want 128", clear_pixel)

	// Over black, six columns 32 pixels wide, one unit a pixel: nothing, a rectangle, a thick line, text, vertex colours and an unlit part colour
	target := create_render_target({width = 192, height = 32})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_2d(32))
	render_rectangle({-48, 0, 0}, {24, 24}, grey)
	render_line({-16, -12, 0}, {-16, 12, 0}, 12, grey)
	render_text(font, "I", {4, -12, 0}, grey)
	render_mesh(vertex_mesh, calculate_model_matrix({48, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {1, 1, 1}))
	render_model_at(model, {80, 0, 0})
	camera_end()
	render_target_end()

	pixels := read_target(target)
	names := [6]string{"nothing", "rectangle", "line", "text", "vertex colour", "part colour"}
	for name, column in names {
		// The brightest pixel in the column, so the text's full-coverage middle is read rather than its soft edge
		brightest:[4]u8
		for y in 4 ..< 28 {
			for x in column * 32 + 4 ..< column * 32 + 28 {
				pixel := pixel_at(pixels, 192, x, y)
				if pixel.r > brightest.r do brightest = pixel
			}
		}
		want := 0 if column == 0 else 128
		testing.expectf(t, abs(int(brightest.r) - want) <= 1 && brightest.r == brightest.g && brightest.g == brightest.b, "%s: got %v, want %d", name, brightest, want)
	}
}

// glTF's base colour factor and COLOR_0 are linear by its spec, so a loaded 0.5 stays linear on PC and reads 188, not 128
@(test)
a_gltf_colour_stays_linear_through_the_srgb_api :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	half := [4]f32{0.5, 0.5, 0.5, 1}
	white, indices := create_quad_geometry(24, allocator = context.temp_allocator)
	tinted, _ := create_quad_geometry(24, half, context.temp_allocator)
	part_colored := make([]Lit_Vertex, len(white), context.temp_allocator)
	vertex_colored := make([]Lit_Vertex, len(white), context.temp_allocator)
	for index in 0 ..< len(white) {
		part_colored[index] = {vertex = white[index], normal = {0, 0, 1}}
		vertex_colored[index] = {vertex = tinted[index], normal = {0, 0, 1}}
	}
	data:Model_Data
	defer delete(data.parts)
	append(&data.parts, Model_Data_Part{vertices = part_colored, indices = indices, color = half, image = -1, material = mbi.model_settings.default_material})
	append(&data.parts, Model_Data_Part{vertices = vertex_colored, indices = indices, color = {1, 1, 1, 1}, image = -1, material = mbi.model_settings.default_material})
	model := create_model_from_data(data, nil)
	defer destroy_model(model)

	target := create_render_target({width = 64, height = 32})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_camera_2d(32))
	part_only := model
	part_only.parts = model.parts[:1]
	vertex_only := model
	vertex_only.parts = model.parts[1:]
	render_model_at(part_only, {-16, 0, 0})
	render_model_at(vertex_only, {16, 0, 0})
	camera_end()
	render_target_end()

	pixels := read_target(target)
	for x, index in ([2]int{16, 48}) {
		pixel := pixel_at(pixels, 64, x, 16)
		testing.expectf(t, abs(int(pixel.r) - 188) <= 1, "%s: got %v, want 188 (linear 0.5 encoded)", "base colour factor" if index == 0 else "COLOR_0", pixel)
	}
}

/*
	Light.range and Light.intensity, per pixel: a bulb 2 above the floor's middle. With a range of 4 it fades by 1 / (1 + 25 (d / r)^2) times
	(1 - (d / r)^4)^2, 0.12123 at d = 2; a range shorter than the distance leaves nothing; intensity 2 doubles the light before the encode, and 0 is 1
*/
@(test)
a_lights_range_and_intensity_set_its_fade :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)
	saved_lighting := mbi.lighting
	defer mbi.lighting = saved_lighting

	set_lighting({enabled = true})
	target := create_render_target({width = 8, height = 8})
	defer destroy_render_target(&target)
	vertices, indices := create_plane_geometry(40, context.temp_allocator)
	plane := create_lit_mesh(vertices, indices)
	defer destroy_mesh(plane)

	draw :: proc(target:^Render_Target, plane:Mesh, range, intensity:f32) -> f32 {
		bulb := create_point_light({0, 2, 0})
		bulb.specular = {} // the diffuse alone: a highlight straight under a light would saturate
		bulb.range = range
		bulb.intensity = intensity
		set_lights({bulb})
		render_target_start(target, [4]f32{0, 0, 0, 1})
		camera_start(create_camera_3d({0, 3, 0.001}, {0, 0, 0}, 50))
		render_mesh(plane)
		camera_end()
		render_target_end()
		return f32(pixel_at(read_render_target_pixels(target^, context.temp_allocator), 8, 4, 4).x)
	}
	encode :: proc(linear:f32) -> f32 {return (math.pow(linear, 1 / 2.4) * 1.055 - 0.055) * 255}

	ranged:f32 = 0.87890625 / 7.25
	fixed:f32 = 1 / (1 + 2 * (0.09 + 0.032 * 2.0))
	cases := [?]struct{range, intensity, want:f32}{
		{0, 1, encode(fixed)}, // no range: the fixed curve, as before
		{4, 1, encode(ranged)},
		{4, 2, encode(2 * ranged)},
		{1.5, 1, 0}, // the floor is past the light's reach
		{4, 0, encode(ranged)}, // 0 is read as 1, as exposure's is
	}
	for entry in cases {
		got := draw(&target, plane, entry.range, entry.intensity)
		testing.expectf(t, abs(got - entry.want) <= 3, "range %v intensity %v: %v, wanted about %v", entry.range, entry.intensity, got, entry.want)
	}

	// Per vertex: a floor a unit across, its corners sqrt(4.5) from the bulb, each lit by the ranged curve there, and the middle the same blend
	set_lighting({enabled = true, mode = .PER_VERTEX})
	small_vertices, small_indices := create_plane_geometry(1, context.temp_allocator)
	small := create_lit_mesh(small_vertices, small_indices)
	defer destroy_mesh(small)
	r := math.sqrt(f32(4.5)) / 4
	window := 1 - r * r * r * r
	corner := window * window / (1 + 25 * r * r)
	got := draw(&target, small, 4, 1)
	testing.expectf(t, abs(got - encode(corner)) <= 3, "per vertex, range 4: %v, wanted about %v", got, encode(corner))
	got = draw(&target, small, 1.5, 1)
	testing.expectf(t, got <= 1, "per vertex, out of range: %v", got)
}

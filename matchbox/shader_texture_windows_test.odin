#+build windows

package matchbox

/*
	A game shader's own textures (set_shader_texture), RGBA16F render targets and a target's depth texture, drawn on each API
	NRI has (D3D12 and D3D11 on WARP, Vulkan on the GPU when there is one) and read back.
	testdata/shaders/two_textures.mbs adds the draw's own texture times weights.x to its second one times weights.y, so a pixel
	says which texture reached the shader and what it held; solid.mbs paints its `paint` uniform as it is, above 1 too
*/

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
Texture_Api :: struct {
	api:      nri.GraphicsAPIEnum,
	software: bool,
	name:     string,
}

@(private = "file")
TEXTURE_APIS :: [3]Texture_Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}

// find_asset adds "shaders/" to this
@(private = "file")
TEXTURE_TEST_ASSETS :: #directory + "testdata/"

/*Runs `check` once on each API that starts, with the device up and the test shaders findable. Skipped APIs are logged, not failed*/
@(private = "file")
run_on_each_api :: proc(t: ^testing.T, check: proc(t: ^testing.T, name: string)) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved_backend := mbi.backend
	saved_opaque, saved_transparent := mbi.opaque_items, mbi.transparent_items
	saved_camera_active, saved_target_state, saved_shader_state := mbi.camera_active, mbi.render_target_state, mbi.shader_state
	saved_asset_path, saved_target_asset_path := mbi.asset_path, mbi.target_asset_path
	for entry in TEXTURE_APIS {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		mbi.render_target_state = {}
		mbi.shader_state = {}
		mbi.asset_path, mbi.target_asset_path = TEXTURE_TEST_ASSETS, ""
		if !start_test_gpu({16, 16}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		check(t, entry.name)
		stop_test_gpu()
	}
	mbi.backend = saved_backend
	mbi.opaque_items, mbi.transparent_items = saved_opaque, saved_transparent
	mbi.camera_active, mbi.render_target_state, mbi.shader_state = saved_camera_active, saved_target_state, saved_shader_state
	mbi.asset_path, mbi.target_asset_path = saved_asset_path, saved_target_asset_path
}

@(private = "file")
read_pixel_at :: proc(target: Render_Target, x, y: int) -> [4]u8 {
	pixels := read_render_target_pixels(target, context.temp_allocator)
	at := (y * int(target.width) + x) * 4
	return {pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3]}
}

@(private = "file")
read_value_at :: proc(target: Render_Target, x, y: int) -> [4]f32 {
	values := read_render_target_values(target, context.temp_allocator)
	at := (y * int(target.width) + x) * 4
	return {values[at], values[at + 1], values[at + 2], values[at + 3]}
}

@(private = "file")
create_flat_texture :: proc(color: [4]u8) -> Texture {
	pixel := color
	return create_texture_from_pixels(&pixel, 1, 1, .POINT)
}

/*A quad of `size` units at `centre` in a screen camera `height` units tall, drawn with `texture` and `shader`*/
@(private = "file")
queue_quad :: proc(centre, size: [2]f32, texture: Texture, shader: Shader) {
	model := calculate_model_matrix({centre.x, centre.y, 0}, linalg.QUATERNIONF32_IDENTITY, {size.x, size.y, 1})
	queue_render(mbi.sprite_mesh, model, {1, 1, 1, 1}, .NONE, .NONE, texture, {0, 0, 1, 1}, 0, shader = shader)
}

@(private = "file")
load_test_shader :: proc(t: ^testing.T, name, api: string) -> (shader: Shader, ok: bool) {
	shader, ok = load_shader_checked(name)
	testing.expectf(t, ok, "%v: testdata/shaders/%v should load", api, name)
	return
}

@(test)
a_game_shader_reads_a_second_texture_set_by_name :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t: ^testing.T, name: string) {
		shader, ok := load_test_shader(t, "two_textures", name)
		if !ok do return
		defer destroy_shader(shader)
		red, green, blue := create_flat_texture({255, 0, 0, 255}), create_flat_texture({0, 255, 0, 255}), create_flat_texture({0, 0, 255, 255})
		defer destroy_texture(red)
		defer destroy_texture(green)
		defer destroy_texture(blue)
		target := create_render_target({width = 8, height = 8, no_depth = true})
		defer destroy_render_target(&target)

		// The draw's own texture is red, the second green: each weight picks one, both make yellow
		set_shader_texture("second", green, shader)
		cases := [3]struct{weights: [2]f32, want: [4]u8}{{{0, 1}, {0, 255, 0, 255}}, {{1, 0}, {255, 0, 0, 255}}, {{1, 1}, {255, 255, 0, 255}}}
		for each in cases {
			set_shader_value("weights", each.weights, shader)
			render_target_start(&target, [4]f32{0, 0, 0, 1})
			camera_start(create_screen_camera(8))
			queue_quad({0, 0}, {8, 8}, red, shader)
			camera_end()
			render_target_end()
			got := read_pixel_at(target, 4, 4)
			testing.expectf(t, got == each.want, "%v: weights %v gave %v, wanted %v", name, each.weights, got, each.want)
		}

		// Each draw keeps the texture that was set when it was queued: the left half green, the right half blue, in one pass
		set_shader_value("weights", [2]f32{0, 1}, shader)
		render_target_start(&target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(8))
		set_shader_texture("second", green, shader)
		queue_quad({-2, 0}, {4, 8}, red, shader)
		set_shader_texture("second", blue, shader)
		queue_quad({2, 0}, {4, 8}, red, shader)
		camera_end()
		render_target_end()
		left, right := read_pixel_at(target, 1, 4), read_pixel_at(target, 6, 4)
		testing.expectf(t, left == [4]u8{0, 255, 0, 255} && right == [4]u8{0, 0, 255, 255}, "%v: two draws in one pass gave %v and %v", name, left, right)

		// The zero Texture puts white back
		set_shader_texture("second", {}, shader)
		render_target_start(&target, [4]f32{0, 0, 0, 1})
		camera_start(create_screen_camera(8))
		queue_quad({0, 0}, {8, 8}, red, shader)
		camera_end()
		render_target_end()
		white := read_pixel_at(target, 4, 4)
		testing.expectf(t, white == [4]u8{255, 255, 255, 255}, "%v: no second texture gave %v, not white", name, white)
	})
}

@(test)
a_post_effect_reads_two_render_targets :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t: ^testing.T, name: string) {
		shader, ok := load_test_shader(t, "two_textures", name)
		if !ok do return
		defer destroy_shader(shader)
		scene := create_render_target({width = 8, height = 8, no_depth = true})
		defer destroy_render_target(&scene)
		glow := create_render_target({width = 8, height = 8, no_depth = true})
		defer destroy_render_target(&glow)
		result := create_render_target({width = 8, height = 8, no_depth = true})
		defer destroy_render_target(&result)

		render_target_start(&scene, [4]f32{1, 0, 0, 1})
		render_target_end()
		render_target_start(&glow, [4]f32{0, 0, 1, 1})
		render_target_end()

		// The scene is render_upscaled_target's own texture, the glow the shader's second
		set_shader_value("weights", [2]f32{1, 1}, shader)
		set_shader_texture("second", glow.texture, shader)
		render_target_start(&result, [4]f32{0, 0, 0, 1})
		render_upscaled_target(scene, .STRETCH, shader = shader)
		render_target_end()
		got := read_pixel_at(result, 4, 4)
		testing.expectf(t, got == [4]u8{255, 0, 255, 255}, "%v: red plus blue through render_upscaled_target gave %v", name, got)
	})
}

@(test)
an_rgba16f_target_keeps_values_above_one :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t: ^testing.T, name: string) {
		solid, solid_ok := load_test_shader(t, "solid", name)
		if !solid_ok do return
		defer destroy_shader(solid)
		mix, mix_ok := load_test_shader(t, "two_textures", name)
		if !mix_ok do return
		defer destroy_shader(mix)
		set_shader_value("paint", [4]f32{4, 2, 0.5, 1}, solid)

		// Plain, resolved from four samples, and with its smaller levels drawn: each path writes the float format
		settings := [3]Render_Target_Settings{
			{width = 8, height = 8, no_depth = true, format = .RGBA16F},
			{width = 8, height = 8, no_depth = true, format = .RGBA16F, samples = 4},
			{width = 8, height = 8, no_depth = true, format = .RGBA16F, mipmaps = true},
		}
		for setting in settings {
			bright := create_render_target(setting)
			defer destroy_render_target(&bright)
			render_target_start(&bright, [4]f32{0, 0, 0, 1})
			camera_start(create_screen_camera(8))
			queue_quad({0, 0}, {8, 8}, {}, solid)
			camera_end()
			render_target_end()

			value := read_value_at(bright, 4, 4)
			testing.expectf(t, value == [4]f32{4, 2, 0.5, 1}, "%v, %v samples, mipmaps %v: the target holds %v", name, bright.samples, setting.mipmaps, value)
			// read_render_target_pixels clamps and encodes, as an RGBA8 target would hold it
			testing.expectf(t, read_pixel_at(bright, 4, 4) == [4]u8{255, 255, calculate_linear_to_srgb(0.5), 255}, "%v: the bytes are %v", name, read_pixel_at(bright, 4, 4))

			// Sampled by a game shader, the values above 1 are still there: an eighth of them is 0.5, 0.25 and 0.0625
			if setting.samples > 1 || setting.mipmaps do continue
			scaled := create_render_target({width = 8, height = 8, no_depth = true})
			defer destroy_render_target(&scaled)
			set_shader_value("weights", [2]f32{0, 0.125}, mix)
			set_shader_texture("second", bright.texture, mix)
			render_target_start(&scaled, [4]f32{0, 0, 0, 1})
			camera_start(create_screen_camera(8))
			queue_quad({0, 0}, {8, 8}, {}, mix)
			camera_end()
			render_target_end()
			want := [4]u8{calculate_linear_to_srgb(0.5), calculate_linear_to_srgb(0.25), calculate_linear_to_srgb(0.0625), 255}
			got := read_pixel_at(scaled, 4, 4)
			// The alpha is 1 * 0.125 + the white own texture's alpha * 0
			want.a = 32 // 0.125 * 255, rounded
			testing.expectf(t, is_close_pixel(got, want, 1), "%v: an eighth of the float target sampled gave %v, wanted %v", name, got, want)
		}
	})
}

@(private = "file")
is_close_pixel :: proc(got, want: [4]u8, tolerance: int) -> bool {
	for channel in 0 ..< 4 do if abs(int(got[channel]) - int(want[channel])) > tolerance do return false
	return true
}

@(test)
a_depth_texture_holds_the_depth_the_camera_wrote :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t: ^testing.T, name: string) {
		mix, ok := load_test_shader(t, "two_textures", name)
		if !ok do return
		defer destroy_shader(mix)
		scene := create_render_target({width = 16, height = 16, depth_texture = true})
		defer destroy_render_target(&scene)
		testing.expectf(t, scene.depth.gpu_view != nil && scene.depth.width == 16, "%v: the target has no depth texture", name)
		depth := create_render_target({width = 16, height = 16, no_depth = true, format = .RGBA16F})
		defer destroy_render_target(&depth)

		// A quad over the left half, 5 units from the eye, near 1 and far 11. D3D's depth is far (d - near) / ((far - near) d),
		// worked out here by hand rather than through the engine's own matrices: 11 * 4 / (10 * 5) = 0.88
		near, far, distance := f32(1), f32(11), f32(5)
		expected := far * (distance - near) / ((far - near) * distance)
		testing.expect(t, math.abs(expected - 0.88) < 1e-6)
		// Twice, so the second start takes the depth back from being sampled
		for round in 0 ..< 2 {
			render_target_start(&scene, [4]f32{0, 0, 0, 1})
			camera_start(create_camera_3d({0, 0, distance}, {0, 0, 0}, 90, near, far))
			// 90 degrees at 5 units sees 10 units across; the quad is the left half and more above and below
			queue_quad({-2.5, 0}, {5, 20}, {}, {})
			camera_end()
			render_target_end()

			set_shader_value("weights", [2]f32{0, 1}, mix)
			set_shader_texture("second", scene.depth, mix)
			render_target_start(&depth, [4]f32{0, 0, 0, 1})
			camera_start(create_screen_camera(16))
			queue_quad({0, 0}, {16, 16}, {}, mix)
			camera_end()
			render_target_end()

			drawn, empty := read_value_at(depth, 3, 8), read_value_at(depth, 12, 8)
			// A half float has 11 bits: 0.88 is held to about 0.0005
			testing.expectf(t, math.abs(drawn.r - expected) < 0.001, "%v, round %v: the depth where the quad is reads %v, wanted %v", name, round, drawn.r, expected)
			testing.expectf(t, empty.r == 1, "%v, round %v: the depth where nothing was drawn reads %v, not the far plane's 1", name, round, empty.r)
		}
	})
}

@(test)
an_rgba8_and_an_rgba16f_target_read_back_the_same_values :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	run_on_each_api(t, proc(t: ^testing.T, name: string) {
		// The API's colours are sRGB: one cleared to this colour holds 0.5 sRGB, about 0.214 linear, in either format
		color := [4]f32{0.5, 0.25, 1, 1}
		values: [2][4]f32
		for format, index in ([2]Render_Target_Format{.RGBA8, .RGBA16F}) {
			target := create_render_target({width = 4, height = 4, no_depth = true, format = format})
			defer destroy_render_target(&target)
			render_target_start(&target, color)
			render_target_end()
			read := read_render_target_values(target, context.temp_allocator)
			testing.expect_value(t, len(read), 4 * 4 * 4)
			values[index] = {read[20], read[21], read[22], read[23]} // pixel (1, 1)
		}
		for channel in 0 ..< 4 {
			want := calculate_srgb_to_linear(u8(color[channel] * 255 + 0.5)) if channel != 3 else 1
			for value, index in values {
				// A byte's rounding: 0.5 is byte 128 in RGBA8, which decodes to 0.2158 against 0.2140 from 0.5 exactly
				testing.expectf(t, abs(value[channel] - want) < 0.004, "%v, %v, channel %v: %v, wanted about %v", name, index == 0 ? "RGBA8" : "RGBA16F", channel, value[channel], want)
			}
		}
	})
}

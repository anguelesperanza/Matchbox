#+build windows

package matchbox

/*
	set_blend_mode, set_depth_mode and set_stencil (render.odin), drawn on every graphics API NRI opens here and read back. Each
	blend mode is checked against its own arithmetic in linear light, the stencil by which quarters of the target a masked draw
	reaches, and the depth override by which of two overlapping quads shows
*/

import "core:log"
import "core:math"
import "core:sync"
import "core:testing"
import nri "nri"

@(private = "file")
SIZE :: 16

@(private = "file")
Saved_State :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
	culling:           View_Culling,
	draw_state:        Draw_State,
}

// D3D12 and D3D11 on WARP, Vulkan on the GPU when there is one: each draws the same arithmetic, so each is checked
@(private = "file")
APIS :: [3]nri.GraphicsAPIEnum{.D3D12, .D3D11, .VK}

@(private = "file")
start_device :: proc(api: nri.GraphicsAPIEnum) -> (saved: Saved_State, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state, mbi.view_culling, mbi.draw_state}
	mbi.opaque_items, mbi.transparent_items = {}, {}
	mbi.render_target_state = {}
	mbi.view_culling = {}
	if !start_test_gpu({SIZE, SIZE}, api, software = api != .VK) {
		log.infof("%v did not start, skipped", api)
		return saved, false
	}
	return saved, true
}

@(private = "file")
stop_device :: proc(saved: Saved_State) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items, mbi.transparent_items = saved.opaque_items, saved.transparent_items
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	mbi.view_culling = saved.culling
	mbi.draw_state = saved.draw_state
	sync.mutex_unlock(&render_queue_lock)
}

@(private = "file")
encode_srgb_byte :: proc(linear: f32) -> int {
	encoded := calculate_srgb_color({linear, 0, 0, 1}).r
	return int(math.round(clamp(encoded, 0, 1) * 255))
}

@(test)
every_blend_mode_does_its_arithmetic_in_linear_light :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	background := [4]f32{0.2, 0.5, 0.8, 1}
	color := [4]f32{0.6, 0.3, 0.1, 0.5}
	premultiplied := [4]f32{0.3, 0.15, 0.05, 0.5} // `color` as a premultiplied colour: red, green and blue times alpha

	for api in APIS {
		saved, ok := start_device(api)
		if !ok {
			stop_device(saved)
			continue
		}
		target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
		for mode in Blend_Mode {
			render_target_start(&target, background)
			camera_start(create_screen_camera(SIZE))
			set_blend_mode(mode)
			render_rectangle({0, 0, 0}, {SIZE, SIZE}, premultiplied if mode == .PREMULTIPLIED else color)
			set_blend_mode(nil)
			camera_end()
			render_target_end()
			pixels := read_render_target_pixels(target, context.temp_allocator)

			destination := calculate_linear_color(background)
			source := calculate_linear_color(color)
			for channel in 0 ..< 3 {
				d, s, a := destination[channel], source[channel], color.a
				want: f32
				switch mode {
				case .NONE: want = s
				case .ALPHA: want = s * a + d * (1 - a)
				case .ADDITIVE: want = min(s * a + d, 1)
				case .MULTIPLY: want = s * d
				case .PREMULTIPLIED: want = s * a + d * (1 - a) // the same picture as ALPHA, from the colour premultiplied
				}
				value := int(pixels[(SIZE / 2 * SIZE + SIZE / 2) * 4 + channel])
				testing.expectf(t, abs(value - encode_srgb_byte(want)) <= 1, "%v %v channel %v: %v, want %v", api, mode, channel, value, encode_srgb_byte(want))
			}
		}
		destroy_render_target(&target)
		stop_device(saved)
	}
}

/*
	A hidden mask over the left half writes 1; red over the top half draws only where it equals 1, green over the bottom half
	only where it does not. So: top left red, bottom right green, and the other two the white clear, the mask unseen
*/
@(test)
a_stencil_mask_keeps_a_draw_to_its_shape :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for api in APIS {
		saved, ok := start_device(api)
		if !ok {
			stop_device(saved)
			continue
		}
		for no_depth in ([2]bool{false, true}) {
			target := create_render_target({width = SIZE, height = SIZE, no_depth = no_depth})
			// Drawn twice: the second time shows the stencil starts at 0 again with each clear
			for _ in 0 ..< 2 {
				render_target_start(&target, [4]f32{1, 1, 1, 1})
				camera_start(create_screen_camera(SIZE))
				set_stencil({compare = .ALWAYS, operation = .REPLACE, reference = 1, hide_color = true})
				render_rectangle({-SIZE / 4, 0, 0}, {SIZE / 2, SIZE}, {0, 0, 1, 1})
				set_stencil({compare = .EQUAL, reference = 1})
				render_rectangle({0, SIZE / 4, 0}, {SIZE, SIZE / 2}, {1, 0, 0, 1})
				set_stencil({compare = .NOT_EQUAL, reference = 1})
				render_rectangle({0, -SIZE / 4, 0}, {SIZE, SIZE / 2}, {0, 1, 0, 1})
				set_stencil({})
				camera_end()
				render_target_end()
			}
			pixels := read_render_target_pixels(target, context.temp_allocator)
			destroy_render_target(&target)

			read :: proc(pixels: []u8, x, y: int) -> [3]u8 {
				at := (y * SIZE + x) * 4
				return {pixels[at], pixels[at + 1], pixels[at + 2]}
			}
			quarter, three_quarters := SIZE / 4, SIZE * 3 / 4
			if no_depth {
				// No stencil to keep it in: the mask is still hidden, and each draw covers its whole half, green last over the bottom
				testing.expectf(t, read(pixels, quarter, quarter) == {255, 0, 0}, "%v no_depth: top left %v", api, read(pixels, quarter, quarter))
				testing.expectf(t, read(pixels, quarter, three_quarters) == {0, 255, 0}, "%v no_depth: bottom left %v", api, read(pixels, quarter, three_quarters))
				continue
			}
			testing.expectf(t, read(pixels, quarter, quarter) == {255, 0, 0}, "%v: top left %v, want red", api, read(pixels, quarter, quarter))
			testing.expectf(t, read(pixels, three_quarters, quarter) == {255, 255, 255}, "%v: top right %v, want the clear", api, read(pixels, three_quarters, quarter))
			testing.expectf(t, read(pixels, quarter, three_quarters) == {255, 255, 255}, "%v: bottom left %v, want the clear (the mask hidden)", api, read(pixels, quarter, three_quarters))
			testing.expectf(t, read(pixels, three_quarters, three_quarters) == {0, 255, 0}, "%v: bottom right %v, want green", api, read(pixels, three_quarters, three_quarters))
		}
		stop_device(saved)
	}
}

/*
	Two quads over the whole target in a world camera, red nearer than blue. Drawn red then blue, depth hides blue; with blue under
	.DISABLED it shows. Drawn blue (nearer this time, under .TRANSPARENT, so it writes no depth) then red behind it, red shows
*/
@(test)
set_depth_mode_overrides_the_depth_test_per_draw :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device(.D3D12)
	defer stop_device(saved)
	if !ok do return
	target := create_render_target({width = SIZE, height = SIZE})
	defer destroy_render_target(&target)

	Case :: struct {
		override: Maybe(Depth_Mode),
		blue_first: bool,
		want: [3]u8,
	}
	cases := [?]Case{
		{nil, false, {255, 0, 0}},
		{.DISABLED, false, {0, 0, 255}},
		{nil, true, {0, 0, 255}},
		{.TRANSPARENT, true, {255, 0, 0}},
	}
	for entry in cases {
		render_target_start(&target, [4]f32{1, 1, 1, 1})
		camera_start(create_camera_2d(SIZE))
		red_z, blue_z: f32 = 1, 0
		if entry.blue_first do red_z, blue_z = 0, 1
		if !entry.blue_first do render_rectangle({0, 0, red_z}, {SIZE, SIZE}, {1, 0, 0, 1})
		set_depth_mode(entry.override)
		render_rectangle({0, 0, blue_z}, {SIZE, SIZE}, {0, 0, 1, 1})
		set_depth_mode(nil)
		if entry.blue_first do render_rectangle({0, 0, red_z}, {SIZE, SIZE}, {1, 0, 0, 1})
		camera_end()
		render_target_end()
		pixels := read_render_target_pixels(target, context.temp_allocator)
		at := (SIZE / 2 * SIZE + SIZE / 2) * 4
		got := [3]u8{pixels[at], pixels[at + 1], pixels[at + 2]}
		testing.expectf(t, got == entry.want, "%v, blue first %v: %v, want %v", entry.override, entry.blue_first, got, entry.want)
	}
}

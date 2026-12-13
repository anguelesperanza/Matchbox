package clip_check

/*
	P2's check: clip_start / clip_end on every target, measured rather than looked at.

	Each pass is cleared black and drawn through two clips: a full-screen red rectangle under clip A, a full-screen
	green one under clip B nested in A (B reaches past A's top-left corner, so only the overlap may show), then after B's
	clip_end a blue rectangle that straddles A's bottom-right corner (A must be back), and after A's clip_end a white one
	below A (nothing clipped). The edges are odd pixels, so the Vita's 32-pixel region clip tiles cannot hide a mistake.

	It is drawn to the top screen, to the 3DS's bottom screen, and to a 200 x 120 render target (a 256 x 128 canvas on the
	3DS), which PC and the Vita also show on screen at TARGET_ON_SCREEN. On frame 30 each is read back and probed on both sides of every clip edge and at the corners; the result shows
	with render_text under "clip-check". PC: `odin build examples/clip-check -out:build/clip_check.exe`.
	3DS and Vita: the build scripts, named clip_check.3dsx / clip_check.vpk.
*/

import "core:fmt"
import mb "../../matchbox"

MEASURE_FRAME :: 30
TARGET_ON_SCREEN :: [2]int{24, 300} // where the target's top left is shown, in screen pixels

BLACK :: [3]u8{0, 0, 0}
RED :: [3]u8{255, 0, 0}
GREEN :: [3]u8{0, 255, 0}
BLUE :: [3]u8{0, 0, 255}
WHITE :: [3]u8{255, 255, 255}

// A rectangle in a pass's pixels: top left origin, right and bottom one past the last pixel
Pixel_Rectangle :: struct {
	left:   int,
	top:    int,
	right:  int,
	bottom: int,
}

// Where everything goes in a pass `size` pixels big. Odd numbers on purpose (see the top)
Layout :: struct {
	outer:     Pixel_Rectangle, // A
	inner:     Pixel_Rectangle, // B, partly outside A
	straddle:  Pixel_Rectangle, // blue, drawn after B's clip_end, over A's bottom-right corner
	unclipped: Pixel_Rectangle, // white, drawn after A's clip_end, below A
}

calculate_layout :: proc(size: [2]int) -> Layout {
	outer := Pixel_Rectangle{size.x * 2 / 5 + 3, 37 * size.y / 240, size.x - 29, size.y - 43 * size.y / 240}
	return {
		outer = outer,
		inner = {outer.left - 20, outer.top - 15, outer.left + 61, outer.top + 47},
		straddle = {outer.right - 30, outer.bottom - 20, outer.right + 20, outer.bottom + 25},
		unclipped = {outer.left, outer.bottom + 10, outer.left + 20, outer.bottom + 20},
	}
}

Probe :: struct {
	name:     string,
	x, y:     int, // pass pixels, y down
	expected: [3]u8,
}

// Both sides of each of A's four edges, its top-right corner, B's edges inside and outside A, and the two rectangles after
calculate_probes :: proc(layout: Layout) -> [24]Probe {
	a := layout.outer
	b := layout.inner
	s := layout.straddle
	// Each edge probed where no other rectangle reaches, so a small target has room too
	left_y := (b.bottom + a.bottom) / 2
	right_y := (a.top + s.top) / 2
	top_x := (b.right + a.right) / 2
	bottom_x := (a.left + s.left) / 2
	return {
		{"A left edge, inside", a.left, left_y, RED},
		{"A left edge, outside", a.left - 1, left_y, BLACK},
		{"A right edge, inside", a.right - 1, right_y, RED},
		{"A right edge, outside", a.right, right_y, BLACK},
		{"A top edge, inside", top_x, a.top, RED},
		{"A top edge, outside", top_x, a.top - 1, BLACK},
		{"A bottom edge, inside", bottom_x, a.bottom - 1, RED},
		{"A bottom edge, outside", bottom_x, a.bottom, BLACK},
		{"A top-right corner, inside", a.right - 1, a.top, RED},
		{"A top-right corner, right", a.right, a.top, BLACK},
		{"A top-right corner, above", a.right - 1, a.top - 1, BLACK},
		{"A top-right corner, diagonal", a.right, a.top - 1, BLACK},
		{"A and B top-left corner, inside", a.left, a.top, GREEN},
		{"B outside A, left", a.left - 1, a.top + 5, BLACK},
		{"B outside A, above", a.left + 5, a.top - 1, BLACK},
		{"B outside A, diagonal", a.left - 1, a.top - 1, BLACK},
		{"B right edge, inside", b.right - 1, a.top + 20, GREEN},
		{"B right edge, outside (A's red)", b.right, a.top + 20, RED},
		{"B bottom edge, inside", a.left + 20, b.bottom - 1, GREEN},
		{"B bottom edge, outside (A's red)", a.left + 20, b.bottom, RED},
		{"after B's clip_end: A's corner, blue", a.right - 1, a.bottom - 1, BLUE},
		{"after B's clip_end: past A's right, black", a.right, a.bottom - 1, BLACK},
		{"after B's clip_end: past A's bottom, black", s.left, a.bottom, BLACK},
		{"after A's clip_end: unclipped white", layout.unclipped.left + 5, layout.unclipped.top + 5, WHITE},
	}
}

// Pixels to the units of a pass whose visible rectangle is `low` (bottom left) to `high` (top right)
Pass :: struct {
	size: [2]int,
	low:  [2]f32,
	high: [2]f32,
}

calculate_unit :: proc(pass: Pass, x, y: int) -> [2]f32 {
	scale := [2]f32{(pass.high.x - pass.low.x) / f32(pass.size.x), (pass.high.y - pass.low.y) / f32(pass.size.y)}
	return {pass.low.x + f32(x) * scale.x, pass.high.y - f32(y) * scale.y}
}

start_clip :: proc(pass: Pass, rectangle: Pixel_Rectangle) {
	mb.clip_start(calculate_unit(pass, rectangle.left, rectangle.bottom), calculate_unit(pass, rectangle.right, rectangle.top))
}

render_pixel_rectangle :: proc(pass: Pass, rectangle: Pixel_Rectangle, color: [4]f32) {
	low := calculate_unit(pass, rectangle.left, rectangle.bottom)
	high := calculate_unit(pass, rectangle.right, rectangle.top)
	mb.render_rectangle({(low.x + high.x) / 2, (low.y + high.y) / 2, 0}, {high.x - low.x, high.y - low.y}, color)
}

// The scene every pass draws, inside its screen camera
render_clipped_scene :: proc(pass: Pass) {
	layout := calculate_layout(pass.size)
	everything := Pixel_Rectangle{-pass.size.x, -pass.size.y, 2 * pass.size.x, 2 * pass.size.y}
	start_clip(pass, layout.outer)
	render_pixel_rectangle(pass, everything, {1, 0, 0, 1})
	start_clip(pass, layout.inner)
	render_pixel_rectangle(pass, everything, {0, 1, 0, 1})
	mb.clip_end()
	render_pixel_rectangle(pass, layout.straddle, {0, 0, 1, 1})
	mb.clip_end()
	render_pixel_rectangle(pass, layout.unclipped, {1, 1, 1, 1})
}

// How one pass's probes came out
Result :: struct {
	measured: bool,
	passed:   int,
	failed:   int,
}

// A read-back picture: how to find pixel (x, y) in it
Pixel_Layout :: enum {
	RGBA_ROWS, // `width * 4` a row, top row first: the PC window, every render target
	PANEL_BGR, // the 3DS's screens: on their side, `width` (240) across, B G R
	VITA_DISPLAY, // the Vita's display buffer: `width` is the pitch, R G B A
}

Pixel_Grid :: struct {
	pixels: [^]u8,
	width:  int,
	layout: Pixel_Layout,
}

get_pixel :: proc(grid: Pixel_Grid, x, y: int) -> [3]u8 {
	switch grid.layout {
	case .RGBA_ROWS, .VITA_DISPLAY:
		offset := (y * grid.width + x) * 4
		return {grid.pixels[offset], grid.pixels[offset + 1], grid.pixels[offset + 2]}
	case .PANEL_BGR:
		offset := (x * grid.width + (grid.width - 1 - y)) * 3
		return {grid.pixels[offset + 2], grid.pixels[offset + 1], grid.pixels[offset]}
	}
	return {}
}

measure :: proc(grid: Pixel_Grid, size: [2]int, pass_name: string) -> (result: Result) {
	result.measured = true
	for probe in calculate_probes(calculate_layout(size)) {
		got := get_pixel(grid, probe.x, probe.y)
		close := abs(int(got.r) - int(probe.expected.r)) <= 2 && abs(int(got.g) - int(probe.expected.g)) <= 2 && abs(int(got.b) - int(probe.expected.b)) <= 2
		report(fmt.tprintf("clip-check: %s %s at (%d, %d): got %d %d %d, expected %d %d %d, %s", pass_name, probe.name, probe.x, probe.y, got.r, got.g, got.b, probe.expected.r, probe.expected.g, probe.expected.b, "pass" if close else "FAIL"))
		if close {
			result.passed += 1
			continue
		}
		result.failed += 1
	}
	report(fmt.tprintf("clip-check: %s %d passed, %d failed", pass_name, result.passed, result.failed))
	return
}

describe :: proc(name: string, result: Result) -> string {
	if !result.measured do return fmt.tprintf("%s: measuring", name)
	if result.failed == 0 do return fmt.tprintf("%s: %d of %d pass", name, result.passed, result.passed)
	return fmt.tprintf("%s: %d of %d FAIL", name, result.failed, result.passed + result.failed) // short, to stay clear of the clips; report has each probe
}

main :: proc() {
	mb.init("clip-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	top_size := [2]int{int(window[0]), int(window[1])}
	mb.set_screen_height(f32(top_size.y)) // a unit a pixel, so the drawn rectangles' own edges are whole pixels too

	target_size := [2]int{200, 120}
	target := mb.create_render_target({width = i32(target_size.x), height = i32(target_size.y), no_depth = true})
	defer mb.destroy(&target)
	target_pass := Pass{target_size, {-f32(target_size.x) / 2, -f32(target_size.y) / 2}, {f32(target_size.x) / 2, f32(target_size.y) / 2}}

	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 14 * f32(top_size.y) / 240, 1)
	defer mb.destroy(font)

	top, bottom, in_target: Result
	frames := 0
	for mb.is_running() {
		mb.poll_events()
		mb.render_start()

		// Read before it is drawn again: the frame that drew it has finished by now
		if frames == MEASURE_FRAME {
			pixels := mb.read_render_target_pixels(target)
			in_target = measure({raw_data(pixels), target_size.x, .RGBA_ROWS}, target_size, "target")
			delete(pixels)
		}
		mb.render_target_start(&target, [4]f32{0, 0, 0, 1})
		mb.camera_start(mb.create_screen_camera(f32(target_size.y)))
		render_clipped_scene(target_pass)
		mb.camera_end()
		mb.render_target_end()

		mb.clear_background({0, 0, 0, 1})
		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		render_clipped_scene({top_size, low, high})
		lines := [?]string{"clip-check", describe("top", top), describe("bottom", bottom) if HAS_BOTTOM_SCREEN else "", describe("target", in_target)}
		// The target at a pixel a texel where there is room (not on the 3DS), so an emulator that keeps it on the GPU can still be probed from a capture
		if top_size.x >= 600 {
			mb.render_sprite(mb.create_sprite(target.texture, {expand_values(calculate_unit({top_size, low, high}, TARGET_ON_SCREEN.x + target_size.x / 2, TARGET_ON_SCREEN.y + target_size.y / 2)), 0}, 1))
		}
		line_height := mb.calculate_line_height(font)
		for line, i in lines {
			mb.render_text(font, line, {low.x + 4, high.y - 4 - line_height * f32(i + 1), 0})
		}
		mb.screen_end()

		when HAS_BOTTOM_SCREEN {
			mb.bottom_screen_start()
			bottom_low, bottom_high := mb.calculate_bottom_screen_visible_rectangle()
			render_clipped_scene({BOTTOM_SCREEN_SIZE, bottom_low, bottom_high})
			mb.bottom_screen_end()
		}

		if frames == MEASURE_FRAME && READ_BEFORE_PRESENT {
			grid, keep := read_screen()
			top = measure(grid, top_size, "top")
			delete(keep)
		}
		mb.render_end()
		if frames == MEASURE_FRAME && !READ_BEFORE_PRESENT {
			grid, keep := read_screen()
			top = measure(grid, top_size, "top")
			when HAS_BOTTOM_SCREEN do bottom = measure(read_bottom_screen(), BOTTOM_SCREEN_SIZE, "bottom")
			delete(keep)
		}
		frames += 1
	}
}

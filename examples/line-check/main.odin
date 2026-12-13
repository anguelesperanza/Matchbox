package line_check

/*
	P3's check: render_grid, render_line_3d, render_bounds_wires and a create_line_mesh mesh on every target, measured rather
	than looked at.

	Two world passes through one perspective camera, on black. The first draws only a green grid, so the draws it took can be
	read off mbi.draw_count around it: one on the handhelds, which batch a pass's lines, and one a line on PC. The second
	draws a solid red cube, a blue line that runs behind it, a yellow wire box and a magenta line-mesh triangle. On frame 30
	the screen is read back and probed: line pixels are their colour (anywhere within two pixels of the projected point, as
	a one-pixel line lands on either side of it), the blue line is red where the cube is in front of it, and the middle of a
	grid square is still black. The colours are 0 or 1 in each channel, so PC's sRGB and the handhelds' linear agree.
	PC: `odin build examples/line-check -out:build/line_check.exe`. 3DS and Vita: the build scripts, named line_check.3dsx /
	line_check.vpk. The Vita reads black from its display in Vita3K, so it prints its probes for a window capture instead
*/

import "core:fmt"
import "core:math/linalg"
import mb "../../matchbox"

MEASURE_FRAME :: 30

GREEN :: [4]f32{0, 1, 0, 1}
RED :: [4]f32{1, 0, 0, 1}
BLUE :: [4]f32{0, 0, 1, 1}
YELLOW :: [4]f32{1, 1, 0, 1}
MAGENTA :: [4]f32{1, 0, 1, 1}
BLACK :: [4]f32{0, 0, 0, 1}

Probe_Kind :: enum {
	LINE, // the colour is within two pixels of the point
	HIDDEN, // the point is the colour, and the line that runs there is not within two pixels
	UNTOUCHED, // every pixel within one of the point is the colour (black)
}

Probe :: struct {
	name:   string,
	point:  [3]f32, // in the world
	kind:   Probe_Kind,
	color:  [4]f32,
	hidden: [4]f32, // HIDDEN only: the line's colour, which must not show
}

PROBES :: [?]Probe {
	{"grid line x = -2", {-2, 0, -2.5}, .LINE, GREEN, {}},
	{"grid line z = -3", {1.5, 0, -3}, .LINE, GREEN, {}},
	{"grid axis x = 0", {0, 0, -3.5}, .LINE, GREEN, {}},
	{"between grid lines", {-1.5, 0, -2.5}, .UNTOUCHED, BLACK, {}},
	{"between grid lines", {2.5, 0, -3.5}, .UNTOUCHED, BLACK, {}},
	{"line_3d in front", {3, 0.75, -0.5}, .LINE, BLUE, {}},
	{"line_3d behind the cube", {0, 0.75, -0.5}, .HIDDEN, RED, BLUE},
	{"bounds wires edge", {-3.5, 1, 2.5}, .LINE, YELLOW, {}},
	{"line mesh edge", {3.25, 0.7, 2.2}, .LINE, MAGENTA, {}},
}

// Where a world point lands on the screen, in pixels from the top left
calculate_probe_pixel :: proc(camera:mb.Camera, point:[3]f32, size:[2]int) -> [2]int {
	screen, _ := mb.calculate_world_to_screen(camera, point, {0, 0}, {f32(size.x), f32(size.y)})
	return {int(screen.x), size.y - 1 - int(screen.y)}
}

// A read-back picture: how to find pixel (x, y) in it
Pixel_Layout :: enum {
	RGBA_ROWS, // `width * 4` a row, top row first: the PC window
	PANEL_BGR, // the 3DS's screens: on their side, `width` (240) across, B G R
}

Pixel_Grid :: struct {
	pixels: [^]u8,
	width:  int,
	layout: Pixel_Layout,
}

get_pixel :: proc(grid:Pixel_Grid, x, y:int) -> [3]u8 {
	switch grid.layout {
	case .RGBA_ROWS:
		offset := (y * grid.width + x) * 4
		return {grid.pixels[offset], grid.pixels[offset + 1], grid.pixels[offset + 2]}
	case .PANEL_BGR:
		offset := (x * grid.width + (grid.width - 1 - y)) * 3
		return {grid.pixels[offset + 2], grid.pixels[offset + 1], grid.pixels[offset]}
	}
	return {}
}

is_color :: proc(got:[3]u8, color:[4]f32) -> bool {
	for channel in 0 ..< 3 do if abs(int(got[channel]) - int(color[channel] * 255)) > 8 do return false
	return true
}

// Whether any pixel within `reach` of (x, y) is `color`, and whether all are
search :: proc(grid:Pixel_Grid, x, y, reach:int, color:[4]f32) -> (any, all:bool) {
	all = true
	for dy in -reach ..= reach do for dx in -reach ..= reach {
		if is_color(get_pixel(grid, x + dx, y + dy), color) {
			any = true
		} else {
			all = false
		}
	}
	return
}

Result :: struct {
	measured: bool,
	passed:   int,
	failed:   int,
}

measure :: proc(grid:Pixel_Grid, camera:mb.Camera, size:[2]int) -> (result:Result) {
	result.measured = true
	for probe in PROBES {
		pixel := calculate_probe_pixel(camera, probe.point, size)
		got := get_pixel(grid, pixel.x, pixel.y)
		pass := false
		switch probe.kind {
		case .LINE:
			pass, _ = search(grid, pixel.x, pixel.y, 2, probe.color)
		case .HIDDEN:
			shows, _ := search(grid, pixel.x, pixel.y, 2, probe.hidden)
			pass = is_color(got, probe.color) && !shows
		case .UNTOUCHED:
			_, pass = search(grid, pixel.x, pixel.y, 1, probe.color)
		}
		report(fmt.tprintf("line-check: %s at (%d, %d): got %d %d %d, %s", probe.name, pixel.x, pixel.y, got.r, got.g, got.b, "pass" if pass else "FAIL"))
		if pass do result.passed += 1
		else do result.failed += 1
	}
	return
}

describe :: proc(result:Result) -> string {
	if !result.measured do return "probes: from a capture" if !CAN_READ_SCREEN else "probes: measuring"
	if result.failed == 0 do return fmt.tprintf("probes: %d of %d pass", result.passed, result.passed)
	return fmt.tprintf("probes: %d of %d FAIL", result.failed, result.passed + result.failed)
}

main :: proc() {
	mb.init("line-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	size := [2]int{int(window[0]), int(window[1])}
	camera := mb.create_camera_3d({0, 5, 7}, {0, 0, 0}, 50)

	cube_vertices, cube_indices := mb.create_cube_geometry(1.5, colored = false)
	cube := mb.create_lit_mesh(cube_vertices, cube_indices)
	delete(cube_vertices)
	delete(cube_indices)
	defer mb.destroy_mesh(cube)

	// A triangle's outline: three lines, each pair of indices one
	triangle_vertices := [?]mb.Vertex{{position = {0, 0, 0}, color = MAGENTA}, {position = {1, 0, 0}, color = MAGENTA}, {position = {0.5, 1, 0}, color = MAGENTA}}
	triangle_indices := [?]u16{0, 1, 1, 2, 2, 0}
	triangle := mb.create_line_mesh(triangle_vertices[:], triangle_indices[:])
	defer mb.destroy_mesh(triangle)

	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 14 * f32(size.y) / 240, 1)
	defer mb.destroy(font)
	mb.set_screen_height(f32(size.y))

	result: Result
	grid_draws, scene_draws: int
	frames := 0
	for mb.is_running() {
		mb.poll_events()
		mb.render_start()
		mb.clear_background(BLACK)

		before := mb.mbi.draw_count
		mb.camera_start(camera)
		mb.render_grid(10, 1, GREEN)
		mb.camera_end()
		after_grid := mb.mbi.draw_count

		mb.camera_start(camera)
		mb.render_mesh(cube, linalg.matrix4_translate_f32({0, 0.75, 1}), RED)
		mb.render_line_3d({-4, 0.75, -0.5}, {4, 0.75, -0.5}, BLUE)
		mb.render_bounds_wires({-4, 0, 1.5}, {-3, 1, 2.5}, YELLOW)
		mb.render_mesh(triangle, linalg.matrix4_translate_f32({2.5, 0.2, 2.2}))
		mb.camera_end()
		grid_draws, scene_draws = after_grid - before, mb.mbi.draw_count - after_grid

		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		lines := [?]string{"line-check", fmt.tprintf("grid draws: %d", grid_draws), fmt.tprintf("scene draws: %d", scene_draws), describe(result)}
		line_height := mb.calculate_line_height(font)
		for line, i in lines do mb.render_text(font, line, {low.x + 4, high.y - 4 - line_height * f32(i + 1), 0})
		mb.screen_end()

		if frames == MEASURE_FRAME {
			report(fmt.tprintf("line-check: %dx%d, grid draws %d, scene draws %d", size.x, size.y, grid_draws, scene_draws))
			for probe in PROBES {
				pixel := calculate_probe_pixel(camera, probe.point, size)
				report(fmt.tprintf("line-check: probe %s %v %v at (%d, %d)", probe.name, probe.kind, probe.color, pixel.x, pixel.y))
			}
		}
		if frames == MEASURE_FRAME && CAN_READ_SCREEN && READ_BEFORE_PRESENT {
			grid, keep := read_screen()
			result = measure(grid, camera, size)
			delete(keep)
		}
		mb.render_end()
		if frames == MEASURE_FRAME && CAN_READ_SCREEN && !READ_BEFORE_PRESENT {
			grid, keep := read_screen()
			result = measure(grid, camera, size)
			delete(keep)
		}
		frames += 1
	}
}

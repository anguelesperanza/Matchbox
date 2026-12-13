// colour-check: P4's check that a 0.5 grey given any way reads back as 128 on PC, the 3DS and the Vita, and a glTF's linear 0.5 as 188
package colour_check

/*
	The API's colours are sRGB (docs/parity_plan.md, P-D3 (a)): PC decodes them to linear for its sRGB swapchain, the handhelds
	write them as they are, so a 0.5 grey must read 128 everywhere. Drawn on a 0.5 grey clear: six black panels, five of them with
	a 0.5 grey thing on top (a rectangle, a thick line, text, a vertex-coloured mesh, a model whose part colour is 0.5, lighting
	off), and the clear itself probed outside them. Two more panels hold assets/models/colour_check_grey.gltf, whose quads are a
	base colour factor of linear 0.5 and a COLOR_0 of linear 0.5: glTF's colours are linear by its spec, so those must read as
	the sRGB encoding of 0.5, 188, on every target (the handhelds get them encoded by modelpack, .mbm version 4). On frame 30 the
	screen is read and each probe's brightest pixel in its panel's middle must be its expected value +- 1 (the brightest, so the
	text's full-coverage middle is read rather than its soft edge).
	PC: `odin build examples/colour-check -out:build/colour_check.exe`, run from examples/colour-check, where its model's assets
	folder is. 3DS and Vita: the build scripts, named colour_check.3dsx / colour_check.vpk. The Vita reads black from its display
	in Vita3K, so it prints its probe pixels for a window capture instead
*/

import "core:fmt"
import "core:math/linalg"
import mb "../../matchbox"

MEASURE_FRAME :: 30

GREY :: [4]f32{0.5, 0.5, 0.5, 1}
BLACK :: [4]f32{0, 0, 0, 1}

Probe :: struct {
	name:   string,
	center: [2]f32, // world units, which the 2D camera makes pixels from the screen's middle, y up
	reach:  int, // pixels either side of the centre searched for the brightest
	expected: int, // what each channel must read, +- 1
}

// Four places a row, 100 apart, so the 3DS's 400x240 top screen holds them; the clear is read where the last panel would be
PROBES :: [?]Probe {
	{"clear", {150, -55}, 2, 128},
	{"rectangle", {-150, 45}, 10, 128},
	{"line", {-50, 45}, 2, 128},
	{"text", {50, 45}, 14, 128},
	{"glTF part colour", {150, 45}, 10, 188},
	{"vertex colour", {-150, -55}, 10, 128},
	{"part colour", {-50, -55}, 10, 128},
	{"glTF vertex colour", {50, -55}, 10, 188},
}

PANEL :: 60

// Where a world point lands on the screen, in pixels from the top left
calculate_probe_pixel :: proc(camera:mb.Camera, point:[2]f32, size:[2]int) -> [2]int {
	screen, _ := mb.calculate_world_to_screen(camera, {point.x, point.y, 0}, {0, 0}, {f32(size.x), f32(size.y)})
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

Result :: struct {
	measured: bool,
	passed:   int,
	failed:   int,
}

measure :: proc(grid:Pixel_Grid, camera:mb.Camera, size:[2]int) -> (result:Result) {
	result.measured = true
	for probe in PROBES {
		pixel := calculate_probe_pixel(camera, probe.center, size)
		brightest: [3]u8
		for dy in -probe.reach ..= probe.reach do for dx in -probe.reach ..= probe.reach {
			got := get_pixel(grid, pixel.x + dx, pixel.y + dy)
			if int(got.r) + int(got.g) + int(got.b) > int(brightest.r) + int(brightest.g) + int(brightest.b) do brightest = got
		}
		pass := true
		for channel in 0 ..< 3 do if abs(int(brightest[channel]) - probe.expected) > 1 do pass = false
		report(fmt.tprintf("colour-check: %s at (%d, %d): got %d %d %d, want %d, %s", probe.name, pixel.x, pixel.y, brightest.r, brightest.g, brightest.b, probe.expected, "pass" if pass else "FAIL"))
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
	mb.init("colour-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	size := [2]int{int(window[0]), int(window[1])}
	camera := mb.create_camera_2d(f32(size.y)) // one unit a pixel

	quad_vertices, quad_indices := mb.create_quad_geometry(PANEL * 0.6, GREY)
	vertex_mesh := mb.create_mesh(quad_vertices, quad_indices)
	defer mb.destroy_mesh(vertex_mesh)

	// A model of one quad facing the camera, white vertices, its part colour the grey: what a game's material colour is
	lit := make([]mb.Lit_Vertex, len(quad_vertices))
	for vertex, index in quad_vertices do lit[index] = {vertex = {position = vertex.position, uv = vertex.uv, color = {1, 1, 1, 1}}, normal = {0, 0, 1}}
	model := mb.create_model_from_mesh(lit, quad_indices)
	defer mb.destroy_model(model)
	model.parts[0].color = GREY
	delete(lit)
	delete(quad_vertices)
	delete(quad_indices)

	// Its "vertex" quad at its origin, its "part" quad 100 right and 100 up: drawn at the glTF vertex colour's panel, the other lands on its own
	grey_model, grey_model_ok := mb.load_model_checked("colour_check_grey.gltf")
	defer if grey_model_ok do mb.destroy_model(grey_model)
	if !grey_model_ok do report("colour-check: no colour_check_grey.gltf (on PC, run from examples/colour-check), so its two probes fail")

	probe_font := mb.create_font(mb.DEFAULT_FONT_BYTES, 48, 1)
	defer mb.destroy(probe_font)
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 14 * f32(size.y) / 240, 1)
	defer mb.destroy(font)
	mb.set_screen_height(f32(size.y))

	probes := PROBES
	result: Result
	frames := 0
	for mb.is_running() {
		mb.poll_events()
		mb.render_start()
		mb.clear_background(GREY)

		mb.camera_start(camera)
		for probe in probes[1:] do mb.render_rectangle({probe.center.x, probe.center.y, -1}, {PANEL, PANEL}, BLACK)
		mb.render_rectangle({-150, 45, 0}, {PANEL * 0.6, PANEL * 0.6}, GREY)
		mb.render_line({-50, 45 - PANEL * 0.3, 0}, {-50, 45 + PANEL * 0.3, 0}, 8, GREY)
		mb.render_text(probe_font, "I", {42, 30, 0}, GREY)
		mb.render_mesh(vertex_mesh, linalg.matrix4_translate_f32({-150, -55, 0}))
		mb.render_model_at(model, {-50, -55, 0})
		if grey_model_ok do mb.render_model_at(grey_model, {50, -55, 0})
		mb.camera_end()

		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		lines := [?]string{"colour-check", describe(result)}
		line_height := mb.calculate_line_height(font)
		for line, i in lines do mb.render_text(font, line, {low.x + 4, high.y - 4 - line_height * f32(i + 1), 0})
		mb.screen_end()

		if frames == MEASURE_FRAME {
			report(fmt.tprintf("colour-check: %dx%d", size.x, size.y))
			for probe in PROBES {
				pixel := calculate_probe_pixel(camera, probe.center, size)
				report(fmt.tprintf("colour-check: probe %s at (%d, %d) reach %d", probe.name, pixel.x, pixel.y, probe.reach))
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

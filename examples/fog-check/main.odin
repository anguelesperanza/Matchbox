// fog-check: P5's check that fog and hemisphere ambient land where the f64 model puts them on PC and the Vita, per pixel and per vertex
package fog_check

/*
	No lights, so a lit quad is the hemisphere ambient alone: sky and ground blended by how far its normal faces up, then fogged by
	its distance from the eye. Five quads face the camera at distances from inside the fog's start to past its end, three nearer
	ones lean up and down for the hemisphere, and a row lit per vertex repeats two of each. On frame 30 every quad's middle is
	probed and set against the model of each target's maths: PC blends in exact sRGB-decoded linear light, the Vita in a 2.2 power
	(mbsc's CG_LIGHT_FINISH). The Vita3K display reads black, so the Vita prints where to look and its window is captured instead.
	Afterwards three timing phases of 120 frames draw a stack of see-through lit quads over the screen with the finish off, with
	fog and the hemisphere, and with those and AgX, and print the mean frame time of each.
	PC: `odin build examples/fog-check -out:build/fog_check.exe`. Vita: vita_build.bat, named fog_check.vpk.
*/

import "core:fmt"
import "core:log"
import "core:math"
import mb "../../matchbox"

MEASURE_FRAME :: 30
PHASE_FRAMES :: 120

SKY :: [4]f32{0.95, 0.85, 0.6, 1}
GROUND :: [4]f32{0.15, 0.25, 0.45, 1}
FOG :: [4]f32{0.55, 0.65, 0.8, 1}
FOG_START :: 3
FOG_END :: 10

Quad :: struct {
	name:       string,
	center:     [3]f32, // world space; the camera is at the origin looking down -Z, so this is eye space too
	tilt:       f32, // degrees the normal leans up from facing the camera
	per_vertex: bool,
}

QUADS :: [?]Quad {
	{"near", {-1.53, 0.52, -2}, 0, false},
	{"fog 4", {-1.53, 1.04, -4}, 0, false},
	{"fog 6", {0, 1.55, -6}, 0, false},
	{"fog 8", {3.06, 2.07, -8}, 0, false},
	{"past end", {8.4, 2.85, -11}, 0, false},
	{"leans up", {-0.9, -0.55, -2.5}, 60, false},
	{"leans down", {0, -0.55, -2.5}, -60, false},
	{"leans up a little", {0.9, -0.55, -2.5}, 30, false},
	{"vertex near", {-2.2, -1.25, -3}, 0, true},
	{"vertex fog 7", {-0.6, -2.3, -7}, 0, true},
	{"vertex leans up", {0.9, -1.2, -3}, 60, true},
}

decode_srgb :: proc(c: f64) -> f64 {return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)}
encode_srgb :: proc(c: f64) -> f64 {return c * 12.92 if c <= 0.0031308 else 1.055 * math.pow(c, 1 / 2.4) - 0.055}
decode_power :: proc(c: f64) -> f64 {return math.pow(c, 2.2)}
encode_power :: proc(c: f64) -> f64 {return math.pow(c, 1 / 2.2)}

// What a quad's middle reads on each target, 0..255: the ambient blended between ground and sky, then towards the fog, in each target's linear light
calculate_expected :: proc(quad: Quad, srgb: bool) -> (result: [3]f64) {
	up := math.sin(f64(quad.tilt) * math.PI / 180) * 0.5 + 0.5
	distance := math.sqrt(f64(quad.center.x * quad.center.x + quad.center.y * quad.center.y + quad.center.z * quad.center.z))
	fog := clamp((distance - FOG_START) / (FOG_END - FOG_START), 0, 1)
	sky, ground, fog_color := SKY, GROUND, FOG
	for lane in 0 ..< 3 {
		decode := decode_srgb if srgb else decode_power
		encode := encode_srgb if srgb else encode_power
		ambient := decode(f64(ground[lane])) + (decode(f64(sky[lane])) - decode(f64(ground[lane]))) * up
		result[lane] = 255 * encode(ambient + (decode(f64(fog_color[lane])) - ambient) * fog)
	}
	return
}

// A square quad of `size` centred on `center`, its normal leant `tilt` degrees up from +Z, wound to face the camera
create_quad_model :: proc(center: [3]f32, size: f32, tilt: f32) -> mb.Model {
	angle := tilt * math.PI / 180
	normal := [3]f32{0, math.sin(angle), math.cos(angle)}
	across := [3]f32{1, 0, 0}
	along := [3]f32{0, math.cos(angle), -math.sin(angle)} // up the quad's face, at right angles to the normal
	half := size / 2
	corners := [4][2]f32{{-1, -1}, {1, -1}, {1, 1}, {-1, 1}}
	vertices := make([]mb.Lit_Vertex, 4)
	defer delete(vertices)
	for corner, index in corners {
		position := center + across * corner.x * half + along * corner.y * half
		vertices[index] = {vertex = {position = position, uv = {0, 0}, color = {1, 1, 1, 1}}, normal = normal}
	}
	indices := []u16{0, 1, 2, 0, 2, 3}
	model := mb.create_model_from_mesh(vertices, indices)
	model.parts[0].material.specular_strength = 0
	return model
}

calculate_probe_pixel :: proc(camera: mb.Camera, point: [3]f32, size: [2]int) -> [2]int {
	screen, _ := mb.calculate_world_to_screen(camera, point, {0, 0}, {f32(size.x), f32(size.y)})
	return {int(screen.x), size.y - 1 - int(screen.y)}
}

Phase :: enum {
	PROBE, // fog and the hemisphere, the probes' scene
	FINISH_OFF, // a flat ambient, no fog, no curve: the cost of the lighting alone
	FOG, // fog and the hemisphere
	AGX, // those and AgX, exposure 1.5
}

set_phase_lighting :: proc(phase: Phase) {
	settings := mb.Lighting_Settings{enabled = true, ambient = SKY, hemisphere = true, ambient_ground = GROUND, fog = {enabled = true, color = FOG, start = FOG_START, end = FOG_END}}
	switch phase {
	case .PROBE, .FOG:
	case .FINISH_OFF:
		settings.hemisphere = false
		settings.fog.enabled = false
	case .AGX:
		settings.exposure = 1.5
		settings.tonemap = .AGX
	}
	mb.set_lighting(settings)
}

main :: proc() {
	mb.init("fog-check", 960, 544)
	defer mb.cleanup()

	window := mb.get_window_size()
	size := [2]int{int(window[0]), int(window[1])}
	camera := mb.create_camera_3d({0, 0, 0}, {0, 0, -1}, 60, 0.1, 100)
	when ODIN_OS == .Windows do context.logger = log.create_console_logger() // the handhelds' is installed already

	// P-D2's lighting gaps, set twice so the log shows each warns once: an area light and a shadow (the handhelds), and one light more than this target's slots
	gaps := make([]mb.Light, mb.get_max_lights() + 1)
	defer delete(gaps)
	gaps[0] = mb.create_area_rect_light({0, 2, -3}, {0, -1, 0}, {1, 0, 0}, 1, 1)
	gaps[1] = mb.create_directional_light({0, -1, 0})
	gaps[1].casts_shadow = true
	for _ in 0 ..< 2 do mb.set_lights(gaps)
	mb.set_lights({})

	quads := QUADS
	models: [len(QUADS)]mb.Model
	for quad, index in quads {
		models[index] = create_quad_model(quad.center, 0.6 * max(1, -quad.center.z / 3), quad.tilt)
		if quad.per_vertex do models[index].parts[0].material.lighting = .PER_VERTEX
	}
	defer for model in models do mb.destroy_model(model)
	// The timing stack: full-screen quads at 1.5 units, see-through so every one is shaded
	stack := create_quad_model({0, 0, -1.5}, 4, 0)
	defer mb.destroy_model(stack)

	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 14 * f32(size.y) / 240, 1)
	defer mb.destroy(font)
	mb.set_screen_height(f32(size.y))

	status := "probes: measuring" if CAN_READ_SCREEN else "probes: from a capture"
	frames := 0
	phase_time: f64
	for mb.is_running() {
		mb.poll_events()
		phase := Phase.PROBE
		timing := frames >= 60 && frames < 60 + 3 * PHASE_FRAMES
		if timing do phase = Phase(1 + (frames - 60) / PHASE_FRAMES)
		set_phase_lighting(phase)
		if timing do phase_time += f64(mb.get_delta_time())

		mb.render_start()
		mb.clear_background(FOG)
		mb.camera_start(camera)
		for model in models do mb.render_model_at(model, {0, 0, 0})
		if timing do for _ in 0 ..< 12 do mb.render_model_at(stack, {0, 0, 0}, {1, 1, 1, 0.3})
		mb.camera_end()

		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		lines := [?]string{"fog-check", status}
		line_height := mb.calculate_line_height(font)
		for line, i in lines do mb.render_text(font, line, {low.x + 4, high.y - 4 - line_height * f32(i + 1), 0})
		mb.screen_end()

		if frames == MEASURE_FRAME {
			report(fmt.tprintf("fog-check: %dx%d", size.x, size.y))
			passed, failed := 0, 0
			grid: Pixel_Grid
			keep: []u8
			if CAN_READ_SCREEN do grid, keep = read_screen()
			for quad in quads {
				pixel := calculate_probe_pixel(camera, quad.center, size)
				pc, vita := calculate_expected(quad, true), calculate_expected(quad, false)
				line := fmt.tprintf("fog-check: probe %s at (%d, %d): PC model %.1f %.1f %.1f, Vita model %.1f %.1f %.1f", quad.name, pixel.x, pixel.y, pc.r, pc.g, pc.b, vita.r, vita.g, vita.b)
				if CAN_READ_SCREEN {
					got := get_mean_pixel(grid, pixel)
					pass := true
					for lane in 0 ..< 3 do if abs(got[lane] - pc[lane]) > 2 do pass = false
					line = fmt.tprintf("%s; got %.1f %.1f %.1f, %s", line, got.r, got.g, got.b, "pass" if pass else "FAIL")
					if pass do passed += 1
					else do failed += 1
				}
				report(line)
			}
			if CAN_READ_SCREEN {
				status = fmt.tprintf("probes: %d of %d pass", passed, passed + failed) if failed == 0 else fmt.tprintf("probes: %d of %d FAIL", failed, passed + failed)
				report(fmt.tprintf("fog-check: %s", status))
			}
			delete(keep)
		}
		mb.render_end()
		frames += 1
		if timing && (frames - 60) % PHASE_FRAMES == 0 {
			report(fmt.tprintf("fog-check: timing %v: %.3f ms a frame over %d frames", phase, 1000 * phase_time / PHASE_FRAMES, PHASE_FRAMES))
			phase_time = 0
		}
	}
}

// A read-back picture, `width * 4` bytes a row, top row first
Pixel_Grid :: struct {
	pixels: [^]u8,
	width:  int,
}

// The mean of the 5 x 5 pixels around `pixel`
get_mean_pixel :: proc(grid: Pixel_Grid, pixel: [2]int) -> (mean: [3]f64) {
	for dy in -2 ..= 2 do for dx in -2 ..= 2 {
		offset := ((pixel.y + dy) * grid.width + pixel.x + dx) * 4
		for lane in 0 ..< 3 do mean[lane] += f64(grid.pixels[offset + lane]) / 25
	}
	return
}

// fog-check: P5's check that fog and hemisphere ambient land where the f64 model puts them on PC, the Vita and the 3DS, per pixel and per vertex
package fog_check

/*
	No lights, so a lit quad is the hemisphere ambient alone: sky and ground blended by how far its normal faces up, then fogged by
	its distance from the eye. Five quads face the camera at distances from inside the fog's start to past its end, three nearer
	ones lean up and down for the hemisphere, and a row lit per vertex repeats two of each. On frame 30 every quad's middle is
	probed and set against the model of each target's maths: PC blends in exact sRGB-decoded linear light, the Vita in a 2.2 power
	(mbsc's CG_LIGHT_FINISH). The 3DS fogs by depth along the view and blends the fog as written, and lit per pixel its ambient is
	the hemisphere's middle (render_3ds's Pica_Finish). The Vita3K display reads black, so the Vita prints where to look and its window
	is captured instead; the 3DS reads its framebuffer after render_end and prints on its bottom screen.
	On frame 50 the same probes are read again with an exposure of 1.5. On the handhelds, frames 52 to 59 light the scene with nine
	lights, one an area light, and then with the eight nearest and a point light at the area light's centre: every probe must read the
	same, since a handheld keeps the nearest eight and draws an area light as that point. Afterwards three timing phases of 120 frames draw a stack of see-through lit quads over the screen with the finish off, with
	fog and the hemisphere, and with those and AgX, and print the mean frame time of each.
	PC: `odin build examples/fog-check -out:build/fog_check.exe`. Vita: vita_build.bat, named fog_check.vpk. 3DS: 3ds_build.bat, named fog_check.3dsx.
*/

import "core:fmt"
import "core:log"
import "core:math"
import "core:strings"
import mb "../../matchbox"

MEASURE_FRAME :: 30
EXPOSURE_FRAME :: 50 // the probes again, with an exposure
EXPOSURE :: 1.5
LIGHTS_FRAME :: 52 // the handhelds: nine lights with an area light, then the eight nearest with a point light in its place, four frames each
NEAR :: 0.1
FAR :: 100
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

// What a quad's middle reads on each target, 0..255: the ambient blended between ground and sky, times the exposure, then towards the fog, in each target's linear light
calculate_expected :: proc(quad: Quad, srgb: bool, exposure: f64) -> (result: [3]f64) {
	up := math.sin(f64(quad.tilt) * math.PI / 180) * 0.5 + 0.5
	distance := math.sqrt(f64(quad.center.x * quad.center.x + quad.center.y * quad.center.y + quad.center.z * quad.center.z))
	fog := clamp((distance - FOG_START) / (FOG_END - FOG_START), 0, 1)
	sky, ground, fog_color := SKY, GROUND, FOG
	for lane in 0 ..< 3 {
		decode := decode_srgb if srgb else decode_power
		encode := encode_srgb if srgb else encode_power
		ambient := min((decode(f64(ground[lane])) + (decode(f64(sky[lane])) - decode(f64(ground[lane]))) * up) * exposure, 1)
		result[lane] = 255 * encode(ambient + (decode(f64(fog_color[lane])) - ambient) * fog)
	}
	return
}

// How much colour the 3DS's fog table keeps at d along the view: its 128 entries, each rounded to 1/2048, even in distance from far to near, and the straight line between two (light.odin's calculate_fog_table)
calculate_fog_kept_3ds :: proc(d: f64) -> f64 {
	kept :: proc(index: int) -> f64 {
		distance := FAR - f64(index) / 128 * (FAR - NEAR)
		return min(math.round((1 - clamp((distance - FOG_START) / (FOG_END - FOG_START), 0, 1)) * 2048), 2047) / 2048
	}
	index := (FAR - d) / (FAR - NEAR) * 128
	entry := clamp(int(index), 0, 127)
	return kept(entry) + (kept(entry + 1) - kept(entry)) * (index - f64(entry))
}

// The 3DS's exposure stage: a byte constant times a scale of 1, 2 or 4 (light.odin's calculate_exposure_stage), on the exposure's 1 / 2.2 power
calculate_exposure_3ds :: proc(exposure: f64) -> f64 {
	scaled := math.pow(exposure, 1 / 2.2)
	scale := 1.0
	for scale < 4 && scaled > scale do scale *= 2
	return math.round(scaled / scale * 255) / 255 * scale
}

// What a quad's middle reads on the 3DS, 0..255: the per-vertex hemisphere blended decoded by a 2.2 power, per pixel its middle, then fogged by depth and blended as written
calculate_expected_3ds :: proc(quad: Quad, exposure: f64) -> (result: [3]f64) {
	up := math.sin(f64(quad.tilt) * math.PI / 180) * 0.5 + 0.5 if quad.per_vertex else 0.5
	fog := 1 - calculate_fog_kept_3ds(f64(-quad.center.z))
	sky, ground, fog_color := SKY, GROUND, FOG
	for lane in 0 ..< 3 {
		ambient := encode_power(decode_power(f64(ground[lane])) + (decode_power(f64(sky[lane])) - decode_power(f64(ground[lane]))) * up)
		ambient = min(ambient * calculate_exposure_3ds(exposure), 1)
		result[lane] = 255 * (ambient + (f64(fog_color[lane]) - ambient) * fog)
	}
	return
}

// Probes every quad's middle, prints each against the model of the target that drew it, and answers the status line
measure_probes :: proc(camera: mb.Camera, size: [2]int, exposure: f64) -> string {
	report(fmt.tprintf("fog-check: %dx%d, exposure %.1f", size.x, size.y, exposure))
	quads := QUADS
	passed, failed := 0, 0
	grid: Pixel_Grid
	keep: []u8
	defer delete(keep)
	if CAN_READ_SCREEN do grid, keep = read_screen()
	for quad in quads {
		pixel := calculate_probe_pixel(camera, quad.center, size)
		pc, vita, pica := calculate_expected(quad, true, exposure), calculate_expected(quad, false, exposure), calculate_expected_3ds(quad, exposure)
		// The 3DS's bottom screen holds short lines: what it read and its own model
		when ODIN_OS == .Windows || mb.VITA {
			line := fmt.tprintf("fog-check: probe %s at (%d, %d): PC model %.1f %.1f %.1f, Vita model %.1f %.1f %.1f, 3DS model %.1f %.1f %.1f", quad.name, pixel.x, pixel.y, pc.r, pc.g, pc.b, vita.r, vita.g, vita.b, pica.r, pica.g, pica.b)
			want := pc
		} else {
			line := fmt.tprintf("%s:", quad.name)
			want := pica
		}
		if CAN_READ_SCREEN {
			got := get_mean_pixel(grid, pixel)
			pass := true
			for lane in 0 ..< 3 do if abs(got[lane] - want[lane]) > 2 do pass = false
			when ODIN_OS == .Windows || mb.VITA {
				line = fmt.tprintf("%s; got %.1f %.1f %.1f, %s", line, got.r, got.g, got.b, "pass" if pass else "FAIL")
			} else {
				line = fmt.tprintf("%s %.0f %.0f %.0f / %.1f %.1f %.1f %s", line, got.r, got.g, got.b, want.r, want.g, want.b, "ok" if pass else "FAIL")
			}
			if pass do passed += 1
			else do failed += 1
		}
		report(line)
	}
	if !CAN_READ_SCREEN do return "probes: from a capture"
	status := fmt.tprintf("probes: %d of %d pass", passed, passed + failed) if failed == 0 else fmt.tprintf("probes: %d of %d FAIL", failed, passed + failed)
	report(fmt.tprintf("fog-check: %s", status))
	return status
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
	EXPOSURE, // the probes' scene with an exposure of 1.5, probed again
}

set_phase_lighting :: proc(phase: Phase) {
	settings := mb.Lighting_Settings{enabled = true, ambient = SKY, hemisphere = true, ambient_ground = GROUND, fog = {enabled = true, color = FOG, start = FOG_START, end = FOG_END}}
	switch phase {
	case .PROBE, .FOG:
	case .FINISH_OFF:
		settings.hemisphere = false
		settings.fog.enabled = false
	case .AGX:
		settings.exposure = EXPOSURE
		settings.tonemap = .AGX
	case .EXPOSURE:
		settings.exposure = EXPOSURE
	}
	mb.set_lighting(settings)
}

main :: proc() {
	mb.init("fog-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	size := [2]int{int(window[0]), int(window[1])}
	camera := mb.create_camera_3d({0, 0, 0}, {0, 0, -1}, 60, NEAR, FAR)
	when ODIN_OS == .Windows do context.logger = log.create_console_logger() // the handhelds' is installed already
	context.logger = wrap_logger(context.logger)

	// P-D2's lighting gaps, set twice so the log shows each warns once: an area light and a shadow (the handhelds), and one light more than this target's slots
	gaps := make([]mb.Light, mb.get_max_lights() + 1)
	defer delete(gaps)
	gaps[0] = mb.create_area_rectangle_light({0, 2, -3}, {0, -1, 0}, {1, 0, 0}, 1, 1)
	gaps[1] = mb.create_directional_light({0, -1, 0})
	gaps[1].casts_shadow = true
	for _ in 0 ..< 2 do mb.set_lights(gaps)
	mb.set_lights({})

	// Nine lights where an area light leads and a far bulb is the one too many, and what the handhelds should make of them
	when ODIN_OS != .Windows {
		with_area: [9]mb.Light
		as_points: [8]mb.Light
		with_area[0] = mb.create_area_rectangle_light({0, 0, -1}, {0, 0, -1}, {1, 0, 0}, 1, 1, {0.5, 0.4, 0.3, 1})
		as_points[0] = mb.create_point_light({0, 0, -1}, {0.5, 0.4, 0.3, 1})
		for index in 1 ..< 8 {
			bulb := mb.create_point_light({f32(index) - 4, 3, -5}, {0.1, 0.1, 0.15, 1})
			with_area[index] = bulb
			as_points[index] = bulb
		}
		with_area[8] = mb.create_point_light({0, 0, 60}, {1, 1, 1, 1})
		lit_probes: [2][len(QUADS)][3]f64
	}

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
		phase := Phase.EXPOSURE if frames > MEASURE_FRAME else Phase.PROBE
		timing := frames >= 60 && frames < 60 + 3 * PHASE_FRAMES
		if timing do phase = Phase(1 + (frames - 60) / PHASE_FRAMES)
		set_phase_lighting(phase)
		if timing do phase_time += f64(mb.get_delta_time())

		when ODIN_OS != .Windows {
			if frames == LIGHTS_FRAME do mb.set_lights(with_area[:])
			if frames == LIGHTS_FRAME + 4 do mb.set_lights(as_points[:])
			if frames == LIGHTS_FRAME + 8 do mb.set_lights({})
		}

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

		if !READ_AFTER_PRESENT do measure_frame(frames, camera, size, &status)
		mb.render_end()
		if READ_AFTER_PRESENT do measure_frame(frames, camera, size, &status)
		when ODIN_OS != .Windows {
			if CAN_READ_SCREEN && (frames == LIGHTS_FRAME + 3 || frames == LIGHTS_FRAME + 7) {
				grid, keep := read_screen()
				for quad, index in quads do lit_probes[0 if frames == LIGHTS_FRAME + 3 else 1][index] = get_mean_pixel(grid, calculate_probe_pixel(camera, quad.center, size))
				delete(keep)
				if frames == LIGHTS_FRAME + 7 {
					worst: f64
					for index in 0 ..< len(QUADS) do for lane in 0 ..< 3 do worst = max(worst, abs(lit_probes[0][index][lane] - lit_probes[1][index][lane]))
					lit := lit_probes[0][0]
					report(fmt.tprintf("fog-check: nine lights with an area light against the nearest eight with a point: worst %.1f apart, %s (near reads %.0f %.0f %.0f)", worst, "same" if worst == 0 else "DIFFERENT", lit.r, lit.g, lit.b))
				}
			}
		}
		frames += 1
		if timing && (frames - 60) % PHASE_FRAMES == 0 {
			report(fmt.tprintf("fog-check: timing %v: %.3f ms a frame over %d frames", phase, 1000 * phase_time / PHASE_FRAMES, PHASE_FRAMES))
			phase_time = 0
		}
	}
}

// The probes on their two frames: the status line keeps the first's, unless the second fails
measure_frame :: proc(frames: int, camera: mb.Camera, size: [2]int, status: ^string) {
	if frames == MEASURE_FRAME do status^ = measure_probes(camera, size, 1)
	if frames == EXPOSURE_FRAME {
		second := measure_probes(camera, size, EXPOSURE)
		if strings.contains(second, "FAIL") do status^ = second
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

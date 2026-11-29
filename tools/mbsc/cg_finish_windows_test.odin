package mbsc

import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"

// The Vita's finish and hemisphere (CG_LIGHT_FINISH, CG_LIGHT_FUNCTIONS, mesh_vertex_lit.mbs) against an f64 model of their description, the Cg text run as HLSL on WARP, and that model against PC's exact-sRGB one

@(private = "file")
decode :: proc(c: f64) -> f64 {return math.pow(max(c, 0), 2.2)}

@(private = "file")
encode :: proc(c: f64) -> f64 {return math.pow(max(c, 0), 1 / 2.2)}

@(private = "file")
decode_srgb :: proc(c: f64) -> f64 {return c / 12.92 if c <= 0.04045 else math.pow((c + 0.055) / 1.055, 2.4)}

@(private = "file")
encode_srgb :: proc(c: f64) -> f64 {
	c := clamp(c, 0, 1)
	return c * 12.92 if c <= 0.0031308 else 1.055 * math.pow(c, 1 / 2.4) - 0.055
}

// The tonemaps of light.odin's Tonemap, in linear light: none clamps, Reinhard x / (1 + x), Narkowicz's ACES fit, and AgX by its published contrast fit
@(private = "file")
tonemap :: proc(c: [3]f64, kind: int) -> (result: [3]f64) {
	switch kind {
	case 1:
		for lane in 0 ..< 3 do result[lane] = c[lane] / (1 + c[lane])
	case 2:
		for lane in 0 ..< 3 do result[lane] = clamp((c[lane] * (2.51 * c[lane] + 0.03)) / (c[lane] * (2.43 * c[lane] + 0.59) + 0.14), 0, 1)
	case 3:
		into := [3][3]f64{{0.842479062253094, 0.0423282422610123, 0.0423756549057051}, {0.0784335999999992, 0.878468636469772, 0.0784336}, {0.0792237451477643, 0.0791661274605434, 0.879142973793104}}
		out := [3][3]f64{{1.19687900512017, -0.0528968517574562, -0.0529716355144438}, {-0.0980208811401368, 1.15190312990417, -0.0980434501171241}, {-0.0990297440797205, -0.0989611768448433, 1.15107367264116}}
		v: [3]f64
		// HLSL's mul(row vector, matrix): column j is the sum over rows i of v[i] * m[i][j]
		for j in 0 ..< 3 do for i in 0 ..< 3 do v[j] += c[i] * into[i][j]
		for lane in 0 ..< 3 {
			x := (clamp(math.log2(max(v[lane], 1e-10)), -12.47393, 4.026069) + 12.47393) / (4.026069 + 12.47393)
			x2 := x * x
			x4 := x2 * x2
			v[lane] = 15.5 * x4 * x2 - 40.14 * x4 * x + 31.96 * x4 - 6.868 * x2 * x + 0.4298 * x2 + 0.1191 * x - 0.00232
		}
		for j in 0 ..< 3 do for i in 0 ..< 3 do result[j] += v[i] * out[i][j]
		for lane in 0 ..< 3 do result[lane] = clamp(math.pow(max(result[lane], 0), 2.2), 0, 1)
	case:
		for lane in 0 ..< 3 do result[lane] = clamp(c[lane], 0, 1)
	}
	return
}

@(private = "file")
Finish_Case :: struct {
	color:     [3]f64, // the lit colour as the Vita's sums hold it, sRGB-ish
	exposure:  f64,
	tonemap:   int,
	fog:       bool,
	distance:  f64,
}

@(private = "file")
FOG_START :: 2.0
@(private = "file")
FOG_END :: 10.0
@(private = "file")
FOG_COLOR :: [3]f64{0.6, 0.7, 0.8}

// The Vita's finish as described: exposure, then (only while a curve or fog is on) decode, curve, fog blend, encode
@(private = "file")
calculate_vita_finish :: proc(c: Finish_Case) -> (result: [3]f64) {
	fog := clamp((c.distance - FOG_START) / (FOG_END - FOG_START), 0, 1) if c.fog else 0
	if c.tonemap == 0 && !c.fog {
		for lane in 0 ..< 3 do result[lane] = clamp(c.color[lane] * math.pow(c.exposure, 1 / 2.2), 0, 1)
		return
	}
	light: [3]f64
	for lane in 0 ..< 3 do light[lane] = decode(c.color[lane]) * c.exposure
	light = tonemap(light, c.tonemap)
	fog_color := FOG_COLOR
	for lane in 0 ..< 3 do result[lane] = encode(light[lane] + (decode(fog_color[lane]) - light[lane]) * fog)
	return
}

// PC's, with the same API colours decoded exactly and the swapchain's encode at the end
@(private = "file")
calculate_pc_finish :: proc(c: Finish_Case) -> (result: [3]f64) {
	fog := clamp((c.distance - FOG_START) / (FOG_END - FOG_START), 0, 1) if c.fog else 0
	light: [3]f64
	for lane in 0 ..< 3 do light[lane] = decode_srgb(c.color[lane]) * c.exposure
	light = tonemap(light, c.tonemap)
	fog_color := FOG_COLOR
	for lane in 0 ..< 3 do result[lane] = encode_srgb(light[lane] + (decode_srgb(fog_color[lane]) - light[lane]) * fog)
	return
}

// The Cg's light functions and finish, with their uniforms as constant buffers: the lights at b3, the inputs at b2
@(private = "file")
create_finish_hlsl :: proc(result: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	fmt.sbprintln(&builder, "cbuffer game_block : register(b2) { float4 color_in; float4 view_in; float4 quat_in; };")
	fmt.sbprintln(&builder, "cbuffer lights_block : register(b3) {")
	fmt.sbprintln(&builder, "    float4 lights_ambient; float4 lights_direction[8]; float4 lights_diffuse[8]; float4 lights_specular[8]; float4 lights_position[8]; float4 lights_cone[8];")
	fmt.sbprintln(&builder, "    float4 lights_ground; float4 lights_up; float4 lights_fog_color; float4 lights_fog_range;")
	fmt.sbprintln(&builder, "    float3 lights_split; float render_shininess; float render_specular_strength;")
	fmt.sbprintln(&builder, "};")
	write_light_functions_cg(&builder, "render")
	fmt.sbprintln(&builder, "struct Vertex_In { float3 position : position; float2 uv : texcoord; float4 color : color; };")
	fmt.sbprintln(&builder, "float4 vertex_main(Vertex_In input) : SV_POSITION { return float4(input.position.xy, 0.0, 1.0); }")
	fmt.sbprintfln(&builder, "float4 fragment_main() : SV_TARGET {{ return %s; }}", result)
	return strings.to_string(builder)
}

@(private = "file")
render_finish :: proc(result: string, color, view, quat: [4]f32, scene_rows: [4][4]f32, ambient: [4]f32 = {}) -> (pixel: [4]f32, message: string) {
	game := make([]f32, 12, context.temp_allocator)
	color, view, quat := color, view, quat
	copy(game[0:4], color[:])
	copy(game[4:8], view[:])
	copy(game[8:12], quat[:])
	lights := make([]f32, 4 + 5 * 32 + 16 + 8, context.temp_allocator)
	ambient := ambient
	copy(lights[0:4], ambient[:])
	for row, index in scene_rows {
		row := row
		copy(lights[4 + 5 * 32 + index * 4:], row[:])
	}
	vertices := [?]f32{-1, -1, 0, 0, 0, 0, 0, 0, 0, 3, -1, 0, 0, 0, 0, 0, 0, 0, -1, 3, 0, 0, 0, 0, 0, 0, 0}
	indices := [?]u16{0, 1, 2}
	pixels, render_message := gpu_render(
		Gpu_Job{hlsl = create_finish_hlsl(result), vertex_entry = "vertex_main", pixel_entry = "fragment_main", width = 1, height = 1, vertices = vertices[:], indices = indices[:], game = game, lights = lights},
	)
	if render_message != "" do return {}, render_message
	return pixel_at(pixels, 1, 0, 0), ""
}

@(private = "file")
narrow :: proc(v: [3]f64, w: f32 = 1) -> [4]f32 {return {f32(v.x), f32(v.y), f32(v.z), w}}

@(test)
the_vita_finish_matches_the_model :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	cases := make([dynamic]Finish_Case, context.temp_allocator)
	colors := [?][3]f64{{0.05, 0.25, 0.5}, {0.8, 0.4, 0.1}, {1, 1, 1}, {0.3, 0.6, 0.9}}
	for color in colors {
		for exposure in ([?]f64{1, 0.5, 2}) do for kind in 0 ..< 4 do append(&cases, Finish_Case{color = color, exposure = exposure, tonemap = kind})
		for distance in ([?]f64{1, 2, 4, 6, 8, 10, 12}) do for kind in ([?]int{0, 1}) do append(&cases, Finish_Case{color = color, exposure = 1, tonemap = kind, fog = true, distance = distance})
	}
	worst_gpu, worst_target, worst_fog_target: f64
	for c in cases {
		fog_decoded := [3]f64{decode(FOG_COLOR.x), decode(FOG_COLOR.y), decode(FOG_COLOR.z)}
		rows := [4][4]f32{{}, {}, narrow(fog_decoded, 1 if c.fog else 0), {f32(FOG_START), f32(1 / (FOG_END - FOG_START)), f32(math.pow(c.exposure, 1 / 2.2)), f32(c.tonemap)}}
		got, message := render_finish("mbs_light_finish(color_in, view_in.xyz)", narrow(c.color, 0.5), {0, 0, f32(c.distance), 0}, {0, 0, 0, 1}, rows)
		if message != "" {
			testing.expect(t, false, message)
			return
		}
		want := calculate_vita_finish(c)
		pc := calculate_pc_finish(c)
		testing.expectf(t, got.w == 0.5, "the finish changed the alpha: %v", got)
		for lane in 0 ..< 3 {
			worst_gpu = max(worst_gpu, abs(f64(got[lane]) - want[lane]))
			worst_target = max(worst_target, abs(want[lane] - pc[lane]))
			if c.fog && c.tonemap == 0 do worst_fog_target = max(worst_fog_target, abs(want[lane] - pc[lane]))
		}
	}

	// The hemisphere: sky and ground blended by the normal's up-ness, decoded; the normals face up, down, sideways and half way up
	sky := [3]f64{0.9, 0.5, 0.2}
	ground := [3]f64{0.1, 0.3, 0.6}
	ground_decoded := [3]f64{decode(ground.x), decode(ground.y), decode(ground.z)}
	worst_hemisphere_gpu, worst_hemisphere_target: f64
	for normal in ([?][3]f64{{0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0.70710678, 0.70710678, 0}, {0, 0.5, 0.8660254}}) {
		quat := [4]f64{-normal.y, normal.x, 0, 1 + normal.z}
		length := math.sqrt(quat.x * quat.x + quat.y * quat.y + quat.w * quat.w)
		rows := [4][4]f32{narrow(ground_decoded, 0), {0, 1, 0, 1}, {}, {0, 1, 1, 0}}
		got, message := render_finish("mbs_light_diffuse(quat_in, view_in.xyz)", {}, {0, 0, 4, 0}, {f32(quat.x / length), f32(quat.y / length), 0, f32(quat.w / length)}, rows, narrow(sky))
		if message != "" {
			testing.expect(t, false, message)
			return
		}
		up := normal.y * 0.5 + 0.5
		for lane in 0 ..< 3 {
			want := encode(ground_decoded[lane] + (decode(sky[lane]) - ground_decoded[lane]) * up)
			pc := encode_srgb(decode_srgb(ground[lane]) + (decode_srgb(sky[lane]) - decode_srgb(ground[lane])) * up)
			worst_hemisphere_gpu = max(worst_hemisphere_gpu, abs(f64(got[lane]) - want))
			worst_hemisphere_target = max(worst_hemisphere_target, abs(want - pc))
		}
	}

	testing.expectf(t, worst_gpu < 1e-4, "the Vita's finish is %v from its model", worst_gpu)
	testing.expectf(t, worst_hemisphere_gpu < 1e-4, "the Vita's hemisphere is %v from its model", worst_hemisphere_gpu)
	// The 2.2 power against the exact sRGB curve, the stated tolerance between the Vita and PC: 2/255 for fog and the hemisphere, 6/255 with an exposure or a curve, where the darks part most
	testing.expectf(t, worst_fog_target * 255 < 2 && worst_hemisphere_target * 255 < 2, "the Vita's model is %v (fog) and %v (hemisphere) from PC's, in 1/255", worst_fog_target * 255, worst_hemisphere_target * 255)
	testing.expectf(t, worst_target * 255 < 6, "the Vita's model is %v from PC's with an exposure or a curve, in 1/255", worst_target * 255)
	fmt.printfln("Vita finish: worst %.2e (Cg on the device) from the f64 model over %d cases; the model %.2f/255 from PC's (fog alone %.2f/255)", worst_gpu, len(cases), worst_target * 255, worst_fog_target * 255)
	fmt.printfln("Vita hemisphere: worst %.2e (Cg on the device) from the f64 model; the model %.2f/255 from PC's", worst_hemisphere_gpu, worst_hemisphere_target * 255)
}

// mesh_vertex_lit.mbs's hemisphere on the Vita, run by the IR interpreter: no lights, so the vertex colour is the hemisphere ambient alone
@(test)
the_vita_per_vertex_hemisphere_matches_the_model :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	source, _ := strings.replace_all(#load("../../matchbox/shaders/mesh_vertex_lit.mbs", string), "\r\n", "\n", context.temp_allocator)
	ir, parsed, message := build_ir_for(source, .VITA)
	defer destroy_parsed(parsed)
	if message != "" {
		testing.expect(t, false, message)
		return
	}
	sky := [3]f64{0.9, 0.5, 0.2}
	ground := [3]f64{0.1, 0.3, 0.6}
	identity := [16]f32{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}
	frame := make([dynamic]f32, context.temp_allocator)
	append(&frame, ..identity[:])
	append(&frame, ..identity[:])
	render := make([dynamic]f32, context.temp_allocator)
	append(&render, ..identity[:])
	append(&render, 1, 1, 1, 1, 0, 0, 1, 1, 0, 8, 0) // tint, uv_rectangle, alpha_cutoff, shininess, specular_strength
	lights := make([]f32, 4 + 5 * 32 + 12, context.temp_allocator)
	copy(lights[0:3], []f32{f32(sky.x), f32(sky.y), f32(sky.z)})
	copy(lights[4 + 5 * 32:], []f32{f32(decode(ground.x)), f32(decode(ground.y)), f32(decode(ground.z)), 0, 0, 1, 0, 1, 0, 1, 1, 0})
	worst, worst_target: f64
	for normal in ([?][3]f64{{0, 1, 0}, {0, -1, 0}, {0, 0, 1}, {0.70710678, 0.70710678, 0}, {0, 0.5, 0.8660254}}) {
		interp := Interp{ir = ir, uniforms = make(map[string][]f32, context.temp_allocator)}
		interp.uniforms["frame"] = frame[:]
		interp.uniforms["render"] = render[:]
		interp.uniforms["lights"] = lights
		for uniform in ir.uniforms {
			name := uniform.name
			testing.expectf(t, len(interp.uniforms[name]) == flat_size(ir, uniform.type), "%s is %d floats, the shader's %d", name, len(interp.uniforms[name]), flat_size(ir, uniform.type))
		}
		input := []f32{0, 0, -3, 0, 0, 1, 1, 1, 1, f32(normal.x), f32(normal.y), f32(normal.z)}
		varying := interp_call(&interp, ir.vertex_main, [][]f32{input})
		up := normal.y * 0.5 + 0.5
		for lane in 0 ..< 3 {
			want := encode(decode(ground[lane]) + (decode(sky[lane]) - decode(ground[lane])) * up)
			pc := encode_srgb(decode_srgb(ground[lane]) + (decode_srgb(sky[lane]) - decode_srgb(ground[lane])) * up)
			worst = max(worst, abs(f64(varying[6 + lane]) - want)) // Varying: position (4), uv (2), color (4), view (3)
			worst_target = max(worst_target, abs(want - pc))
		}
	}
	testing.expectf(t, worst < 1e-4, "the Vita's per-vertex hemisphere is %v from its model", worst)
	fmt.printfln("Vita per-vertex hemisphere: worst %.2e (interpreter) from the f64 model; the model %.2f/255 from PC's", worst, worst_target * 255)
}

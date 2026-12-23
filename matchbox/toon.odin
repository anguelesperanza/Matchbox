package matchbox

/*
	Toon materials
	==============
	How a model part looks drawn with a toon shader: one colour where the light reaches it, another where it does not, and an
	edge between the two in place of a slow fade. The settings are MToon's, the material VRoid Studio and other VRM
	characters are made with, and a `.vrm` brings its own (vrm_nri.odin).

	The shader is a file a game loads, as the PSX one is (matchbox/optional/shaders/mtoon.mbs), so a game without it draws a VRM
	character with the ordinary light and carries nothing:

		toon := mb.load_shader("mtoon")
		mb.set_shader(toon)
		mb.render_model(character, animator, transform)
		mb.set_shader({})

	The settings differ from part to part and render_model draws every part in one call, so it gives them to the shader itself,
	rather than leaving a game to draw a character part by part. Any shader that declares the same uniforms gets them (set_toon_values)
*/

Toon_Material :: struct {
	shade_color:[3]f32, // the surface's colour out of the light, times shade_texture: sRGB, as every colour. Takes the place of the part's own colour, not multiplied with it
	shade_texture:Texture, // read through the part's uvs and sampler; zero is white. VRoid gives the part's own texture again
	shift:f32, // -1 to 1: moves the edge off the line where the surface turns from the light, up to lit all over (1) or shaded all over (-1). VRoid's faces have 0.71, so nothing falls across them
	toony:f32, // 0 to 1: how hard the edge is, 1 a clean line
	evenness:f32, // 0 to 1: how little the ambient cares which way the surface faces. A hemisphere's two colours would round off a flat look
}

/*
	render_model's, before each part is queued: what the shader now set needs to know of the part's toon material. A shader asks for it by
	declaring `toon_shade_color`, `toon_shading` and the texture `shade_texture`, as mtoon.mbs does; one that does not is left
	alone, so this costs an ordinary draw a nil check. The values stay set after the model, so a mesh drawn with render_mesh and the same shader
	has the last part's unless the game sets its own
*/
@(private)
set_toon_values :: proc(part:Model_Part, tint:[4]f32) {
	when NRI_TARGET {
		shader := mbi.shader_state.current
		data := (^Shader_Data)(shader.data)
		if data == nil || data.reads_toon == false do return
		toon, has_toon := part.toon.?
		if has_toon == false {
			toon = mbi.model_settings.default_toon
			toon.shade_color *= part.color.rgb
			toon.shade_texture = part.texture
		}
		shade := calculate_linear_color({toon.shade_color.r, toon.shade_color.g, toon.shade_color.b, 1}) * calculate_linear_color(tint)
		set_shader_value("toon_shade_color", shade.rgb, shader)
		set_shader_value("toon_shading", [3]f32{toon.shift, toon.toony, toon.evenness}, shader)
		set_shader_texture("shade_texture", toon.shade_texture, shader)
	}
}

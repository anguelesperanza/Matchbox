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
	rim:Toon_Rim,
	outline:Toon_Outline,
}

/*Light added over the two colours, which looks the same from wherever it is seen: a glow along the edges, and a painted-on sheen*/
Toon_Rim :: struct {
	color:[3]f32, // the edge's, sRGB; black for none
	power:f32, // how close to the edge it keeps: 1 spreads over the whole thing, VRoid's 100 is a thin line
	lift:f32, // widens it from the edge inwards: what is within this of side-on has all of it
	lighting:f32, // 0 to 1: how far the scene's lights dim and colour it, the sheen too. At 0 it shines in the dark
	matcap_color:[3]f32, // times matcap_texture, sRGB; black for none
	matcap_texture:Texture, // a picture of a lit ball, read by which way the surface faces the eye. VRoid gives a black one
}

/*A line round the part: its mesh drawn again a little bigger and inside out, so it costs a second draw. None on a part that is see-through, which the inside would show through*/
Toon_Outline :: struct {
	mode:Toon_Outline_Mode,
	width:f32, // world units, or for SCREEN a share of the picture's height
	width_texture:Texture, // times the width where it is, read through the part's uvs: black for no line. Zero is white. VRoid keeps the line off the eyes and mouth with it
	color:[3]f32, // sRGB
	lighting:f32, // 0 to 1: how far it takes the lit colour of the surface it goes round, 0 for `color` alone
}

Toon_Outline_Mode :: enum {
	NONE,
	WORLD, // as wide as the world has it, so thinner further off
	SCREEN, // as wide however far off it is
}

/*
	render_model's, before each part is queued: what the shader now set needs to know of the part's toon material. A shader asks for it by
	declaring `toon_shade_color`, and then has to declare the rest of mtoon.mbs's uniforms and textures too; one that does not is left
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
		rim, matcap := toon.rim.color, toon.rim.matcap_color
		set_shader_value("toon_rim_color", calculate_linear_color({rim.r, rim.g, rim.b, 1}).rgb, shader)
		set_shader_value("toon_rim", [3]f32{toon.rim.power, toon.rim.lift, toon.rim.lighting}, shader)
		set_shader_value("toon_matcap_color", calculate_linear_color({matcap.r, matcap.g, matcap.b, 1}).rgb, shader)
		set_shader_texture("matcap_texture", toon.rim.matcap_texture, shader)
		set_shader_value("toon_outline", [3]f32{0, 0, 0}, shader)
		set_shader_texture("outline_texture", {}, shader)
	}
}

/*
	render_model's, after each part: its outline, when it has one and the shader now set draws them. `mesh` and the joints are what the part was
	drawn with. The shader is the part's own, told by `toon_outline` to push the vertices out along their normals and paint them
	`toon_outline_color`; with the front faces skipped only the far side of that shell is left, which shows past the part's edge
	and nowhere else. The value goes back to none, or a mesh the game draws next would be a shell too
*/
@(private)
queue_toon_outline :: proc(part:Model_Part, mesh:Mesh, model:matrix[4, 4]f32, tint:[4]f32, blend:Blend_Mode, joint_offset:int = 0, joint_count:int = 0, fade:f32 = 0) {
	when NRI_TARGET {
		shader := mbi.shader_state.current
		data := (^Shader_Data)(shader.data)
		if data == nil || data.reads_toon == false || (mbi.draw_state.blend.? or_else blend) != .NONE do return
		// With no depth test, as in a screen pass, the shell would be painted over the part rather than behind it
		if (mbi.draw_state.depth.? or_else (.DISABLED if mbi.screen_pass else .OPAQUE)) == .DISABLED do return
		toon, has_toon := part.toon.?
		if has_toon == false do toon = mbi.model_settings.default_toon
		outline := toon.outline
		if outline.mode == .NONE || outline.width <= 0 do return

		color := calculate_linear_color({outline.color.r, outline.color.g, outline.color.b, 1}) * calculate_linear_color(tint)
		set_shader_value("toon_outline", [3]f32{outline.width, 1 if outline.mode == .SCREEN else 0, outline.lighting}, shader)
		set_shader_value("toon_outline_color", color.rgb, shader)
		set_shader_texture("outline_texture", outline.width_texture, shader)
		item := queue_render(mesh, model, tint, blend, .FRONT, part.texture, {0, 0, 1, 1}, part.alpha_cutoff, part.material, joint_offset, joint_count, part_color = part.color, normal_texture = part.normal_texture, normal_scale = part.normal_scale, fade = fade)
		item.is_outline = true
		set_shader_value("toon_outline", [3]f32{0, 0, 0}, shader)
	}
}

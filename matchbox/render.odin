package matchbox

/*
	Render
	======
	The render queue, shared by every target. render_mesh, render_sprite and the shapes
	only record a Render_Item between camera_start and camera_end; each backend's
	camera_end sorts and draws them. Recording is the same everywhere, so it is written once.
*/

import "core:math/linalg"
import "core:slice"

/*
	How a draw's colour meets what is already there. Everything but NONE is see-through: queued after the solid things and drawn
	farthest first. PC blends in linear light, as the frame is stored; the handhelds have NONE and ALPHA only for now
*/
Blend_Mode :: enum {
	NONE, // replaces what is there
	ALPHA, // mixed by the colour's alpha
	ADDITIVE, // the colour times its alpha, added: glows, fire, light that only brightens
	MULTIPLY, // multiplies what is there, alpha unused: shade and tint. A cut-out sprite still drops its clear pixels
	PREMULTIPLIED, // the colour already times its alpha, added over what is there times one minus the alpha; fade a tint as {a, a, a, a}
}

/*How the stored stencil value is compared with Stencil_Settings.reference: LESS draws where the reference is less than the stored value*/
Stencil_Compare :: enum {
	ALWAYS,
	NEVER,
	EQUAL,
	NOT_EQUAL,
	LESS,
	LESS_EQUAL,
	GREATER,
	GREATER_EQUAL,
}

/*What a draw does to the stored stencil value where it passes both the stencil and the depth test*/
Stencil_Operation :: enum {
	KEEP,
	REPLACE, // writes the reference
	ZERO,
	INCREMENT, // up by one, stopping at 255
	DECREMENT, // down by one, stopping at 0
	INVERT,
}

/*
	set_stencil's: a mask, outline or portal is one draw writing the reference and others tested against it. The zero value is off.
	The stencil is cleared to 0 with the depth, when the frame or a render target begins. PC only; a render target made with
	no_depth has no stencil, and draws into it ignore this
*/
Stencil_Settings :: struct {
	compare:Stencil_Compare,
	operation:Stencil_Operation,
	reference:u8,
	hide_color:bool, // writes the stencil alone and leaves the colour as it was, for an invisible mask
}

/*What the set_ procs below chose, recorded on every item queued while it holds (render.odin's queue_render)*/
Draw_State :: struct {
	blend:Maybe(Blend_Mode), // set_blend_mode's; nil lets each draw choose its own
	depth:Maybe(Depth_Mode), // set_depth_mode's; nil leaves it to camera_end
	stencil:Stencil_Settings, // set_stencil's
}

/*How a draw uses the depth buffer. camera_end picks it: OPAQUE and TRANSPARENT in a world pass,
DISABLED in a screen pass, where what is drawn last lands on top*/
Depth_Mode :: enum {
	OPAQUE, // tested and written
	TRANSPARENT, // tested, not written, so things behind still show through
	DISABLED,
}

Cull_Mode :: enum {
	BACK, // Skips triangles not facing the camera
	NONE, // Draws all triangles of a sprite and two-sided quads
	FRONT, // Skips triangles facing the camera: a shell drawn round a thing as its outline (toon.odin), a room seen from outside
}

Render_Item :: struct {
	mesh:Mesh,
	model:matrix[4,4]f32,
	tint:[4]f32,
	cull:Cull_Mode,
	depth:f32,
	texture:Texture,
	uv_rectangle:[4]f32,
	alpha_cutoff:f32,
	material:Material, // how a lit mesh takes a highlight and what it gives off; an unlit one ignores it
	emissive_texture:Texture, // times material.emissive; zero for none, which glows in the colour alone
	normal_texture:Texture, // leans a per-pixel lit mesh's normal; zero for none (PC)
	normal_scale:f32, // how far normal_texture leans it
	fade:f32, // how much of it a screen-door stipple leaves out, 0 none and 1 all (render_model's `fade`); PC only. The shadow map keeps it whole, and ambient occlusion leaves a faded item out
	shader:Shader, // set_shader's, as it was when this was queued; the zero value is the built-in
	joint_offset:int, // a skinned mesh's palette: where its joints start in mbi.skin_state.rows (skin.odin), in joints
	joint_count:int, // 0 for a skinned mesh drawn in its bind pose (the identity), and for everything that is not skinned
	blend:Blend_Mode, // what it was queued with; a screen pass draws its items in one order and needs it per item
	sequence:int, // the order it was queued in, which breaks ties in a screen pass
	clip:Clip_Rectangle, // the pixels it is clipped to when `clipped` (clip.odin); a screen pass only
	clipped:bool,
	casts_shadow:bool, // set_shadow_casting's, as it was when this was queued (light.odin); PC draws it into the shadow map
	is_outline:bool, // a toon part's outline (toon.odin): the depth-only passes leave it out, since the part itself is in them
	shadow_group:int, // set_shadow_group's, as it was when this was queued: a light whose skip_shadow_group it is leaves it out of its tiles
	depth_mode:Maybe(Depth_Mode), // set_depth_mode's, as it was when this was queued; nil leaves it to camera_end
	stencil:Stencil_Settings, // set_stencil's, as it was when this was queued
	instance_offset:int, // render_mesh_instanced's copies on PC: where they start in mbi.instances (instancing_nri.odin)
	instance_count:int, // 0 for an item that is one copy, which is every item on the handhelds
	shader_textures:int, // set_shader_texture's textures as they were when this was queued (PC): 1 + where they are in mbi.shader_texture_sets, 0 for none
	shader_values:int, // set_shader_value's uniforms as they were when this was queued (PC): 1 + their snapshot in mbi.shader_values, 0 for none
}

/*What the last frame drew, from get_render_statistics: for finding out what a scene costs, not for game logic*/
Render_Statistics :: struct {
	draw_calls:int, // draws handed to the GPU for the game's own things; a shadow map's and ambient occlusion's are left out
	items:int, // sprites, shapes, glyphs, tiles, mesh parts and instanced copies queued: what draw_calls would be without batching
	depth_draw_calls:int, // draws the shadow atlas's tiles and ambient occlusion's depth took (PC; 0 on the handhelds, which draw neither)
}

/*The numbers being counted for this frame and the last frame's, which get_render_statistics answers. Lives in `mbi.render_statistics`*/
@(private)
Render_Statistics_State :: struct {
	last:Render_Statistics,
	current:Render_Statistics,
	draw_count_at_start:int, // mbi.draw_count when this frame began: every target counts its draws there already
}

/*
	What the last frame drew: its draw calls, and the items they drew. Each item would be a draw of its own without batching, so the
	two side by side say how well a scene batches. Zero until the first render_end
*/
get_render_statistics :: proc() -> Render_Statistics {
	return mbi.render_statistics.last
}

/*Each target's render_end: the frame's numbers become the last frame's*/
@(private)
finish_render_statistics :: proc() {
	state := &mbi.render_statistics
	state.current.draw_calls = mbi.draw_count - state.draw_count_at_start
	state.last = state.current
	state.current = {}
	state.draw_count_at_start = mbi.draw_count
}

/*
	Makes everything queued from now on blend as `mode`, whatever it would have chosen (a shape's alpha, a sprite's mode, render_mesh's
	`blend`), until it is called again; nil hands the choice back. The handhelds take NONE and ALPHA only
*/
set_blend_mode :: proc(mode:Maybe(Blend_Mode)) {
	when !NRI_TARGET {
		if forced, is_forced := mode.?; is_forced && forced > .ALPHA do panic("Blend modes past ALPHA are PC only for now")
	}
	mbi.draw_state.blend = mode
}

/*
	Makes everything queued from now on use the depth buffer as `mode` says (draw through walls with .DISABLED, or test without writing
	with .TRANSPARENT), until it is called again; nil hands it back to camera_end, which tests and writes solid things and only tests
	see-through ones. PC only for now
*/
set_depth_mode :: proc(mode:Maybe(Depth_Mode)) {
	when !NRI_TARGET {
		if mode != nil do panic("set_depth_mode is PC only for now")
	}
	mbi.draw_state.depth = mode
}

/*Makes everything queued from now on test and write the stencil as `settings` says, until it is called again; the zero value turns it off. PC only for now*/
set_stencil :: proc(settings:Stencil_Settings) {
	when !NRI_TARGET {
		if settings != {} do panic("set_stencil is PC only for now")
	}
	mbi.draw_state.stencil = settings
}

/*Queues a mesh to be drawn at camera_end. `model` places it in the world.
Use blend = .ALPHA for see-through things; Matchbox draws them after the opaque ones, farthest first*/
render_mesh :: proc(
	mesh:Mesh,
	model:matrix[4, 4]f32 = linalg.MATRIX4F32_IDENTITY,
	tint:[4]f32 = {1, 1, 1, 1},
	blend:Blend_Mode = .NONE,
	cull:Cull_Mode = .BACK,
	texture:Texture = {},
	uv_rectangle:[4]f32 = {0, 0, 1, 1}, // the part of the texture the mesh's 0..1 uvs cover: left, top, right, bottom
	material:Material = mbi.model_settings.default_material, // a lit mesh's highlight and glow: pass a model part's to draw it as render_model does
	emissive_texture:Texture = {}, // where on the mesh `material.emissive` glows, read through the same uvs; zero glows everywhere
	normal_texture:Texture = {}, // a lit mesh's normal map, made `linear`, read through the same uvs (glTF's convention: green is up the picture); PC only for now, per pixel only
	normal_scale:f32 = 1, // how far normal_texture leans the normal: 0 not at all, 1 as the texture says
) {
	queue_render(mesh, model, tint, blend, cull, texture, uv_rectangle, 0, material, emissive_texture = emissive_texture, normal_texture = normal_texture, normal_scale = normal_scale)
}

/*
	Records one draw. Shared by render_mesh, render_sprite and the shapes. `material` is a model part's; the
	default is what a part without one gets, so a lit mesh drawn with render_mesh shines like a default model part
	rather than not at all. Sprites and shapes aren't lit and leave it
*/
@(private)
queue_render :: proc(mesh:Mesh, model:matrix[4,4]f32, tint:[4]f32, blend:Blend_Mode, cull:Cull_Mode, texture:Texture, uv_rectangle:[4]f32, alpha_cutoff:f32, material:Material = mbi.model_settings.default_material, joint_offset:int = 0, joint_count:int = 0, shader:Shader = mbi.shader_state.current, part_color:[4]f32 = {1, 1, 1, 1}, emissive_texture:Texture = {}, normal_texture:Texture = {}, normal_scale:f32 = 1, fade:f32 = 0) -> ^Render_Item {
	ensure(mbi.camera_active == true, "Drawing must happen between camera_start and camera_end")
	blend := blend
	if forced, is_forced := mbi.draw_state.blend.?; is_forced do blend = forced
	when !NRI_TARGET {
		ensure(blend <= .ALPHA, "Blend modes past ALPHA are PC only for now")
		if normal_texture.texture != nil do warn_target_gap(.NORMAL_MAP, "Normal maps are PC only for now: the mesh is lit by its own normals")
		if fade > 0 do warn_target_gap(.FADE, "Fading a model is PC only for now: it is drawn whole")
	}

	// Decoded apart and then multiplied, since decoding a product of two sRGB colours is not the product of their decodes
	combined_tint := calculate_queued_tint(tint, blend) * calculate_queued_tint(part_color, .NONE)

	item := Render_Item{mesh = mesh, model = model, tint = combined_tint, cull = cull, texture = texture, uv_rectangle = uv_rectangle, alpha_cutoff = alpha_cutoff, material = material, emissive_texture = emissive_texture, normal_texture = normal_texture, normal_scale = normal_scale, fade = fade, joint_offset = joint_offset, joint_count = joint_count, shader = shader}
	item.blend = blend
	item.sequence = mbi.queued_items
	mbi.queued_items += 1
	item.clip = mbi.clip.current
	item.clipped = mbi.clip.active
	item.casts_shadow = mbi.lighting.casting
	item.shadow_group = mbi.lighting.shadow_group
	item.depth_mode = mbi.draw_state.depth
	item.stencil = mbi.draw_state.stencil
	when NRI_TARGET {
		item.shader_textures = record_shader_textures(shader)
		item.shader_values = record_shader_values(shader)
	}

	// A screen pass paints see-through and solid items in one order, so both need a depth; a world pass only sorts the see-through
	if blend != .NONE || mbi.screen_pass {
		// Where the model's origin is in view space. The camera looks down -Z,
		// so things in front of it have a negative z; flip it so bigger = farther
		// Only z is needed: the view's third row times the model's origin (its last column), written out rather than
		// as `mbi.view * model * origin`, whose two multiplies were 19 library calls an item on the handhelds (camera.odin)
		item.depth = -(mbi.view[2, 0] * model[0, 3] + mbi.view[2, 1] * model[1, 3] + mbi.view[2, 2] * model[2, 3] + mbi.view[2, 3] * model[3, 3])
	}

	mbi.render_statistics.current.items += 1
	list := &mbi.opaque_items if blend == .NONE else &mbi.transparent_items
	append(list, item)
	return &list[len(list) - 1]
}

/*A colour as the GPU multiplies it in: decoded to linear light on PC, which blends in linear, and as it is on the handhelds*/
@(private)
calculate_queued_tint :: proc(tint:[4]f32, blend:Blend_Mode) -> [4]f32 {
	when NRI_TARGET {
		// A premultiplied colour's red, green and blue are already times its alpha: decoded as they stand, {a, a, a, a} would
		// darken twice. Divided out, decoded, and multiplied back, so the fade stays linear in alpha
		if blend == .PREMULTIPLIED && tint.a > 0 {
			unmultiplied := calculate_linear_color({tint.r / tint.a, tint.g / tint.a, tint.b / tint.a, tint.a})
			return {unmultiplied.r * tint.a, unmultiplied.g * tint.a, unmultiplied.b * tint.a, tint.a}
		}
		return calculate_linear_color(tint)
	} else {
		return tint
	}
}

/*
	Puts the queue in the order camera_end draws it. Shared so every target draws the same
	scene the same way; only the key the opaque items are grouped by is the backend's
	(calculate_render_item_sort_key), because it is made of GPU objects.

	Opaque items are grouped by texture, then mesh, so the same objects are bound back to back.
	The sort is stable, so equal items keep the order they were submitted in. A screen pass
	skips it: with depth off, submission order is the paint order.
	Transparent items go farthest first, so nearer ones blend over farther ones. (A screen pass does not draw the two
	lists one after the other either: PC's camera_end puts them back into one, see order_screen_pass_items)
*/
@(private)
sort_render_queue :: proc() {
	if mbi.screen_pass == false {
		slice.stable_sort_by(mbi.opaque_items[:], proc(a, b:Render_Item) -> bool {
			// The shader first: a pipeline switch costs more than a texture switch
			if a.shader.data != b.shader.data do return uintptr(a.shader.data) < uintptr(b.shader.data)
			key_a := calculate_render_item_sort_key(a)
			key_b := calculate_render_item_sort_key(b)
			if key_a[0] != key_b[0] do return key_a[0] < key_b[0]
			return key_a[1] < key_b[1]
		})
	}

	slice.stable_sort_by(mbi.transparent_items[:], proc(a, b:Render_Item) -> bool {
		return a.depth > b.depth
	})
}

/*
	The items of a screen pass in the order they are painted: farthest first (z is the layer), and items at the same depth in
	the order they were queued, whether they are solid or see-through. Without this a solid panel queued after a see-through dim
	was painted before it, so the dim covered the panel. Returns a new list in the temp allocator
*/
@(private)
order_screen_pass_items :: proc(opaque, transparent:[]Render_Item) -> []Render_Item {
	ordered := make([]Render_Item, len(opaque) + len(transparent), context.temp_allocator)
	copy(ordered, opaque)
	copy(ordered[len(opaque):], transparent)
	slice.stable_sort_by(ordered, proc(a, b:Render_Item) -> bool {
		if a.depth != b.depth do return a.depth > b.depth
		return a.sequence < b.sequence
	})
	return ordered
}

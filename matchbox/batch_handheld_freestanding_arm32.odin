#+build freestanding arm32

package matchbox

/*Sprite batching on the 3DS and Vita: each run of neighbouring quads that draw alike becomes one draw, as a draw per glyph overflowed citro3d's command buffer at about ten lines of text*/

import "core:log"
import "core:math/linalg"

/*This frame's memory for batched lines and sprites, and the warnings it has logged. Lives in `mbi.quad_batch`*/
@(private)
Quad_Batch :: struct {
	memory:Frame_Memory, // the backend's: GPU memory handed out a frame at a time (render_<target>.odin)
	warned_full:bool, // frame_quad_limit has logged its one warning for sprites
	warned_commands:bool, // the 3DS's command buffer reserve has logged its one warning (render_3ds_freestanding_arm32.odin)
}

/*Fixed values the handhelds' batching works with, in each backend's BACKEND_DEFAULTS*/
@(private)
Quad_Batch_Settings :: struct {
	frame_quad_limit:int, // the quads one frame can batch, lines and sprites together; past it sprites go one draw each
}

/*Replaces each run of two or more sprite-mesh items that draw alike with one item; items whose clip is empty, which draw nothing, are dropped*/
@(private)
batch_sprite_items :: proc(items:^[dynamic]Render_Item) {
	kept := 0
	index := 0
	for index < len(items) {
		first := &items[index]
		if is_clip_empty(first^) {
			index += 1
			continue
		}
		end := index + 1
		count := 1
		// 16-bit indices: a run past 16384 quads goes on in the next item
		if is_sprite_batchable(first^) {
			for end < len(items) && count < 65536 / 4 {
				if is_clip_empty(items[end]) {
					end += 1
				} else if is_same_sprite_draw(first^, items[end]) {
					end += 1
					count += 1
				} else {
					break
				}
			}
		}

		if count >= 2 {
			if batched, ok := build_sprite_batch(items[index:end], count); ok {
				items[kept] = batched
				kept += 1
				index = end
				continue
			}
			if !mbi.quad_batch.warned_full do log.warnf("Sprites past this frame's %d batched quads are drawn one at a time (quad_batch_settings.frame_quad_limit)", mbi.quad_batch_settings.frame_quad_limit)
			mbi.quad_batch.warned_full = true
		}
		for item in items[index:end] {
			if is_clip_empty(item) do continue
			items[kept] = item
			kept += 1
		}
		index = end
	}
	resize(items, kept)
}

/*A quad on the sprite mesh through the built-in shader: a game shader may read the model or tint in ways the CPU cannot repeat*/
@(private = "file")
is_sprite_batchable :: proc(item:Render_Item) -> bool {
	return item.mesh.vertices != nil && item.mesh.vertices == mbi.sprite_mesh.vertices && item.shader.data == nil && item.joint_count == 0
}

/*Whether `item` can join `first`'s run: everything the draw sets besides the per-item values the batch bakes into its corners*/
@(private = "file")
is_same_sprite_draw :: proc(first, item:Render_Item) -> bool {
	if !is_sprite_batchable(item) do return false
	if item.texture.texture != first.texture.texture || item.blend != first.blend || item.cull != first.cull || item.alpha_cutoff != first.alpha_cutoff do return false
	return item.clipped == first.clipped && (!item.clipped || item.clip == first.clip)
}

/*The run's quads, placed by each item's model, coloured by its tint and mapped to its uv rectangle, as one item in this frame's memory; not ok when the memory is full*/
@(private = "file")
build_sprite_batch :: proc(run:[]Render_Item, count:int) -> (batched:Render_Item, ok:bool) {
	vertices := make([]Vertex, 4 * count, context.temp_allocator)
	indices := make([]u16, 6 * count, context.temp_allocator)
	written := 0
	for &item in run {
		if is_clip_empty(item) do continue
		if written == 0 do batched = item
		// The corners of create_quad_geometry's quad (+-0.5, white) written out: the handhelds' floats are soft, and a full matrix a corner cost more than the draws it saved
		half_x := [3]f32{item.model[0, 0], item.model[1, 0], item.model[2, 0]} * 0.5
		half_y := [3]f32{item.model[0, 1], item.model[1, 1], item.model[2, 1]} * 0.5
		centre := [3]f32{item.model[0, 3], item.model[1, 3], item.model[2, 3]}
		uv := calculate_render_uv_rectangle(item)
		quad := vertices[4 * written:][:4]
		quad[0] = {position = centre - half_x - half_y, uv = {uv[0], uv[3]}, color = item.tint} // bottom left
		quad[1] = {position = centre + half_x - half_y, uv = {uv[2], uv[3]}, color = item.tint} // bottom right
		quad[2] = {position = centre + half_x + half_y, uv = {uv[2], uv[1]}, color = item.tint} // top right
		quad[3] = {position = centre - half_x + half_y, uv = {uv[0], uv[1]}, color = item.tint} // top left
		base := u16(4 * written)
		copy(indices[6 * written:], []u16{base, base + 1, base + 2, base, base + 2, base + 3})
		written += 1
	}

	batched.mesh = upload_frame_geometry(vertices, indices) or_return
	batched.model = linalg.MATRIX4F32_IDENTITY
	batched.tint = {1, 1, 1, 1}
	batched.uv_rectangle = {0, 0, 1, 1}
	return batched, true
}

/*render_mesh_instanced's work on the handhelds: a queued item a copy, which batch_sprite_items leaves alone, so a draw a copy for now*/
@(private)
queue_render_instances :: proc(mesh:Mesh, models:[]matrix[4, 4]f32, tints:[][4]f32, tint:[4]f32, blend:Blend_Mode, cull:Cull_Mode, texture:Texture, uv_rectangle:[4]f32, alpha_cutoff:f32, material:Material, part_color:[4]f32, emissive_texture:Texture, normal_texture:Texture, normal_scale:f32) {
	for model, index in models {
		copy_tint := tint * tints[index] if tints != nil else tint
		queue_render(mesh, model, copy_tint, blend, cull, texture, uv_rectangle, alpha_cutoff, material, part_color = part_color, emissive_texture = emissive_texture, normal_texture = normal_texture, normal_scale = normal_scale)
	}
}

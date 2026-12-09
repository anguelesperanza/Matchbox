#+build windows

package matchbox

/*
	Draw batching (PC)
	==================
	camera_end paints its items in order, and each run of neighbours that would draw alike (the same mesh, texture, shader,
	blend, depth, stencil, cull, clip and cutoff) becomes one instanced draw: a tilemap's tiles, a line of text's glyphs, a
	field of sprites. Only neighbours merge, so nothing is painted in another order than it was before: a screen pass stays
	in queue order and see-through things stay farthest first; the opaque sort already puts a texture's draws together.

	Instancing rather than writing each quad's corners out on the CPU, as the handhelds do (batch_handheld_freestanding_arm32.odin):
	PC has instanced forms of the built-in shaders for render_mesh_instanced anyway, a copy is 96 bytes where four written
	corners and six indices are 156, any mesh batches rather than only the quad, and the vertex stage multiplies the same
	matrix by the same corner as the unbatched draw, so a batched sprite covers exactly the pixels it did alone.
*/

/*Fixed values batching works with, in mbi.batch_settings*/
@(private)
Batch_Settings :: struct {
	enabled:bool, // off draws every item on its own, as before batching: what the tests compare batched frames with
}

/*
	camera_end's draws: `items` in order, each run of alike neighbours as one draw. `default_depth` is the pass's, for items
	set_depth_mode left alone; `screen` is a screen pass, whose items carry their clip rectangles
*/
@(private)
render_queued_items :: proc(items:[]Render_Item, default_depth:Depth_Mode, screen:bool) {
	target_pixels := get_draw_size()
	was_clipped := false
	previous:Clip_Rectangle
	index := 0
	for index < len(items) {
		first := items[index]
		// The scissor only changes when the clip does, so a list of rows under one clip sets it once
		if screen && (first.clipped != was_clipped || (first.clipped && first.clip != previous)) {
			set_scissor(first.clip, first.clipped, target_pixels)
			was_clipped = first.clipped
			previous = first.clip
		}
		set_render_state(first.depth_mode.? or_else default_depth, first.blend, first.cull, first.stencil)

		end := index + 1
		if pipeline := get_batch_pipeline(first); pipeline != nil {
			for end < len(items) && is_same_batch_draw(first, items[end], pipeline, default_depth, screen) do end += 1
		}
		if end - index > 1 {
			render_batched_items(items[index:end])
		} else {
			render_item(first)
		}
		index = end
	}
}

/*The instanced shader a run starting at `item` would be drawn with; nil when the item is drawn on its own whatever follows it*/
@(private = "file")
get_batch_pipeline :: proc(item:Render_Item) -> ^Render_Pipeline {
	if !mbi.batch_settings.enabled || item.instance_count > 0 || item.joint_count > 0 || item.mesh.skinned do return nil
	pipeline, custom := choose_render_pipeline(item)
	// A game shader may read the render block's model or tint in ways no copy stream can stand in for
	if custom != nil do return nil
	return get_instanced_pipeline(pipeline)
}

/*Whether `item` draws exactly as `first` does but for its model, tint and uv rectangle, which each copy carries*/
@(private = "file")
is_same_batch_draw :: proc(first, item:Render_Item, pipeline:^Render_Pipeline, default_depth:Depth_Mode, screen:bool) -> bool {
	if item.mesh != first.mesh || item.instance_count > 0 || item.joint_count > 0 do return false
	if item.texture.gpu_view != first.texture.gpu_view || item.texture.filter != first.texture.filter || item.texture.wrap != first.texture.wrap do return false
	if item.emissive_texture.gpu_view != first.emissive_texture.gpu_view do return false
	// Only game shaders have textures of their own, and get_batch_pipeline already keeps those apart; this holds if that changes
	if item.shader_textures != first.shader_textures do return false
	if item.alpha_cutoff != first.alpha_cutoff || item.blend != first.blend || item.cull != first.cull || item.stencil != first.stencil do return false
	if (item.depth_mode.? or_else default_depth) != (first.depth_mode.? or_else default_depth) do return false
	// The render block is written once a run, so the material it carries has to be the run's
	a, b := item.material, first.material
	if a.shininess != b.shininess || a.specular_strength != b.specular_strength || a.emissive != b.emissive do return false
	if screen && (item.clipped != first.clipped || (item.clipped && item.clip != first.clip)) do return false
	return get_batch_pipeline(item) == pipeline
}

/*One draw for a run: each item's model, tint and uv rectangle into the frame's upload memory, then the first item drawn that many times*/
@(private = "file")
render_batched_items :: proc(run:[]Render_Item) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	allocation := allocate_gpu_instance_upload(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload, u64(len(run) * size_of(Render_Instance)))
	copies := ([^]Render_Instance)(allocation.memory)[:len(run)]
	for item, index in run do copies[index] = calculate_render_instance(item.model, item.tint, item.uv_rectangle)
	render_gpu_item(run[0], instances = {buffer = allocation.buffer, offset = allocation.offset, count = u32(len(run))})
}

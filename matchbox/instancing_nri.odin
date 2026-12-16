#+build windows, linux:android

package matchbox

/*
	Instancing (PC)
	===============
	Many copies of one mesh in one draw. render_mesh_instanced queues one item whose copies wait in mbi.instances; camera_end
	writes them all into the frame's upload memory once, and every pass that draws the item (the camera's, the shadow map's,
	ambient occlusion's) binds them there as a second vertex stream. The built-in shaders each have an instanced form that
	reads a copy's model, tint and uv rectangle from that stream instead of the render block (shaders/mesh*_instanced.mbs);
	batch_nri.odin draws runs of alike items through the same forms.
*/

import "core:mem"

/*One copy in an instanced draw, as the instanced shaders read it: the model matrix's columns, the tint (linear) and the uv rectangle*/
@(private)
Render_Instance :: struct {
	model_x:[4]f32,
	model_y:[4]f32,
	model_z:[4]f32,
	model_w:[4]f32,
	tint:[4]f32,
	uv_rectangle:[4]f32,
}

#assert(size_of(Render_Instance) == 96)

@(private)
calculate_render_instance :: proc(model:matrix[4, 4]f32, tint:[4]f32, uv_rectangle:[4]f32) -> Render_Instance {
	return {
		model_x = {model[0, 0], model[1, 0], model[2, 0], model[3, 0]},
		model_y = {model[0, 1], model[1, 1], model[2, 1], model[3, 1]},
		model_z = {model[0, 2], model[1, 2], model[2, 2], model[3, 2]},
		model_w = {model[0, 3], model[1, 3], model[2, 3], model[3, 3]},
		tint = tint,
		uv_rectangle = uv_rectangle,
	}
}

/*The instanced form of a built-in shader; nil for one with none (the skinned ones, and a game's)*/
@(private)
get_instanced_pipeline :: proc(pipeline:^Render_Pipeline) -> ^Render_Pipeline {
	if pipeline == &mbi.pipeline || pipeline == &mbi.instanced_pipeline do return &mbi.instanced_pipeline
	if pipeline == &mbi.lit_pipeline || pipeline == &mbi.lit_instanced_pipeline do return &mbi.lit_instanced_pipeline
	if pipeline == &mbi.vertex_lit_pipeline || pipeline == &mbi.vertex_lit_instanced_pipeline do return &mbi.vertex_lit_instanced_pipeline
	return nil
}

/*
	render_mesh_instanced's work on PC: one item, drawn by one instanced draw. Its model is the first copy's, which is what a
	see-through item is sorted by; the copies keep the order they were given in
*/
@(private)
queue_render_instances :: proc(mesh:Mesh, models:[]matrix[4, 4]f32, tints:[][4]f32, tint:[4]f32, blend:Blend_Mode, cull:Cull_Mode, texture:Texture, uv_rectangle:[4]f32, alpha_cutoff:f32, material:Material, part_color:[4]f32, emissive_texture:Texture, normal_texture:Texture, normal_scale:f32) {
	if len(models) == 0 do return
	item := queue_render(mesh, models[0], tint, blend, cull, texture, uv_rectangle, alpha_cutoff, material, part_color = part_color, emissive_texture = emissive_texture, normal_texture = normal_texture, normal_scale = normal_scale)
	item.instance_offset = len(mbi.instances)
	item.instance_count = len(models)
	mbi.render_statistics.current.items += len(models) - 1
	for model, index in models {
		// Each copy's own tint decoded on its own and multiplied in, as queue_render does a part's colour
		copy_tint := item.tint
		if tints != nil do copy_tint *= calculate_queued_tint(tints[index], item.blend)
		append(&mbi.instances, calculate_render_instance(model, copy_tint, uv_rectangle))
	}
}

/*camera_end, before anything is drawn: every queued copy into the frame's upload memory at once, for each pass to bind*/
@(private)
upload_queued_instances :: proc() {
	gpu := &mbi.gpu
	gpu.draw.queued_instances = {}
	if len(mbi.instances) == 0 || !gpu.recording.active do return
	size := len(mbi.instances) * size_of(Render_Instance)
	allocation := allocate_gpu_instance_upload(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload, u64(size))
	mem.copy(allocation.memory, raw_data(mbi.instances), size)
	gpu.draw.queued_instances = {buffer = allocation.buffer, offset = allocation.offset}
}

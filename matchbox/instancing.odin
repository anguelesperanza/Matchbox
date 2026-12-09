package matchbox

/*
	Instanced drawing
	=================
	Many copies of one mesh or model in one call. PC draws each mesh's copies in one draw (instancing_windows.odin); the
	handhelds queue them one at a time for now, which draws the same picture at a draw a copy.
*/

/*
	Queues `models.len` copies of `mesh`, one at each model matrix, lit and shadowed as render_mesh draws one: a forest, a
	crowd of crates, a field of grass in one draw on PC rather than one a copy. `tints`, when given, has one colour a copy,
	multiplied with `tint`. The rest is render_mesh's and the same for every copy. A see-through draw is sorted as one thing,
	by the first copy, and its copies are painted in the order given. Nothing is culled: as with render_mesh, a copy off
	screen costs its vertices. A skinned mesh is not instanced; a set_shader game shader is not applied to the copies, which the
	built-in shader draws
*/
render_mesh_instanced :: proc(
	mesh:Mesh,
	models:[]matrix[4, 4]f32,
	tints:[][4]f32 = nil,
	tint:[4]f32 = {1, 1, 1, 1},
	blend:Blend_Mode = .NONE,
	cull:Cull_Mode = .BACK,
	texture:Texture = {},
	uv_rectangle:[4]f32 = {0, 0, 1, 1},
	material:Material = mbi.model_settings.default_material,
	emissive_texture:Texture = {},
	normal_texture:Texture = {},
	normal_scale:f32 = 1,
) {
	ensure(!mesh.skinned, "render_mesh_instanced draws no skinned mesh: draw each with render_model and an animator")
	ensure(tints == nil || len(tints) == len(models), "render_mesh_instanced needs one tint a model, or none")
	queue_render_instances(mesh, models, tints, tint, blend, cull, texture, uv_rectangle, 0, material, {1, 1, 1, 1}, emissive_texture, normal_texture, normal_scale)
}

/*
	Queues a copy of `model` at each of `transforms`, as render_model(model, transform) does one: each part's copies are one
	draw on PC. `tints` and `tint` as render_mesh_instanced has them; a part goes see-through as render_model's do, by its own
	colour and `tint`, not by `tints`. A skinned part shows its bind pose, as render_model without an animator does, and is
	drawn a copy at a time
*/
render_model_instanced :: proc(model:Model, transforms:[]Transform, tints:[][4]f32 = nil, tint:[4]f32 = {1, 1, 1, 1}) {
	ensure(tints == nil || len(tints) == len(transforms), "render_model_instanced needs one tint a transform, or none")
	if len(transforms) == 0 do return
	models := make([]matrix[4, 4]f32, len(transforms), context.temp_allocator)
	for transform, index in transforms do models[index] = calculate_transform_matrix(transform)
	for part in model.parts {
		blend := part.blend
		if blend == .NONE && part.color.a * tint.a < 1 do blend = .ALPHA // a part set to another mode keeps it
		if part.mesh.skinned {
			for model_matrix, index in models {
				copy_tint := tint * tints[index] if tints != nil else tint
				queue_render(part.mesh, model_matrix, copy_tint, blend, part.cull, part.texture, {0, 0, 1, 1}, part.alpha_cutoff, part.material, part_color = part.color, emissive_texture = part.emissive_texture, normal_texture = part.normal_texture, normal_scale = part.normal_scale)
			}
			continue
		}
		queue_render_instances(part.mesh, models, tints, tint, blend, part.cull, part.texture, {0, 0, 1, 1}, part.alpha_cutoff, part.material, part.color, part.emissive_texture, part.normal_texture, part.normal_scale)
	}
}

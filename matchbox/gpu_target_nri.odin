#+build windows, linux:android

package matchbox

/*
	GPU passes and render targets (PC, through NRI)
	===============================================
	N5 of docs/nri_port_plan.md. D3D11 drew into whatever OMSetRenderTargets last named and could switch at any time;
	NRI draws between CmdBeginRendering and CmdEndRendering, and a pipeline is made for one set of attachment formats.
	So what is being drawn into is a Gpu_Pass, kept in mbi.gpu.draw.pass: the frame target, a render target, or the
	shadow map. Switching ends one pass and begins the next; the pipeline key reads the formats and the sample count
	from the pass, so a draw into an MSAA target and one into the frame get the pipelines each needs.

	**Where a texture's layout is between passes.** D3D11 tracked it; here each texture keeps one layout outside its
	pass, so every barrier knows its `before` without a record of what happened last:
	- a render target's colour is SHADER_RESOURCE (it is a Texture a draw may sample), COLOR_ATTACHMENT only while drawn into
	- its multisampled texture and its depth stay attachments, the MSAA one leaving only to be resolved
	- the shadow map is SHADER_RESOURCE, DEPTH_STENCIL_ATTACHMENT only during its pass, and so is the depth of a target
	  made with depth_texture, which a game shader samples as `Render_Target.depth`
	- the frame target is an attachment for the whole frame, as in N2
	A new texture is put in its resting layout as it is made, by UploadData with no data, which records only the barrier.

	**Reading pixels back** splits the frame when one is being recorded, as read_gpu_frame_pixels did in N4: the
	commands so far are submitted with the copy at their end and waited for, and recording carries on in a fresh
	command buffer with the pass reopened over what it had. Between frames the GPU is made idle and the next frame's
	command buffer is lent, since that frame resets it before use anyway.
*/

import "core:strings"

import nri "nri"

// What a pass draws into. The views are nil for what it lacks: no colour (the shadow map), or no depth (a no_depth target)
@(private)
Gpu_Pass :: struct {
	color: Gpu_Attachment,
	depth: Gpu_Attachment,
	size: [2]u32,
	color_format: nri.Format, // UNKNOWN with no colour; the pipeline then has no fragment stage
	depth_format: nri.Format, // UNKNOWN with no depth; the pipeline then tests none
	samples: u32,
	open: bool, // between CmdBeginRendering and CmdEndRendering
}

// A read-back buffer a copy was recorded into, waiting for the commands to run
@(private = "file")
Gpu_Readback :: struct {
	buffer: ^nri.Buffer,
	row_pitch: u32,
	size: [2]u32,
	pixel_bytes: u32, // 4 for RGBA8, 8 for RGBA16F
}

/*The state of a texture a shader samples*/
@(private)
get_gpu_sampled_state :: proc() -> nri.AccessLayoutStage {
	return {access = {.SHADER_RESOURCE}, layout = .SHADER_RESOURCE, stages = {.VERTEX_SHADER, .FRAGMENT_SHADER}}
}

@(private)
get_gpu_color_attachment_state :: proc() -> nri.AccessLayoutStage {
	return {access = nri.ACCESSBITS_COLOR_ATTACHMENT, layout = .COLOR_ATTACHMENT, stages = {.COLOR_ATTACHMENT}}
}

@(private)
get_gpu_depth_attachment_state :: proc() -> nri.AccessLayoutStage {
	return {access = nri.ACCESSBITS_DEPTH_STENCIL_ATTACHMENT, layout = .DEPTH_STENCIL_ATTACHMENT, stages = {.DEPTH_STENCIL_ATTACHMENT}}
}

@(private)
record_gpu_texture_barrier :: proc(texture: ^nri.Texture, before, after: nri.AccessLayoutStage) {
	barrier := nri.TextureBarrierDesc{texture = texture, before = before, after = after}
	mbi.gpu.core.CmdBarrier(mbi.gpu.recording.command_buffer, &{textures = &barrier, textureNum = 1})
}

/*
	Starts drawing into `pass`, with its whole area as the viewport and scissor. `clear` is a linear colour to clear the
	colour to, depth going to the far plane with it; nil keeps both, for drawing on after another pass
*/
@(private)
begin_gpu_pass :: proc(pass: Gpu_Pass, clear: Maybe([4]f32)) {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	load := nri.LoadOp.LOAD
	value: [4]f32
	if color, is_clear := clear.?; is_clear {
		load, value = .CLEAR, color
	} else {
		// The last pass into these attachments wrote them; its writes land before this one's (Vulkan does not order two
		// rendering passes on its own)
		barriers: [2]nri.TextureBarrierDesc
		count: u32
		if pass.color.view != nil {
			barriers[count] = {texture = pass.color.texture, before = get_gpu_color_attachment_state(), after = get_gpu_color_attachment_state()}
			count += 1
		}
		if pass.depth.view != nil {
			barriers[count] = {texture = pass.depth.texture, before = get_gpu_depth_attachment_state(), after = get_gpu_depth_attachment_state()}
			count += 1
		}
		if count > 0 do gpu.core.CmdBarrier(command_buffer, &{textures = &barriers[0], textureNum = count})
	}
	color := nri.AttachmentDesc{descriptor = pass.color.view, loadOp = load, storeOp = .STORE, clearValue = {color = {f = {x = value[0], y = value[1], z = value[2], w = value[3]}}}}
	description := nri.RenderingDesc{}
	if pass.color.view != nil {
		description.colors = &color
		description.colorNum = 1
	}
	if pass.depth.view != nil {
		description.depth = {descriptor = pass.depth.view, loadOp = load, storeOp = .STORE, clearValue = {depthStencil = {depth = 1, stencil = 0}}}
		// The stencil plane is named on its own too, so it is cleared and kept with the depth on every API
		if is_gpu_stencil_format(pass.depth_format) do description.stencil = description.depth
	}
	gpu.core.CmdBeginRendering(command_buffer, &description)
	viewport := nri.Viewport{width = f32(pass.size[0]), height = f32(pass.size[1]), depthMax = 1}
	gpu.core.CmdSetViewports(command_buffer, &viewport, 1)
	scissor := nri.Rect{width = nri.Dim_t(pass.size[0]), height = nri.Dim_t(pass.size[1])}
	gpu.core.CmdSetScissors(command_buffer, &scissor, 1)
	gpu.draw.pass = pass
	gpu.draw.pass.open = true
}

@(private)
end_gpu_pass :: proc() {
	gpu := &mbi.gpu
	if !gpu.draw.pass.open do return
	gpu.core.CmdEndRendering(gpu.recording.command_buffer)
	gpu.draw.pass.open = false
}

@(private)
get_gpu_frame_pass :: proc() -> Gpu_Pass {
	gpu := &mbi.gpu
	target := &gpu.frame_target
	return {
		color = target.color,
		depth = target.depth,
		size = gpu.swapchain.size,
		color_format = get_frame_format(),
		depth_format = mbi.gpu_settings.depth_stencil_format,
		samples = target.samples,
	}
}

/*clear_background and clear_screen: fills the colour of the pass being drawn. `color` is sRGB and a clear writes linear values*/
@(private)
clear_gpu_pass :: proc(color: [4]f32) {
	gpu := &mbi.gpu
	if !gpu.recording.active || !gpu.draw.pass.open do return
	linear := calculate_linear_color(color)
	clear := nri.ClearAttachmentDesc{value = {color = {f = {x = linear[0], y = linear[1], z = linear[2], w = linear[3]}}}, planes = {.COLOR}}
	gpu.core.CmdClearAttachments(gpu.recording.command_buffer, &clear, 1, nil, 0)
}

/*
	Averages the multisampled `source` into `destination`, which ends RESOLVE_DESTINATION for the caller to move on.
	sRGB formats resolve in linear light, so an edge's average is the right grey (as D3D11's ResolveSubresource)
*/
@(private)
record_gpu_resolve :: proc(destination: ^nri.Texture, destination_before: nri.AccessLayoutStage, source: ^nri.Texture, source_state: nri.AccessLayoutStage) {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	resolving_from := nri.AccessLayoutStage{access = {.RESOLVE_SOURCE}, layout = .RESOLVE_SOURCE, stages = {.RESOLVE}}
	to_resolve := [2]nri.TextureBarrierDesc{
		{texture = source, before = source_state, after = resolving_from},
		{texture = destination, before = destination_before, after = get_gpu_resolve_destination_state()},
	}
	gpu.core.CmdBarrier(command_buffer, &{textures = &to_resolve[0], textureNum = len(to_resolve)})
	gpu.core.CmdResolveTexture(command_buffer, destination, nil, source, nil, .AVERAGE)
	record_gpu_texture_barrier(source, resolving_from, source_state)
}

@(private)
get_gpu_resolve_destination_state :: proc() -> nri.AccessLayoutStage {
	return {access = {.RESOLVE_DESTINATION}, layout = .RESOLVE_DESTINATION, stages = {.RESOLVE}}
}

/*
	The most samples both formats take at or below `wanted`; `depth` may be UNKNOWN for a target without one. 1 always
	works. Asked rather than assumed, as on D3D11: a software device or an old card may stop at 4
*/
@(private)
get_supported_gpu_samples :: proc(color, depth: nri.Format, wanted: i32) -> u32 {
	gpu := &mbi.gpu
	both := gpu.core.GetFormatSupport(gpu.device, color)
	if depth != .UNKNOWN do both &= gpu.core.GetFormatSupport(gpu.device, depth)
	if wanted >= 8 && .MULTISAMPLE_8X in both do return 8
	if wanted >= 4 && .MULTISAMPLE_4X in both do return 4
	if wanted >= 2 && .MULTISAMPLE_2X in both do return 2
	return 1
}

/*
	A texture for a render target or the shadow map, placed by VMA like any other, and put in `resting` (the layout it
	keeps between passes; see the top of the file)
*/
@(private)
create_gpu_attachment_texture :: proc(format: nri.Format, size: [2]u32, samples: u32, usage: nri.TextureUsageBits, resting: nri.AccessLayoutStage, mip_count: i32 = 1) -> (texture: ^nri.Texture) {
	gpu := &mbi.gpu
	description := nri.TextureDesc{
		type = .TEXTURE_2D,
		usage = usage,
		format = format,
		width = nri.Dim_t(size[0]),
		height = nri.Dim_t(size[1]),
		depth = 1,
		mipNum = nri.Dim_t(mip_count),
		layerNum = 1,
		sampleNum = nri.Sample_t(samples),
	}
	ensure(gpu.core.CreatePlacedTexture(gpu.device, nil, u64(nri.MemoryLocation.DEVICE), &description, &texture) == .SUCCESS, "Create render target texture failed")
	planes := nri.PlaneBits{.COLOR}
	if .DEPTH_STENCIL_ATTACHMENT in usage do planes = {.DEPTH, .STENCIL} if is_gpu_stencil_format(format) else {.DEPTH}
	layout := nri.TextureUploadDesc{texture = texture, after = resting, planes = planes}
	ensure(gpu.helper.UploadData(gpu.queue, &layout, 1, nil, 0) == .SUCCESS, "Setting a render target texture's layout failed")
	return
}

@(private)
create_gpu_texture_view :: proc(texture: ^nri.Texture, type: nri.TextureView, format: nri.Format) -> (view: ^nri.Descriptor) {
	description := nri.TextureViewDesc{texture = texture, type = type, format = format}
	ensure(mbi.gpu.core.CreateTextureView(&description, &view) == .SUCCESS, "Create texture view failed")
	return
}

/*
	allocate_render_target's work. RGBA8 sRGB (render_target_nri.odin says why) or RGBA16 float. `texture` is the
	single-sample picture a draw samples; a multisampled target draws into `gpu_msaa` and is resolved into it
*/
@(private)
allocate_gpu_render_target :: proc(target: ^Render_Target, filter: Filter_Mode) {
	// A multisampled depth would need a Texture2DMS in the shader, and D3D12 cannot resolve depth: no stand-in is made for it
	ensure(!target.depth_texture || target.samples <= 1, "A render target with depth_texture cannot be multisampled: leave samples at 0 or 1")
	format := nri.Format.RGBA16_SFLOAT if target.format == .RGBA16F else nri.Format.RGBA8_SRGB
	target.gpu_format = format
	depth_format := mbi.gpu_settings.depth_stencil_format if target.has_depth else nri.Format.UNKNOWN
	samples := get_supported_gpu_samples(format, depth_format, target.samples)
	target.samples = i32(samples)
	size := [2]u32{u32(target.width), u32(target.height)}

	mip_count := calculate_mip_count(target.width, target.height) if target.mipmaps else 1
	color_usage := nri.TextureUsageBits{.SHADER_RESOURCE}
	// The smaller levels are drawn into even when the first is resolved into
	if samples == 1 || mip_count > 1 do color_usage += {.COLOR_ATTACHMENT}
	target.texture.gpu_texture = create_gpu_attachment_texture(format, size, 1, color_usage, get_gpu_sampled_state(), mip_count)
	target.texture.gpu_view = create_gpu_texture_view(target.texture.gpu_texture, .TEXTURE, format) // every level: mipNum 0 is all of them
	target.texture.mip_count = mip_count
	if mip_count > 1 do target.gpu_levels = create_gpu_target_levels(target.texture.gpu_texture, format, target.width, target.height, mip_count)
	drawn_into := target.texture.gpu_texture
	if samples > 1 {
		target.gpu_msaa = create_gpu_attachment_texture(format, size, samples, {.COLOR_ATTACHMENT}, get_gpu_color_attachment_state())
		drawn_into = target.gpu_msaa
		// Resolved into a texture of one level and copied into the first, not resolved there: given no region, D3D12
		// resolves every level the destination has (Close() then fails), and naming one needs a feature WARP lacks
		if mip_count > 1 do target.gpu_resolved = create_gpu_attachment_texture(format, size, 1, {.SHADER_RESOURCE}, get_gpu_copy_source_state())
	}
	target.gpu_color_view = create_gpu_texture_view(drawn_into, .COLOR_ATTACHMENT, format)
	if target.has_depth {
		// The same depth-stencil format as every other target, so set_stencil works here too; the sampled view names the
		// depth plane alone, which is what each API needs to read one plane of the two
		usage := nri.TextureUsageBits{.DEPTH_STENCIL_ATTACHMENT}
		resting := get_gpu_depth_attachment_state()
		if target.depth_texture {
			usage += {.SHADER_RESOURCE}
			resting = get_gpu_sampled_state()
		}
		target.gpu_depth = create_gpu_attachment_texture(depth_format, size, samples, usage, resting)
		target.gpu_depth_view = create_gpu_texture_view(target.gpu_depth, .DEPTH_STENCIL_ATTACHMENT, depth_format)
		if target.depth_texture {
			read := nri.TextureViewDesc{texture = target.gpu_depth, type = .TEXTURE, format = depth_format, planes = {.DEPTH}}
			ensure(mbi.gpu.core.CreateTextureView(&read, &target.depth.gpu_view) == .SUCCESS, "Create depth texture view failed")
			target.depth.gpu_texture = target.gpu_depth
			target.depth.width = target.width
			target.depth.height = target.height
			target.depth.mip_count = 1
		}
	}
	target.texture.filter = filter
}

@(private)
free_gpu_render_target :: proc(target: ^Render_Target) {
	// The depth texture is gpu_depth, retired below; only its sampled view is its own
	for view in ([3]^nri.Descriptor{target.gpu_color_view, target.gpu_depth_view, target.depth.gpu_view}) do if view != nil do retire_gpu_object({object = view})
	for texture in ([3]^nri.Texture{target.gpu_msaa, target.gpu_depth, target.gpu_resolved}) do if texture != nil do retire_gpu_object({object = texture})
	for level in target.gpu_levels {
		retire_gpu_object({object = level.sampled_view})
		retire_gpu_object({object = level.attachment_view})
	}
	delete(target.gpu_levels)
	destroy_gpu_texture(target.texture)
}

@(private)
get_gpu_render_target_pass :: proc(target: ^Render_Target) -> Gpu_Pass {
	drawn_into := target.gpu_msaa if target.gpu_msaa != nil else target.texture.gpu_texture
	return {
		color = {texture = drawn_into, view = target.gpu_color_view},
		depth = {texture = target.gpu_depth, view = target.gpu_depth_view},
		size = {u32(target.width), u32(target.height)},
		color_format = target.gpu_format,
		depth_format = mbi.gpu_settings.depth_stencil_format if target.has_depth else .UNKNOWN,
		samples = u32(target.samples),
	}
}

/*bind_render_target: the frame's pass ends and the target's begins, cleared to `clear_color` unless it is nil*/
@(private)
bind_gpu_render_target :: proc(target: ^Render_Target, clear_color: Maybe([4]f32)) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	end_gpu_pass()
	if target.gpu_msaa == nil do record_gpu_texture_barrier(target.texture.gpu_texture, get_gpu_sampled_state(), get_gpu_color_attachment_state())
	if target.depth_texture do record_gpu_texture_barrier(target.gpu_depth, get_gpu_sampled_state(), get_gpu_depth_attachment_state())
	clear: Maybe([4]f32)
	if color, is_clear := clear_color.?; is_clear do clear = calculate_linear_color(color) // an API colour is sRGB; the sRGB view encodes the clear, a float one keeps it linear like all it draws
	begin_gpu_pass(get_gpu_render_target_pass(target), clear)
}

/*unbind_render_target: the target's picture is resolved if need be and made sampleable, and the frame drawn on*/
@(private)
unbind_gpu_render_target :: proc(target: ^Render_Target) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	end_gpu_pass()
	if target.gpu_resolved != nil {
		record_gpu_resolve(target.gpu_resolved, get_gpu_copy_source_state(), target.gpu_msaa, get_gpu_color_attachment_state())
		record_gpu_resolved_copy(target^)
	} else if target.gpu_msaa != nil {
		record_gpu_resolve(target.texture.gpu_texture, get_gpu_sampled_state(), target.gpu_msaa, get_gpu_color_attachment_state())
		record_gpu_texture_barrier(target.texture.gpu_texture, get_gpu_resolve_destination_state(), get_gpu_sampled_state())
	} else {
		record_gpu_texture_barrier(target.texture.gpu_texture, get_gpu_color_attachment_state(), get_gpu_sampled_state())
	}
	if target.depth_texture do record_gpu_texture_barrier(target.gpu_depth, get_gpu_depth_attachment_state(), get_gpu_sampled_state())
	if len(target.gpu_levels) > 0 do record_gpu_target_levels(target^)
	// Outside a frame there is no frame pass, and before the first frame no frame target either
	if !gpu.recording.target_only do begin_gpu_pass(get_gpu_frame_pass(), nil)
}

@(private)
get_gpu_copy_source_state :: proc() -> nri.AccessLayoutStage {
	return {access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}
}

/*A multisampled target with mipmaps: its resolved picture into the first level, which ends sampleable like the rest*/
@(private = "file")
record_gpu_resolved_copy :: proc(target: Render_Target) {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	copy_into := nri.AccessLayoutStage{access = {.COPY_DESTINATION}, layout = .COPY_DESTINATION, stages = {.COPY}}
	before := [2]nri.TextureBarrierDesc{
		{texture = target.gpu_resolved, before = get_gpu_resolve_destination_state(), after = get_gpu_copy_source_state()},
		{texture = target.texture.gpu_texture, before = get_gpu_sampled_state(), after = copy_into, mipNum = 1},
	}
	gpu.core.CmdBarrier(command_buffer, &{textures = &before[0], textureNum = len(before)})
	first_level := nri.TextureRegionDesc{planes = {.COLOR}} // zero sizes are the whole level
	gpu.core.CmdCopyTexture(command_buffer, target.texture.gpu_texture, &first_level, target.gpu_resolved, &first_level)
	after := nri.TextureBarrierDesc{texture = target.texture.gpu_texture, before = copy_into, after = get_gpu_sampled_state(), mipNum = 1}
	gpu.core.CmdBarrier(command_buffer, &{textures = &after, textureNum = 1})
}

/*One mipmap level of a render target after the first, as the downsample reads and writes it*/
@(private)
Gpu_Target_Level :: struct {
	sampled_view: ^nri.Descriptor, // the level before this one, alone, read to make this one
	attachment_view: ^nri.Descriptor, // this level, drawn into
	size: [2]u32,
}

@(private = "file")
create_gpu_target_levels :: proc(texture: ^nri.Texture, format: nri.Format, width, height, mip_count: i32) -> []Gpu_Target_Level {
	levels := make([]Gpu_Target_Level, mip_count - 1)
	for &level, index in levels {
		mip := nri.Dim_t(index + 1)
		read := nri.TextureViewDesc{texture = texture, type = .TEXTURE, format = format, mipOffset = mip - 1, mipNum = 1}
		ensure(mbi.gpu.core.CreateTextureView(&read, &level.sampled_view) == .SUCCESS, "Create mipmap level view failed")
		write := nri.TextureViewDesc{texture = texture, type = .COLOR_ATTACHMENT, format = format, mipOffset = mip, mipNum = 1}
		ensure(mbi.gpu.core.CreateTextureView(&write, &level.attachment_view) == .SUCCESS, "Create mipmap level view failed")
		size := calculate_mip_size(width, height, i32(mip))
		level.size = {u32(size.x), u32(size.y)}
	}
	return levels
}

/*
	Each level after the first drawn from the one before, one linear sample per pixel (shaders/mipmap.pc.hlsl). Every
	level rests sampleable; each in turn becomes an attachment for its own draw and goes back. Drawn rather than
	computed: D3D11 through NRI has no storage-texture path to the same format, and a draw works on all three APIs
*/
@(private = "file")
record_gpu_target_levels :: proc(target: Render_Target) {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	if gpu.mipmap_program.gpu.vertex_entry == nil do create_gpu_mipmap_program()
	key := Gpu_Pipeline_Key{program = &gpu.mipmap_program, depth = .DISABLED, blend = .NONE, cull = .NONE, color_format = target.gpu_format, depth_format = .UNKNOWN, samples = 1}
	made := get_gpu_pipeline(key)
	for level, index in target.gpu_levels {
		mip := nri.Dim_t(index + 1)
		to_draw := nri.TextureBarrierDesc{texture = target.texture.gpu_texture, before = get_gpu_sampled_state(), after = get_gpu_color_attachment_state(), mipOffset = mip, mipNum = 1}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_draw, textureNum = 1})
		color := nri.AttachmentDesc{descriptor = level.attachment_view, loadOp = .LOAD, storeOp = .STORE} // every pixel is drawn, so what was there does not matter
		gpu.core.CmdBeginRendering(command_buffer, &{colors = &color, colorNum = 1})
		viewport := nri.Viewport{width = f32(level.size[0]), height = f32(level.size[1]), depthMax = 1}
		gpu.core.CmdSetViewports(command_buffer, &viewport, 1)
		scissor := nri.Rect{width = nri.Dim_t(level.size[0]), height = nri.Dim_t(level.size[1])}
		gpu.core.CmdSetScissors(command_buffer, &scissor, 1)
		if made != gpu.draw.bound_pipeline {
			gpu.core.CmdSetPipeline(command_buffer, made)
			gpu.draw.bound_pipeline = made
		}
		pool := get_gpu_texture_set(level.sampled_view, 0, get_gpu_shadow_view())
		gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 0, descriptorSet = gpu.draw.texture_set, bindPoint = .GRAPHICS})
		gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 1, descriptorSet = pool.sampler_sets[.LINEAR][.CLAMP], bindPoint = .GRAPHICS})
		gpu.core.CmdDraw(command_buffer, &{vertexNum = 3, instanceNum = 1})
		gpu.core.CmdEndRendering(command_buffer)
		to_rest := nri.TextureBarrierDesc{texture = target.texture.gpu_texture, before = get_gpu_color_attachment_state(), after = get_gpu_sampled_state(), mipOffset = mip, mipNum = 1}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_rest, textureNum = 1})
	}
}

/*The downsample's program, from the bytecode mbsc compiled from the hand-written mipmap.pc.hlsl*/
@(private = "file")
create_gpu_mipmap_program :: proc() {
	program := &mbi.gpu.mipmap_program
	bytecode := [3][]u8{#load("shaders/mipmap.pc.dxil"), #load("shaders/mipmap.pc.dxbc"), #load("shaders/mipmap.pc.spv")}
	vertex_name, fragment_name, message: string
	program.gpu.vertex, program.gpu.fragment, vertex_name, fragment_name, message = decode_gpu_bytecode(bytecode[get_gpu_bytecode_format() - 1], "fragment_main")
	ensure(message == "", message)
	program.gpu.vertex_entry = strings.clone_to_cstring(vertex_name)
	program.gpu.fragment_entry = strings.clone_to_cstring(fragment_name)
}

/*
	read_render_target_pixels: its resolved picture, read as it rests (SHADER_RESOURCE). An RGBA16F target's linear values
	are clamped and encoded to the sRGB bytes an RGBA8 target would hold, so the answer means the same for both
*/
@(private)
read_gpu_render_target_pixels :: proc(target: Render_Target, allocator := context.allocator) -> []u8 {
	if target.format != .RGBA16F do return read_gpu_render_target_bytes(target, allocator)
	values := read_gpu_render_target_values(target, context.temp_allocator)
	pixels := make([]u8, len(values), allocator)
	for value, index in values {
		// Alpha is coverage, never encoded
		pixels[index] = calculate_linear_to_srgb(value) if index % 4 != 3 else u8(clamp(value, 0, 1) * 255 + 0.5)
	}
	return pixels
}

/*An RGBA16F target's values as they are, above 1 and linear: four f32 a pixel, `width * 4` a row, top row first*/
@(private)
read_gpu_render_target_values :: proc(target: Render_Target, allocator := context.allocator) -> []f32 {
	ensure(target.format == .RGBA16F, "read_gpu_render_target_values reads an RGBA16F target")
	bytes := read_gpu_render_target_bytes(target, context.temp_allocator)
	halves := ([^]f16)(raw_data(bytes))
	values := make([]f32, len(bytes) / 2, allocator)
	for &value, index in values do value = f32(halves[index])
	return values
}

/*The target's picture as the GPU holds it, 4 or 8 bytes a pixel*/
@(private = "file")
read_gpu_render_target_bytes :: proc(target: Render_Target, allocator := context.allocator) -> []u8 {
	state := &mbi.render_target_state
	ensure(!state.is_active || state.active.texture.gpu_texture != target.texture.gpu_texture, "read_render_target_pixels was called on the target being drawn into; call it after render_target_end")
	begin_gpu_readback()
	size := [2]u32{u32(target.width), u32(target.height)}
	readback := record_gpu_texture_readback(target.texture.gpu_texture, get_gpu_sampled_state(), size, 8 if target.format == .RGBA16F else 4)
	finish_gpu_readback()
	return copy_gpu_readback_pixels(readback, false, allocator)
}

/*
	read_window_pixels: the frame so far, as RGBA bytes, `width * 4` a row, top row first. The frame target is
	what the window will show (it is copied into the swapchain as it is), so this is the picture the window gets
*/
@(private)
read_gpu_frame_pixels :: proc(allocator := context.allocator) -> (pixels: []u8, size: [2]i32) {
	gpu := &mbi.gpu
	if !gpu.recording.active || gpu.recording.target_only do return nil, {}
	target := &gpu.frame_target
	begin_gpu_readback()
	source, state := target.color.texture, get_gpu_color_attachment_state()
	if target.samples > 1 {
		record_gpu_resolve(target.resolved.texture, {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, target.color.texture, state)
		source, state = target.resolved.texture, get_gpu_resolve_destination_state()
	}
	readback := record_gpu_texture_readback(source, state, gpu.swapchain.size)
	finish_gpu_readback()
	// A BGRA frame target (get_frame_format) is blue first; a screenshot is red first like every other picture here
	pixels = copy_gpu_readback_pixels(readback, get_frame_format() == .BGRA8_SRGB, allocator)
	return pixels, {i32(readback.size[0]), i32(readback.size[1])}
}

/*Makes a command buffer ready to record a read-back into: the frame's, its pass ended, or a lent one between frames*/
@(private)
begin_gpu_readback :: proc() {
	gpu := &mbi.gpu
	if gpu.recording.active {
		end_gpu_pass()
		return
	}
	// Between frames. Nothing is in flight once the queue is idle, so the next frame's slot can lend its commands
	ensure(gpu.core.QueueWaitIdle(gpu.queue) == .SUCCESS, "QueueWaitIdle failed")
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	ensure(gpu.core.BeginCommandBuffer(frame.command_buffer, nil) == .SUCCESS, "BeginCommandBuffer failed")
	gpu.recording.command_buffer = frame.command_buffer // recording.active stays false: no frame is being drawn
}

/*Runs what was recorded and waits for it. Within a frame, recording then carries on in the same pass, over what it had*/
@(private)
finish_gpu_readback :: proc() {
	gpu := &mbi.gpu
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	command_buffer := gpu.recording.command_buffer
	ensure(gpu.core.EndCommandBuffer(command_buffer) == .SUCCESS, "EndCommandBuffer failed")
	// Nothing here touches the swapchain, so the acquire wait stays on render_end's submit
	if gpu.recording.active do unmap_gpu_upload_memory(&frame.upload)
	submit := nri.QueueSubmitDesc{commandBuffers = &command_buffer, commandBufferNum = 1}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS, "QueueSubmit failed")
	ensure(gpu.core.QueueWaitIdle(gpu.queue) == .SUCCESS, "QueueWaitIdle failed")
	if !gpu.recording.active {
		gpu.recording.command_buffer = nil
		return
	}
	// The GPU is idle, so the command memory can be reused. The frame's upload memory and descriptor sets are kept
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	ensure(gpu.core.BeginCommandBuffer(command_buffer, nil) == .SUCCESS, "BeginCommandBuffer failed")
	resume_gpu_draws()
	begin_gpu_pass(gpu.draw.pass, nil)
}

/*Records a copy of single-sample `texture`, which is in `state` and is put back in it, into a new read-back buffer*/
@(private = "file")
record_gpu_texture_readback :: proc(texture: ^nri.Texture, state: nri.AccessLayoutStage, size: [2]u32, pixel_bytes: u32 = 4) -> (readback: Gpu_Readback) {
	gpu := &mbi.gpu
	copy_from := nri.AccessLayoutStage{access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}
	record_gpu_texture_barrier(texture, state, copy_from)
	alignment := gpu.core.GetDeviceDesc(gpu.device).memoryAlignment.uploadBufferTextureRow
	readback.row_pitch = (size[0] * pixel_bytes + alignment - 1) / alignment * alignment
	readback.size = size
	readback.pixel_bytes = pixel_bytes
	description := nri.BufferDesc{size = u64(readback.row_pitch) * u64(size[1])}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_READBACK), &description, &readback.buffer) == .SUCCESS, "Create read-back buffer failed")
	layout := nri.TextureDataLayoutDesc{rowPitch = readback.row_pitch, slicePitch = readback.row_pitch * size[1]}
	region := nri.TextureRegionDesc{width = nri.Dim_t(size[0]), height = nri.Dim_t(size[1]), depth = 1, planes = {.COLOR}}
	gpu.core.CmdReadbackTextureToBuffer(gpu.recording.command_buffer, readback.buffer, &layout, texture, &region)
	record_gpu_texture_barrier(texture, copy_from, state)
	return
}

/*The read-back's rows without their padding, red first, and the buffer destroyed*/
@(private = "file")
copy_gpu_readback_pixels :: proc(readback: Gpu_Readback, blue_first: bool, allocator := context.allocator) -> (pixels: []u8) {
	gpu := &mbi.gpu
	width, height := int(readback.size[0]), int(readback.size[1])
	row_bytes := width * int(readback.pixel_bytes)
	pixels = make([]u8, row_bytes * height, allocator)
	buffer_size := u64(readback.row_pitch) * u64(height)
	mapped := ([^]u8)(gpu.core.MapBuffer(readback.buffer, 0, buffer_size))
	for row in 0 ..< height do copy(pixels[row * row_bytes:][:row_bytes], mapped[row * int(readback.row_pitch):][:row_bytes])
	gpu.core.UnmapBuffer(readback.buffer)
	gpu.core.DestroyBuffer(readback.buffer)
	if blue_first {
		for index := 0; index < len(pixels); index += 4 do pixels[index], pixels[index + 2] = pixels[index + 2], pixels[index]
	}
	return
}

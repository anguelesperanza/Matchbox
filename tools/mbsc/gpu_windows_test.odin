package mbsc

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
import "vendor:directx/d3d11"
import "vendor:directx/d3d_compiler"

import nri "../../matchbox/nri"

// A small renderer for the tests: it draws one mesh with a pair of HLSL entry points through NRI's D3D12 backend on
// the software device (WARP), so it needs no GPU, and gives back the pixels as floats. It follows the engine's pipeline:
// the same input layout, constant buffers at b0 (frame), b1 (render), b2 (the game's uniforms) and b3 (the lights), a texture at t0
// and a sampler at s0. Blending and depth are off, so the result is exactly what the pixel shader returns.

// What the renderer puts in a pixel the shader never wrote (a `discard`, or outside every triangle). It can't be a
// colour a shader returns, which makes it easy to see in a comparison.
UNWRITTEN :: f32(-1)

Gpu_Texture :: struct {
	width:  u32,
	height: u32,
	rgba:   []u8, // width * height * 4 bytes
	linear: bool, // linear filtering; otherwise nearest
}

Gpu_Job :: struct {
	hlsl:         string,
	vertex_entry: cstring,
	pixel_entry:  cstring,
	width:        u32,
	height:       u32,
	vertices:     []f32, // 9 floats a vertex: position (3), uv (2), color (4), as the engine's Vertex
	indices:      []u16,
	frame:        []f32, // the contents of the b0 buffer
	draw:         []f32, // b1
	game:         []f32, // b2
	lights:       []f32, // b3
	texture:      Maybe(Gpu_Texture),
}

// compile_blob compiles one entry point; the caller releases the blob. `message` is the compiler's complaint.
compile_blob :: proc(source: string, entry: cstring, profile: cstring) -> (code: ^d3d11.IBlob, message: string) {
	errors: ^d3d11.IBlob
	result := d3d_compiler.Compile(
		pSrcData = raw_data(source),
		SrcDataSize = uint(len(source)),
		pSourceName = "gpu_test.hlsl",
		pDefines = nil,
		pInclude = nil,
		pEntrypoint = entry,
		pTarget = profile,
		Flags1 = 0,
		Flags2 = 0,
		ppCode = &code,
		ppErrorMsgs = &errors,
	)
	if errors != nil {
		message = fmt.aprintf("%s", cstring(errors->GetBufferPointer()), allocator = context.temp_allocator)
		errors->Release()
	}
	if result < 0 {
		if message == "" {
			message = fmt.aprintf("the compiler failed with code %x", u32(result), allocator = context.temp_allocator)
		}
		if code != nil {
			code->Release()
			code = nil
		}
	}
	return
}

// padded_constants copies floats into a buffer whose size is a multiple of 16 bytes and at least 16, as
// Direct3D requires of a constant buffer.
@(private = "file")
padded_constants :: proc(values: []f32) -> []f32 {
	count := max((len(values) + 3) / 4 * 4, 4)
	result := make([]f32, count, context.temp_allocator)
	copy(result, values)
	return result
}

@(private = "file")
gpu_render_lock: sync.Mutex

/*
	The one WARP device every render shares, made by the first and kept until the process ends. A device per render took
	the tests from 4 seconds to over 2 minutes: making a D3D12 device on WARP is most of a render's cost
*/
@(private = "file")
Gpu_Test_Device :: struct {
	device: ^nri.Device,
	core: nri.CoreInterface,
	helper: nri.HelperInterface,
	queue: ^nri.Queue,
	messages: Gpu_Messages, // reset by each render
}

@(private = "file")
gpu_test_device: Gpu_Test_Device

@(private = "file")
create_gpu_test_device :: proc() -> (message: string) {
	shared := &gpu_test_device
	adapters: [8]nri.AdapterDesc
	adapter_count := u32(len(adapters))
	if nri.EnumerateAdapters(&adapters[0], &adapter_count, {.D3D12}) != .SUCCESS do return "no D3D12 adapters"
	warp := -1
	for index in 0 ..< int(adapter_count) do if adapters[index].architecture == .SOFTWARE do warp = index
	if warp < 0 do return "no WARP adapter"
	description := nri.DeviceCreationDesc{
		graphicsAPI = {.D3D12},
		adapterDesc = &adapters[warp],
		callbackInterface = {MessageCallback = on_gpu_message, AbortExecution = on_gpu_abort, userArg = &shared.messages},
		enableNRIValidation = true,
	}
	if nri.CreateDevice(&description, &shared.device) != .SUCCESS {
		shared.device = nil
		return "can't create a D3D12 WARP device"
	}
	nri.GetInterface(shared.device, "NriCoreInterface", size_of(shared.core), &shared.core)
	nri.GetInterface(shared.device, "NriHelperInterface", size_of(shared.helper), &shared.helper)
	shared.core.GetQueue(shared.device, .GRAPHICS, 0, &shared.queue)
	return ""
}

// What NRI's messages land in: an error from its validation fails the render rather than stopping the test runner
@(private = "file")
Gpu_Messages :: struct {
	callback_context: runtime.Context,
	error: string,
}

@(private = "file")
on_gpu_message :: proc "c" (level: nri.Message, file: cstring, line: u32, message: cstring, user: rawptr) {
	messages := (^Gpu_Messages)(user)
	context = messages.callback_context
	if level == .ERROR && messages.error == "" do messages.error = strings.clone(string(message), context.temp_allocator)
}

@(private = "file")
on_gpu_abort :: proc "c" (user: rawptr) {}

/*
	gpu_render draws the job and returns width * height * 4 floats (RGBA, row by row, top row first). When it can't,
	`message` says why and `pixels` is empty.

	Through NRI's D3D12 backend on WARP, as the engine draws (docs/nri_port_plan.md, N6), with the HLSL compiled to DXIL
	by dxc as `--emit-bytecode` does. The layout is the engine's: b0..b3 root constant buffers in space 0, the texture
	t0 in space 1 and the sampler s0 in space 2 (hlsl.odin's REGISTER_SPACES). It was D3D11 on WARP with fxc until N6
*/
gpu_render :: proc(job: Gpu_Job) -> (pixels: []f32, message: string) {
	// One render at a time: devices made side by side on WARP crashed the test runner (a segmentation fault in
	// the_scene_settings_do_what_they_say, 2026-12-07), which D3D11's did not
	sync.mutex_lock(&gpu_render_lock)
	defer sync.mutex_unlock(&gpu_render_lock)
	library, library_message := load_dxc()
	if library_message != "" do return nil, library_message
	vertex_code, vertex_message := compile_dxc(library, job.hlsl, "gpu_test.hlsl", {stage = .VERTEX, name = string(job.vertex_entry)}, .DXIL, {})
	if vertex_message != "" do return nil, fmt.tprintf("vertex shader: %s", vertex_message)
	defer delete(vertex_code)
	pixel_code, pixel_message := compile_dxc(library, job.hlsl, "gpu_test.hlsl", {stage = .FRAGMENT, name = string(job.pixel_entry)}, .DXIL, {})
	if pixel_message != "" do return nil, fmt.tprintf("pixel shader: %s", pixel_message)
	defer delete(pixel_code)

	if gpu_test_device.device == nil {
		if device_message := create_gpu_test_device(); device_message != "" do return nil, device_message
	}
	shared := &gpu_test_device
	shared.messages = {callback_context = context}
	messages := &shared.messages
	device, core, helper, queue := shared.device, &shared.core, &shared.helper, shared.queue

	// Buffers: the mesh, and the four blocks one after another at the constant buffer alignment
	alignment := u64(core.GetDeviceDesc(device).memoryAlignment.constantBufferOffset)
	contents := [4][]f32{padded_constants(job.frame), padded_constants(job.draw), padded_constants(job.game), padded_constants(job.lights)}
	offsets: [4]u64
	constants_size: u64
	for values, slot in contents {
		offsets[slot] = constants_size
		constants_size += (u64(len(values) * size_of(f32)) + alignment - 1) / alignment * alignment
	}
	constant_bytes := make([]u8, constants_size, context.temp_allocator)
	for values, slot in contents do mem.copy(&constant_bytes[offsets[slot]], raw_data(values), len(values) * size_of(f32))
	make_buffer :: proc(core: ^nri.CoreInterface, helper: ^nri.HelperInterface, device: ^nri.Device, queue: ^nri.Queue, data: []u8, usage: nri.BufferUsageBits, after: nri.AccessStage) -> (buffer: ^nri.Buffer) {
		description := nri.BufferDesc{size = u64(len(data)), usage = usage}
		if core.CreatePlacedBuffer(device, nil, u64(nri.MemoryLocation.DEVICE), &description, &buffer) != .SUCCESS do return nil
		upload := nri.BufferUploadDesc{data = raw_data(data), buffer = buffer, after = after}
		helper.UploadData(queue, nil, 0, &upload, 1)
		return
	}
	vertex_buffer := make_buffer(core, helper, device, queue, mem.slice_to_bytes(job.vertices), {.VERTEX}, {access = {.VERTEX_BUFFER}, stages = {.VERTEX_SHADER}})
	index_buffer := make_buffer(core, helper, device, queue, mem.slice_to_bytes(job.indices), {.INDEX}, {access = {.INDEX_BUFFER}, stages = {.INDEX_INPUT}})
	constant_buffer := make_buffer(core, helper, device, queue, constant_bytes, {.CONSTANT}, {access = {.CONSTANT_BUFFER}, stages = {.VERTEX_SHADER, .FRAGMENT_SHADER}})
	if vertex_buffer == nil || index_buffer == nil || constant_buffer == nil do return nil, "can't create the buffers"
	defer core.DestroyBuffer(vertex_buffer)
	defer core.DestroyBuffer(index_buffer)
	defer core.DestroyBuffer(constant_buffer)
	// A view per block, at the block's offset: a root descriptor's own offset may not run past its view's size
	constant_views: [4]^nri.Descriptor
	for &view, slot in constant_views {
		view_description := nri.BufferViewDesc{buffer = constant_buffer, type = .CONSTANT_BUFFER, offset = offsets[slot], size = (u64(len(contents[slot]) * size_of(f32)) + alignment - 1) / alignment * alignment} // D3D12 views whole 256-byte steps
		core.CreateBufferView(&view_description, &view)
	}
	defer for view in constant_views do core.DestroyDescriptor(view)

	// The texture, when there is one: white otherwise, so the slot holds something
	white := Gpu_Texture{width = 1, height = 1, rgba = {255, 255, 255, 255}}
	input := job.texture.? or_else white
	texture_description := nri.TextureDesc{type = .TEXTURE_2D, usage = {.SHADER_RESOURCE}, format = .RGBA8_UNORM, width = nri.Dim_t(input.width), height = nri.Dim_t(input.height), depth = 1, mipNum = 1, layerNum = 1, sampleNum = 1}
	texture: ^nri.Texture
	if core.CreatePlacedTexture(device, nil, u64(nri.MemoryLocation.DEVICE), &texture_description, &texture) != .SUCCESS do return nil, fmt.tprintf("can't create the texture: %s", messages.error)
	defer core.DestroyTexture(texture)
	subresource := nri.TextureSubresourceUploadDesc{slices = raw_data(input.rgba), sliceNum = 1, rowPitch = input.width * 4, slicePitch = input.width * 4 * input.height}
	texture_upload := nri.TextureUploadDesc{subresources = &subresource, texture = texture, after = {access = {.SHADER_RESOURCE}, layout = .SHADER_RESOURCE, stages = {.FRAGMENT_SHADER}}, planes = {.COLOR}}
	helper.UploadData(queue, &texture_upload, 1, nil, 0)
	texture_view: ^nri.Descriptor
	core.CreateTextureView(&{texture = texture, type = .TEXTURE, format = .RGBA8_UNORM}, &texture_view)
	defer core.DestroyDescriptor(texture_view)
	filter := nri.Filter.LINEAR if input.linear else .NEAREST
	sampler: ^nri.Descriptor
	core.CreateSampler(device, &{filters = {min = filter, mag = filter, mip = filter}, mipMax = 16, addressModes = {u = .CLAMP_TO_EDGE, v = .CLAMP_TO_EDGE, w = .CLAMP_TO_EDGE}}, &sampler)
	defer core.DestroyDescriptor(sampler)

	// The target: 32-bit floats, so nothing is rounded
	target_description := nri.TextureDesc{type = .TEXTURE_2D, usage = {.COLOR_ATTACHMENT}, format = .RGBA32_SFLOAT, width = nri.Dim_t(job.width), height = nri.Dim_t(job.height), depth = 1, mipNum = 1, layerNum = 1, sampleNum = 1}
	target: ^nri.Texture
	if core.CreatePlacedTexture(device, nil, u64(nri.MemoryLocation.DEVICE), &target_description, &target) != .SUCCESS do return nil, "can't create the render target"
	defer core.DestroyTexture(target)
	target_view: ^nri.Descriptor
	core.CreateTextureView(&{texture = target, type = .COLOR_ATTACHMENT, format = .RGBA32_SFLOAT}, &target_view)
	defer core.DestroyDescriptor(target_view)

	// The layout and the pipeline
	stages := nri.StageBits{.VERTEX_SHADER, .FRAGMENT_SHADER}
	root_descriptors: [4]nri.RootDescriptorDesc
	for &root, slot in root_descriptors do root = {registerIndex = u32(slot), descriptorType = .CONSTANT_BUFFER, shaderStages = stages}
	// Eight of each, as the engine's: a lit shader declares the shadow map at t7 / s7 even when it reads none
	texture_range := nri.DescriptorRangeDesc{descriptorNum = 8, descriptorType = .TEXTURE, shaderStages = stages}
	sampler_range := nri.DescriptorRangeDesc{descriptorNum = 8, descriptorType = .SAMPLER, shaderStages = stages}
	sets := [2]nri.DescriptorSetDesc{{registerSpace = 1, ranges = &texture_range, rangeNum = 1}, {registerSpace = 2, ranges = &sampler_range, rangeNum = 1}}
	layout_description := nri.PipelineLayoutDesc{rootDescriptors = &root_descriptors[0], rootDescriptorNum = len(root_descriptors), descriptorSets = &sets[0], descriptorSetNum = len(sets), shaderStages = stages}
	layout: ^nri.PipelineLayout
	if core.CreatePipelineLayout(device, &layout_description, &layout) != .SUCCESS do return nil, "can't create the pipeline layout"
	defer core.DestroyPipelineLayout(layout)
	// The engine's vertex: position, texcoord, color
	attributes := [3]nri.VertexAttributeDesc{
		{d3d = {semanticName = "position"}, vk = {location = 0}, offset = 0, format = .RGB32_SFLOAT},
		{d3d = {semanticName = "texcoord"}, vk = {location = 1}, offset = 12, format = .RG32_SFLOAT},
		{d3d = {semanticName = "color"}, vk = {location = 2}, offset = 20, format = .RGBA32_SFLOAT},
	}
	stream := nri.VertexStreamDesc{stride = 9 * size_of(f32), stepRate = .PER_VERTEX}
	vertex_input := nri.VertexInputDesc{attributes = &attributes[0], attributeNum = len(attributes), streams = &stream, streamNum = 1}
	color := nri.ColorAttachmentDesc{format = .RGBA32_SFLOAT, colorWriteMask = nri.COLORWRITEBITS_RGBA}
	multisample := nri.MultisampleDesc{sampleMask = max(u32), sampleNum = 1}
	shaders := [2]nri.ShaderDesc{
		{stage = {.VERTEX_SHADER}, bytecode = raw_data(vertex_code), size = u64(len(vertex_code)), entryPointName = job.vertex_entry},
		{stage = {.FRAGMENT_SHADER}, bytecode = raw_data(pixel_code), size = u64(len(pixel_code)), entryPointName = job.pixel_entry},
	}
	pipeline_description := nri.GraphicsPipelineDesc{
		pipelineLayout = layout,
		vertexInput = &vertex_input,
		inputAssembly = {topology = .TRIANGLE_LIST},
		rasterization = {fillMode = .SOLID, cullMode = .NONE},
		multisample = &multisample,
		outputMerger = {colors = &color, colorNum = 1},
		shaders = &shaders[0],
		shaderNum = len(shaders),
	}
	pipeline: ^nri.Pipeline
	if core.CreateGraphicsPipeline(device, &pipeline_description, &pipeline) != .SUCCESS do return nil, fmt.tprintf("can't create the pipeline: %s", messages.error)
	defer core.DestroyPipeline(pipeline)

	pool: ^nri.DescriptorPool
	pool_description := nri.DescriptorPoolDesc{descriptorSetMaxNum = 2, textureMaxNum = 8, samplerMaxNum = 8}
	core.CreateDescriptorPool(device, &pool_description, &pool)
	defer core.DestroyDescriptorPool(pool)
	descriptor_sets: [2]^nri.DescriptorSet
	core.AllocateDescriptorSets(pool, layout, 0, &descriptor_sets[0], 1, 0)
	core.AllocateDescriptorSets(pool, layout, 1, &descriptor_sets[1], 1, 0)
	texture_views := [8]^nri.Descriptor{0 ..< 8 = texture_view}
	samplers := [8]^nri.Descriptor{0 ..< 8 = sampler}
	updates := [2]nri.UpdateDescriptorRangeDesc{
		{descriptorSet = descriptor_sets[0], rangeIndex = 0, descriptors = &texture_views[0], descriptorNum = 8},
		{descriptorSet = descriptor_sets[1], rangeIndex = 0, descriptors = &samplers[0], descriptorNum = 8},
	}
	core.UpdateDescriptorRanges(&updates[0], len(updates))

	// Read-back buffer, rows padded as the device wants
	row_alignment := core.GetDeviceDesc(device).memoryAlignment.uploadBufferTextureRow
	row_pitch := (job.width * 16 + row_alignment - 1) / row_alignment * row_alignment
	readback_description := nri.BufferDesc{size = u64(row_pitch) * u64(job.height)}
	readback: ^nri.Buffer
	if core.CreatePlacedBuffer(device, nil, u64(nri.MemoryLocation.HOST_READBACK), &readback_description, &readback) != .SUCCESS do return nil, "can't create the read-back buffer"
	defer core.DestroyBuffer(readback)

	// Record, submit, wait
	allocator: ^nri.CommandAllocator
	command_buffer: ^nri.CommandBuffer
	core.CreateCommandAllocator(queue, &allocator)
	defer core.DestroyCommandAllocator(allocator)
	core.CreateCommandBuffer(allocator, &command_buffer)
	defer core.DestroyCommandBuffer(command_buffer)
	core.BeginCommandBuffer(command_buffer, nil)
	to_draw := nri.TextureBarrierDesc{texture = target, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = nri.ACCESSBITS_COLOR_ATTACHMENT, layout = .COLOR_ATTACHMENT, stages = {.COLOR_ATTACHMENT}}}
	core.CmdBarrier(command_buffer, &{textures = &to_draw, textureNum = 1})
	attachment := nri.AttachmentDesc{descriptor = target_view, loadOp = .CLEAR, storeOp = .STORE, clearValue = {color = {f = {x = UNWRITTEN, y = UNWRITTEN, z = UNWRITTEN, w = UNWRITTEN}}}}
	core.CmdBeginRendering(command_buffer, &{colors = &attachment, colorNum = 1})
	viewport := nri.Viewport{width = f32(job.width), height = f32(job.height), depthMax = 1}
	core.CmdSetViewports(command_buffer, &viewport, 1)
	scissor := nri.Rect{width = nri.Dim_t(job.width), height = nri.Dim_t(job.height)}
	core.CmdSetScissors(command_buffer, &scissor, 1)
	core.CmdSetDescriptorPool(command_buffer, pool)
	core.CmdSetPipelineLayout(command_buffer, .GRAPHICS, layout)
	core.CmdSetPipeline(command_buffer, pipeline)
	for slot in 0 ..< 4 {
		core.CmdSetRootDescriptor(command_buffer, &{rootDescriptorIndex = u32(slot), descriptor = constant_views[slot], bindPoint = .GRAPHICS})
	}
	core.CmdSetDescriptorSet(command_buffer, &{setIndex = 0, descriptorSet = descriptor_sets[0], bindPoint = .GRAPHICS})
	core.CmdSetDescriptorSet(command_buffer, &{setIndex = 1, descriptorSet = descriptor_sets[1], bindPoint = .GRAPHICS})
	vertex_binding := nri.VertexBufferDesc{buffer = vertex_buffer, stride = 9 * size_of(f32)}
	core.CmdSetVertexBuffers(command_buffer, 0, &vertex_binding, 1)
	core.CmdSetIndexBuffer(command_buffer, index_buffer, 0, .UINT16)
	core.CmdDrawIndexed(command_buffer, &{indexNum = u32(len(job.indices)), instanceNum = 1})
	core.CmdEndRendering(command_buffer)
	to_copy := nri.TextureBarrierDesc{texture = target, before = to_draw.after, after = {access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}}
	core.CmdBarrier(command_buffer, &{textures = &to_copy, textureNum = 1})
	data_layout := nri.TextureDataLayoutDesc{rowPitch = row_pitch, slicePitch = row_pitch * job.height}
	region := nri.TextureRegionDesc{width = nri.Dim_t(job.width), height = nri.Dim_t(job.height), depth = 1, planes = {.COLOR}}
	core.CmdReadbackTextureToBuffer(command_buffer, readback, &data_layout, target, &region)
	core.EndCommandBuffer(command_buffer)
	submit := nri.QueueSubmitDesc{commandBuffers = &command_buffer, commandBufferNum = 1}
	core.QueueSubmit(queue, &submit)
	core.QueueWaitIdle(queue)
	if messages.error != "" do return nil, fmt.tprintf("NRI: %s", messages.error)

	pixels = make([]f32, int(job.width * job.height * 4), context.temp_allocator)
	mapped := ([^]u8)(core.MapBuffer(readback, 0, readback_description.size))
	for row in 0 ..< int(job.height) {
		source := ([^]f32)(&mapped[row * int(row_pitch)])
		copy(pixels[row * int(job.width) * 4:(row + 1) * int(job.width) * 4], source[:int(job.width) * 4])
	}
	core.UnmapBuffer(readback)
	return pixels, ""
}

// pixel_at is the RGBA of the pixel at column x, row y.
pixel_at :: proc(pixels: []f32, width: u32, x, y: int) -> [4]f32 {
	start := (y * int(width) + x) * 4
	return {pixels[start], pixels[start + 1], pixels[start + 2], pixels[start + 3]}
}

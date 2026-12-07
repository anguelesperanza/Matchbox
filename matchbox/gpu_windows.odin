#+build windows

package matchbox

/*
	GPU (PC, through NRI)
	=====================
	The PC's drawing moving from D3D11 to NRI (docs/nri_port_plan.md). Built only with `-define:MATCHBOX_NRI=true` while the
	port is under way; without it the PC draws through D3D11 as before. N2 has the device, the swapchain and the frame loop:
	a frame can be cleared and presented, nothing drawn yet.

	One frame, as render_start and render_end see it:
	- wait until the GPU has finished the frame that last used this frame's command buffer (two are in flight)
	- take the next swapchain texture, begin recording, and begin drawing into the frame target, cleared
	- clear_background clears it again inside the pass, as a draw would land there
	- at the end, resolve the frame target when it is multisampled, copy it into the swapchain texture, submit, present

	**Why a frame target, not the swapchain** (decision 5). The engine draws into a texture of its own, `RGBA8_SRGB`, at
	the window's size: the swapchain NRI hands out is `UNORM` on every backend (checked in N0), and D3D12 and Vulkan
	swapchains cannot be multisampled. Drawing into an sRGB texture keeps what the D3D11 path does today (linear blending,
	an sRGB rounding after every draw), so the look and the pixel tests' numbers stay the same; and MSAA becomes one more
	texture rather than a second path. The last step is a copy rather than a shader pass: the frame target matches the
	swapchain's size and channel order, and sRGB and UNORM of one layout copy as bytes, which is exactly the encoded
	picture the swapchain should show. A shader pass comes when there is something for it to do (a tonemap for HDR, or
	a frame target at another size).
*/

import "base:runtime"
import "core:log"
import win "core:sys/windows"

import nri "nri"

// Fixed array bounds, so constants. NRI asks for the number of textures and the driver may raise it (the test phone
// raised 3 to 4); eight is more than any driver has been seen to give
MAX_GPU_FRAMES :: 2
MAX_SWAPCHAIN_TEXTURES :: 8

// Everything NRI needs, under mbi.gpu
Gpu_State :: struct {
	api: nri.GraphicsAPIEnum, // the backend init got (D3D12, D3D11 when D3D12 would not start, Vulkan when asked for)
	device: ^nri.Device,
	core: nri.CoreInterface,
	swapchain_interface: nri.SwapChainInterface,
	helper: nri.HelperInterface,
	queue: ^nri.Queue,
	swapchain: Gpu_Swapchain,
	frame_target: Gpu_Frame_Target,
	frames: [MAX_GPU_FRAMES]Gpu_Frame,
	frame_fence: ^nri.Fence, // signalled with frame_index + 1 when a frame's commands are done
	frame_index: u64, // frames submitted so far
	recording: Gpu_Recording, // the frame between render_start and render_end; zero while none is
	retired: [dynamic]Gpu_Retired_Object, // destroyed by the game, waiting for the GPU to finish with them
	samplers: [Filter_Mode]^nri.Descriptor,
	white_texture: Texture, // the 1x1 white a draw with no texture samples
	constant_buffer_alignment: u32, // where a constant buffer may start in upload memory
	draw: Gpu_Draw_State, // pipelines, the layout and what the next draw binds (gpu_draw_windows.odin)
	callback_context: runtime.Context, // init's context, with the game's logger, for NRI's messages
}

Gpu_Frame :: struct {
	command_allocator: ^nri.CommandAllocator,
	command_buffer: ^nri.CommandBuffer,
	upload: Gpu_Upload_Memory, // this frame's constants (gpu_resource_windows.odin)
	descriptor_pools: [dynamic]Gpu_Descriptor_Pool, // this frame's texture and sampler sets (gpu_draw_windows.odin)
}

Gpu_Swapchain :: struct {
	handle: ^nri.SwapChain,
	format: nri.Format,
	size: [2]u32,
	textures: [MAX_SWAPCHAIN_TEXTURES]Gpu_Swapchain_Texture,
	texture_count: u32,
}

Gpu_Swapchain_Texture :: struct {
	texture: ^nri.Texture,
	acquire_semaphore: ^nri.Fence, // signalled when this slot's acquire is done; indexed by frame, not by texture
	release_semaphore: ^nri.Fence, // signalled when the copy into this texture is done, which present waits on
}

// The picture the engine draws into, at the window's size (see the top of the file)
Gpu_Frame_Target :: struct {
	samples: u32, // 1, or the window_samples count
	color: Gpu_Attachment, // multisampled when samples > 1
	resolved: Gpu_Attachment, // the single-sample picture a multisampled `color` is averaged into; empty when samples is 1
	depth: Gpu_Attachment,
	memory: [4]^nri.Memory, // what AllocateAndBindMemory gave the three textures
	memory_count: u32,
}

Gpu_Attachment :: struct {
	texture: ^nri.Texture,
	view: ^nri.Descriptor, // the colour or depth attachment view; nil for `resolved`, which is only copied from
}

Gpu_Recording :: struct {
	active: bool,
	command_buffer: ^nri.CommandBuffer,
	swapchain_texture: u32,
	acquire_semaphore: ^nri.Fence,
}

// Settings the PC's GPU code works with, in mbi.gpu_settings
Gpu_Settings :: struct {
	frame_format: nri.Format, // the frame target's format when the swapchain is RGBA; BGRA8_SRGB when it is BGRA
	depth_format: nri.Format,
	swapchain_texture_count: u8, // asked for; the driver may give more
	// Where Vulkan finds HLSL's registers: binding = register + shift, for s, t, b and u. mbsc compiles the SPIR-V with
	// the same numbers and writes them in every .pc.spv (tools/mbsc/bytecode.odin), so the two must change together
	vulkan_binding_offsets: nri.VKBindingOffsets,
	upload_chunk_size: u64, // the least a frame's upload memory grows by (gpu_resource_windows.odin)
	texture_sets_per_pool: u32, // texture descriptor sets one descriptor pool holds; a frame that needs more adds a pool
}

/*
	Makes the device, its queue and everything a frame needs, then the swapchain on `mbi.window`. Tries D3D12, then D3D11
	(decision 1), or only the API set_graphics_api forced, and logs which it got
*/
@(private)
create_gpu :: proc() {
	gpu := &mbi.gpu
	gpu.callback_context = context

	if forced, is_forced := mbi.graphics_api.?; is_forced {
		apis := [Graphics_Api]nri.GraphicsAPIEnum{.D3D12 = .D3D12, .D3D11 = .D3D11, .VULKAN = .VK}
		ensure(create_gpu_device(apis[forced]), "The graphics API set_graphics_api asked for would not start; the warning before this says why")
	} else {
		if !create_gpu_device(.D3D12) do create_gpu_device(.D3D11)
		ensure(gpu.device != nil, "No graphics API would start: tried D3D12, then D3D11")
	}
	create_gpu_queue_and_frames()

	mbi.window_samples = 1
	size := get_client_size()
	create_gpu_swapchain(size)
	create_frame_target(size, 1)
}

/*
	Everything after the device that does not need a window: interfaces, queue, the frames in flight, and the resources
	every draw shares (samplers, the white texture). The tests start here, on WARP, with no swapchain
*/
@(private)
create_gpu_queue_and_frames :: proc() {
	gpu := &mbi.gpu
	ensure(nri.GetInterface(gpu.device, "NriCoreInterface", size_of(gpu.core), &gpu.core) == .SUCCESS, "NRI core interface missing")
	ensure(nri.GetInterface(gpu.device, "NriSwapChainInterface", size_of(gpu.swapchain_interface), &gpu.swapchain_interface) == .SUCCESS, "NRI swapchain interface missing")
	ensure(nri.GetInterface(gpu.device, "NriHelperInterface", size_of(gpu.helper), &gpu.helper) == .SUCCESS, "NRI helper interface missing")
	ensure(gpu.core.GetQueue(gpu.device, .GRAPHICS, 0, &gpu.queue) == .SUCCESS, "No graphics queue")
	for &frame in gpu.frames {
		ensure(gpu.core.CreateCommandAllocator(gpu.queue, &frame.command_allocator) == .SUCCESS, "Create command allocator failed")
		ensure(gpu.core.CreateCommandBuffer(frame.command_allocator, &frame.command_buffer) == .SUCCESS, "Create command buffer failed")
	}
	ensure(gpu.core.CreateFence(gpu.device, &{initialValue = 0}, &gpu.frame_fence) == .SUCCESS, "Create frame fence failed")
	create_gpu_shared_resources()
	create_gpu_draw_state()
}

/*
	One API's device on its first hardware adapter, or false. WARP (NRI's SOFTWARE adapter) is never picked for a game:
	a machine whose only adapter is WARP is better told so than drawn at a few frames a second. The tests ask for it
	with `software`, as the one adapter every Windows machine has
*/
@(private)
create_gpu_device :: proc(api: nri.GraphicsAPIEnum, software := false, validation := ODIN_DEBUG) -> bool {
	gpu := &mbi.gpu
	adapters: [8]nri.AdapterDesc
	adapter_count := u32(len(adapters))
	if nri.EnumerateAdapters(&adapters[0], &adapter_count, {api}) != .SUCCESS do return false
	chosen := -1
	for i in 0 ..< int(adapter_count) {
		if (adapters[i].architecture == .SOFTWARE) == software {
			chosen = i
			break
		}
	}
	if chosen < 0 {
		log.warnf("matchbox: %v has no hardware adapter", api)
		return false
	}

	description := nri.DeviceCreationDesc{
		graphicsAPI = {api},
		adapterDesc = &adapters[chosen],
		callbackInterface = {MessageCallback = on_gpu_message, AbortExecution = on_gpu_abort, userArg = &gpu.callback_context},
		vkBindingOffsets = mbi.gpu_settings.vulkan_binding_offsets,
		// NRI's own checks in debug builds, as the D3D11 path turned on D3D11's debug layer. The APIs' own layers stay off:
		// D3D12's needs the Graphics Tools feature installed, and the Vulkan SDK's here is older than the driver and
		// reports its newer structures as errors (N0)
		enableNRIValidation = validation, // the tests turn it on in every build
	}
	if nri.CreateDevice(&description, &gpu.device) != .SUCCESS {
		log.warnf("matchbox: %v would not start on %s", api, cstring(rawptr(&adapters[chosen].name[0])))
		gpu.device = nil
		return false
	}
	gpu.api = api
	log.infof("matchbox: drawing with %v on %s", api, cstring(rawptr(&adapters[chosen].name[0])))
	return true
}

@(private)
on_gpu_message :: proc "c" (level: nri.Message, file: cstring, line: u32, message: cstring, user: rawptr) {
	context = (^runtime.Context)(user)^
	switch level {
	case .INFO: log.infof("NRI: %s", message)
	case .WARNING: log.warnf("NRI: %s", message)
	case .ERROR, .MAX_NUM: log.errorf("NRI: %s", message)
	}
}

// NRI calls this after an error it cannot carry on from (in debug builds, a validation error), as D3D11's debug layer
// broke on one
@(private)
on_gpu_abort :: proc "c" (user: rawptr) {
	context = (^runtime.Context)(user)^
	panic("NRI stopped on an error; the message before this one says which")
}

@(private)
get_client_size :: proc() -> [2]u32 {
	client: win.RECT
	win.GetClientRect(mbi.window, &client)
	return {u32(max(client.right, 0)), u32(max(client.bottom, 0))}
}

@(private)
create_gpu_swapchain :: proc(size: [2]u32) {
	gpu := &mbi.gpu
	swapchain := &gpu.swapchain
	description := nri.SwapChainDesc{
		window = {windows = {hwnd = mbi.window}},
		queue = gpu.queue,
		width = nri.Dim_t(size[0]),
		height = nri.Dim_t(size[1]),
		textureNum = mbi.gpu_settings.swapchain_texture_count,
		format = .BT709_G22_8BIT, // plain 8-bit; NRI picks the RGBA or BGRA layout the backend has
		flags = {.VSYNC}, // as D3D11's Present(1)
		queuedFrameNum = MAX_GPU_FRAMES,
	}
	ensure(gpu.swapchain_interface.CreateSwapChain(gpu.device, &description, &swapchain.handle) == .SUCCESS, "CreateSwapChain failed")

	textures := gpu.swapchain_interface.GetSwapChainTextures(swapchain.handle, &swapchain.texture_count)
	ensure(swapchain.texture_count <= MAX_SWAPCHAIN_TEXTURES, "The driver gave more swapchain textures than MAX_SWAPCHAIN_TEXTURES")
	texture_description := gpu.core.GetTextureDesc(textures[0])
	swapchain.format = texture_description.format
	swapchain.size = {u32(texture_description.width), u32(texture_description.height)}
	for i in 0 ..< swapchain.texture_count {
		entry := &swapchain.textures[i]
		entry.texture = textures[i]
		// Binary semaphores: NRI tells them from timeline fences by this initial value
		semaphore := nri.FenceDesc{initialValue = ~u64(0)}
		ensure(gpu.core.CreateFence(gpu.device, &semaphore, &entry.acquire_semaphore) == .SUCCESS, "Create acquire semaphore failed")
		ensure(gpu.core.CreateFence(gpu.device, &semaphore, &entry.release_semaphore) == .SUCCESS, "Create release semaphore failed")
	}
}

@(private)
destroy_gpu_swapchain :: proc() {
	gpu := &mbi.gpu
	swapchain := &gpu.swapchain
	if swapchain.handle == nil do return
	for i in 0 ..< swapchain.texture_count {
		gpu.core.DestroyFence(swapchain.textures[i].acquire_semaphore)
		gpu.core.DestroyFence(swapchain.textures[i].release_semaphore)
	}
	gpu.swapchain_interface.DestroySwapChain(swapchain.handle)
	swapchain^ = {}
}

/*The frame format that copies byte for byte into the swapchain: sRGB in the swapchain's channel order*/
@(private)
get_frame_format :: proc() -> nri.Format {
	return mbi.gpu.swapchain.format == .BGRA8_UNORM ? .BGRA8_SRGB : mbi.gpu_settings.frame_format
}

@(private)
create_frame_target :: proc(size: [2]u32, samples: u32) {
	gpu := &mbi.gpu
	target := &gpu.frame_target
	target.samples = samples
	frame_format := get_frame_format()

	create :: proc(format: nri.Format, size: [2]u32, samples: u32, usage: nri.TextureUsageBits) -> (texture: ^nri.Texture) {
		description := nri.TextureDesc{
			type = .TEXTURE_2D,
			usage = usage,
			format = format,
			width = nri.Dim_t(size[0]),
			height = nri.Dim_t(size[1]),
			depth = 1,
			mipNum = 1,
			layerNum = 1,
			sampleNum = nri.Sample_t(samples),
		}
		ensure(mbi.gpu.core.CreateTexture(mbi.gpu.device, &description, &texture) == .SUCCESS, "Create frame texture failed")
		return
	}
	target.color.texture = create(frame_format, size, samples, {.COLOR_ATTACHMENT})
	target.depth.texture = create(mbi.gpu_settings.depth_format, size, samples, {.DEPTH_STENCIL_ATTACHMENT})
	textures: [3]^nri.Texture = {target.color.texture, target.depth.texture, nil}
	texture_count: u32 = 2
	if samples > 1 {
		target.resolved.texture = create(frame_format, size, 1, {})
		textures[2] = target.resolved.texture
		texture_count = 3
	}

	group := nri.ResourceGroupDesc{memoryLocation = .DEVICE, textures = &textures[0], textureNum = texture_count}
	target.memory_count = gpu.helper.CalculateAllocationNumber(gpu.device, &group)
	ensure(target.memory_count <= len(target.memory), "The frame target needs more memory allocations than it keeps room for")
	ensure(gpu.helper.AllocateAndBindMemory(gpu.device, &group, &target.memory[0]) == .SUCCESS, "Allocate frame target memory failed")

	color_view := nri.TextureViewDesc{texture = target.color.texture, type = .COLOR_ATTACHMENT, format = frame_format}
	ensure(gpu.core.CreateTextureView(&color_view, &target.color.view) == .SUCCESS, "Create frame colour view failed")
	depth_view := nri.TextureViewDesc{texture = target.depth.texture, type = .DEPTH_STENCIL_ATTACHMENT, format = mbi.gpu_settings.depth_format}
	ensure(gpu.core.CreateTextureView(&depth_view, &target.depth.view) == .SUCCESS, "Create frame depth view failed")
}

@(private)
destroy_frame_target :: proc() {
	gpu := &mbi.gpu
	target := &gpu.frame_target
	for attachment in ([3]Gpu_Attachment{target.color, target.resolved, target.depth}) {
		if attachment.view != nil do gpu.core.DestroyDescriptor(attachment.view)
		if attachment.texture != nil do gpu.core.DestroyTexture(attachment.texture)
	}
	for memory in target.memory[:target.memory_count] do gpu.core.FreeMemory(memory)
	target^ = {}
}

/*
	The sample count `wanted` comes down to: the most the frame format and the depth format both take at or below it.
	1 always works
*/
@(private)
get_supported_frame_samples :: proc(wanted: i32) -> u32 {
	gpu := &mbi.gpu
	color := gpu.core.GetFormatSupport(gpu.device, get_frame_format())
	depth := gpu.core.GetFormatSupport(gpu.device, mbi.gpu_settings.depth_format)
	both := color & depth
	if wanted >= 8 && .MULTISAMPLE_8X in both do return 8
	if wanted >= 4 && .MULTISAMPLE_4X in both do return 4
	if wanted >= 2 && .MULTISAMPLE_2X in both do return 2
	return 1
}

/*set_window_samples on NRI: the frame target is remade at the new count; the swapchain is not multisampled and stays*/
@(private)
set_gpu_window_samples :: proc(samples: i32) -> i32 {
	ensure(!mbi.gpu.recording.active, "set_window_samples was called during a frame; call it between render_end and render_start")
	count := get_supported_frame_samples(samples)
	if i32(count) == mbi.window_samples do return i32(count)
	gpu := &mbi.gpu
	gpu.core.QueueWaitIdle(gpu.queue)
	destroy_frame_target()
	create_frame_target(gpu.swapchain.size, count)
	mbi.window_samples = i32(count)
	return i32(count)
}

/*
	render_start on NRI. A minimised window has no size to draw at, so the frame is skipped: nothing records, the calls
	that would draw do nothing, and render_end only waits a little so the loop does not spin
*/
@(private)
begin_gpu_frame :: proc() {
	gpu := &mbi.gpu
	size := get_client_size()
	if size[0] == 0 || size[1] == 0 do return
	if mbi.did_resize || size != gpu.swapchain.size {
		gpu.core.QueueWaitIdle(gpu.queue)
		destroy_frame_target()
		destroy_gpu_swapchain()
		create_gpu_swapchain(size)
		create_frame_target(gpu.swapchain.size, u32(mbi.window_samples))
		mbi.did_resize = false
	}

	// The frame that last used this slot must be done before its commands and its upload memory are reused
	if gpu.frame_index >= MAX_GPU_FRAMES do gpu.core.Wait(gpu.frame_fence, 1 + gpu.frame_index - MAX_GPU_FRAMES)
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	reset_gpu_upload_memory(&frame.upload)
	release_retired_gpu_objects(gpu.core.GetFenceValue(gpu.frame_fence))

	swapchain := &gpu.swapchain
	recording := Gpu_Recording{command_buffer = frame.command_buffer}
	recording.acquire_semaphore = swapchain.textures[gpu.frame_index % u64(swapchain.texture_count)].acquire_semaphore
	result := gpu.swapchain_interface.AcquireNextTexture(swapchain.handle, recording.acquire_semaphore, &recording.swapchain_texture)
	if result == .OUT_OF_DATE {
		mbi.did_resize = true // the window changed under the swapchain; remade next frame
		return
	}
	ensure(result == .SUCCESS, "AcquireNextTexture failed")
	ensure(gpu.core.BeginCommandBuffer(recording.command_buffer, nil) == .SUCCESS, "BeginCommandBuffer failed")
	recording.active = true
	gpu.recording = recording

	// Last frame's picture is not wanted: both attachments start from nothing and are cleared as the pass begins
	target := &gpu.frame_target
	barriers := [2]nri.TextureBarrierDesc{
		{texture = target.color.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = nri.ACCESSBITS_COLOR_ATTACHMENT, layout = .COLOR_ATTACHMENT, stages = {.COLOR_ATTACHMENT}}},
		{texture = target.depth.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = nri.ACCESSBITS_DEPTH_STENCIL_ATTACHMENT, layout = .DEPTH_STENCIL_ATTACHMENT, stages = {.DEPTH_STENCIL_ATTACHMENT}}},
	}
	gpu.core.CmdBarrier(recording.command_buffer, &{textures = &barriers[0], textureNum = len(barriers)})
	begin_frame_target_rendering(.CLEAR)
	begin_gpu_draws(frame, gpu.swapchain.size)
}

/*Starts drawing into the frame target: cleared at the frame's start, loaded after read_gpu_frame_pixels split it*/
@(private = "file")
begin_frame_target_rendering :: proc(load: nri.LoadOp) {
	gpu := &mbi.gpu
	target := &gpu.frame_target
	color := nri.AttachmentDesc{descriptor = target.color.view, loadOp = load, storeOp = .STORE, clearValue = {color = {f = {w = 1}}}}
	depth := nri.AttachmentDesc{descriptor = target.depth.view, loadOp = load, storeOp = .STORE, clearValue = {depthStencil = {depth = 1}}}
	gpu.core.CmdBeginRendering(gpu.recording.command_buffer, &{colors = &color, colorNum = 1, depth = depth})
}

/*
	read_window_pixels on NRI: the frame so far, as RGBA bytes, `width * 4` a row, top row first. The picture is only
	on the GPU once the frame's commands have run, so the frame is split: what was recorded is submitted with a copy of
	the frame target at its end, waited for, and recording carries on in the same frame with the picture loaded rather
	than cleared. The frame target is what the window will show (it is copied into the swapchain as it is), so this is
	the same picture D3D11 read from its swapchain buffer
*/
@(private)
read_gpu_frame_pixels :: proc(allocator := context.allocator) -> (pixels: []u8, size: [2]i32) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return nil, {}
	command_buffer := gpu.recording.command_buffer
	target := &gpu.frame_target
	width, height := gpu.swapchain.size[0], gpu.swapchain.size[1]
	gpu.core.CmdEndRendering(command_buffer)

	drawn := nri.AccessLayoutStage{access = nri.ACCESSBITS_COLOR_ATTACHMENT, layout = .COLOR_ATTACHMENT, stages = {.COLOR_ATTACHMENT}}
	copy_from := nri.AccessLayoutStage{access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}
	source := target.color.texture
	if target.samples > 1 {
		to_resolve := [2]nri.TextureBarrierDesc{
			{texture = target.color.texture, before = drawn, after = {access = {.RESOLVE_SOURCE}, layout = .RESOLVE_SOURCE, stages = {.RESOLVE}}},
			{texture = target.resolved.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = {.RESOLVE_DESTINATION}, layout = .RESOLVE_DESTINATION, stages = {.RESOLVE}}},
		}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_resolve[0], textureNum = len(to_resolve)})
		gpu.core.CmdResolveTexture(command_buffer, target.resolved.texture, nil, target.color.texture, nil, .AVERAGE)
		barriers := [2]nri.TextureBarrierDesc{
			{texture = target.resolved.texture, before = to_resolve[1].after, after = copy_from},
			{texture = target.color.texture, before = to_resolve[0].after, after = drawn},
		}
		gpu.core.CmdBarrier(command_buffer, &{textures = &barriers[0], textureNum = len(barriers)})
		source = target.resolved.texture
	} else {
		barrier := nri.TextureBarrierDesc{texture = source, before = drawn, after = copy_from}
		gpu.core.CmdBarrier(command_buffer, &{textures = &barrier, textureNum = 1})
	}

	alignment := gpu.core.GetDeviceDesc(gpu.device).memoryAlignment.uploadBufferTextureRow
	row_pitch := (width * 4 + alignment - 1) / alignment * alignment
	buffer_size := u64(row_pitch) * u64(height)
	readback: ^nri.Buffer
	description := nri.BufferDesc{size = buffer_size}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_READBACK), &description, &readback) == .SUCCESS, "Create read-back buffer failed")
	defer gpu.core.DestroyBuffer(readback)
	layout := nri.TextureDataLayoutDesc{rowPitch = row_pitch, slicePitch = row_pitch * height}
	region := nri.TextureRegionDesc{width = nri.Dim_t(width), height = nri.Dim_t(height), depth = 1, planes = {.COLOR}}
	gpu.core.CmdReadbackTextureToBuffer(command_buffer, readback, &layout, source, &region)
	if target.samples == 1 {
		barrier := nri.TextureBarrierDesc{texture = source, before = copy_from, after = drawn}
		gpu.core.CmdBarrier(command_buffer, &{textures = &barrier, textureNum = 1})
	}

	// The commands so far run now. Nothing in them touches the swapchain, so the acquire wait stays on render_end's submit
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	ensure(gpu.core.EndCommandBuffer(command_buffer) == .SUCCESS, "EndCommandBuffer failed")
	unmap_gpu_upload_memory(&frame.upload)
	submit := nri.QueueSubmitDesc{commandBuffers = &command_buffer, commandBufferNum = 1}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS, "QueueSubmit failed")
	ensure(gpu.core.QueueWaitIdle(gpu.queue) == .SUCCESS, "QueueWaitIdle failed")

	row_bytes := int(width) * 4
	pixels = make([]u8, row_bytes * int(height), allocator)
	mapped := ([^]u8)(gpu.core.MapBuffer(readback, 0, buffer_size))
	for row in 0 ..< int(height) do copy(pixels[row * row_bytes:][:row_bytes], mapped[row * int(row_pitch):][:row_bytes])
	gpu.core.UnmapBuffer(readback)
	// A BGRA frame target (get_frame_format) is blue first; a screenshot is red first like every other picture here
	if get_frame_format() == .BGRA8_SRGB {
		for index := 0; index < len(pixels); index += 4 do pixels[index], pixels[index + 2] = pixels[index + 2], pixels[index]
	}

	// The GPU is idle, so the command memory can be reused; the frame carries on drawing over what it had
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	ensure(gpu.core.BeginCommandBuffer(command_buffer, nil) == .SUCCESS, "BeginCommandBuffer failed")
	begin_frame_target_rendering(.LOAD)
	resume_gpu_draws()
	return pixels, {i32(width), i32(height)}
}

/*clear_background on NRI: `color` is sRGB, the frame target stores sRGB, and a clear writes linear values, so it is decoded first, as on D3D11*/
@(private)
clear_gpu_frame :: proc(color: [4]f32) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	linear := calculate_linear_color(color)
	clear := nri.ClearAttachmentDesc{value = {color = {f = {x = linear[0], y = linear[1], z = linear[2], w = linear[3]}}}, planes = {.COLOR}}
	gpu.core.CmdClearAttachments(gpu.recording.command_buffer, &clear, 1, nil, 0)
}

/*render_end on NRI: the frame target goes into the swapchain texture, which is presented*/
@(private)
end_gpu_frame :: proc() {
	gpu := &mbi.gpu
	if !gpu.recording.active {
		win.Sleep(10) // minimised: no frame, and no vsync to wait on either
		return
	}
	recording := gpu.recording
	gpu.recording = {}
	command_buffer := recording.command_buffer
	target := &gpu.frame_target
	swapchain_texture := gpu.swapchain.textures[recording.swapchain_texture]
	gpu.core.CmdEndRendering(command_buffer)

	drawn := nri.AccessLayoutStage{access = nri.ACCESSBITS_COLOR_ATTACHMENT, layout = .COLOR_ATTACHMENT, stages = {.COLOR_ATTACHMENT}}
	copy_source := target.color.texture
	if target.samples > 1 {
		// Resolving an sRGB texture averages in linear light, so an edge's average is the right grey (as D3D11's ResolveSubresource did)
		to_resolve := [2]nri.TextureBarrierDesc{
			{texture = target.color.texture, before = drawn, after = {access = {.RESOLVE_SOURCE}, layout = .RESOLVE_SOURCE, stages = {.RESOLVE}}},
			{texture = target.resolved.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = {.RESOLVE_DESTINATION}, layout = .RESOLVE_DESTINATION, stages = {.RESOLVE}}},
		}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_resolve[0], textureNum = len(to_resolve)})
		gpu.core.CmdResolveTexture(command_buffer, target.resolved.texture, nil, target.color.texture, nil, .AVERAGE)
		to_copy := nri.TextureBarrierDesc{texture = target.resolved.texture, before = to_resolve[1].after, after = {access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_copy, textureNum = 1})
		copy_source = target.resolved.texture
	} else {
		to_copy := nri.TextureBarrierDesc{texture = target.color.texture, before = drawn, after = {access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}}
		gpu.core.CmdBarrier(command_buffer, &{textures = &to_copy, textureNum = 1})
	}

	to_destination := nri.TextureBarrierDesc{texture = swapchain_texture.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = {.COPY_DESTINATION}, layout = .COPY_DESTINATION, stages = {.COPY}}}
	gpu.core.CmdBarrier(command_buffer, &{textures = &to_destination, textureNum = 1})
	gpu.core.CmdCopyTexture(command_buffer, swapchain_texture.texture, nil, copy_source, nil)
	to_present := nri.TextureBarrierDesc{texture = swapchain_texture.texture, before = to_destination.after, after = {layout = .PRESENT, stages = nri.STAGEBITS_NONE}}
	gpu.core.CmdBarrier(command_buffer, &{textures = &to_present, textureNum = 1})
	ensure(gpu.core.EndCommandBuffer(command_buffer) == .SUCCESS, "EndCommandBuffer failed")
	unmap_gpu_upload_memory(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload)

	wait := nri.FenceSubmitDesc{fence = recording.acquire_semaphore, stages = {.COPY}}
	signals := [2]nri.FenceSubmitDesc{
		{fence = swapchain_texture.release_semaphore, stages = nri.STAGEBITS_ALL},
		{fence = gpu.frame_fence, value = 1 + gpu.frame_index, stages = nri.STAGEBITS_ALL},
	}
	submit := nri.QueueSubmitDesc{
		waitFences = &wait,
		waitFenceNum = 1,
		commandBuffers = &command_buffer,
		commandBufferNum = 1,
		signalFences = &signals[0],
		signalFenceNum = len(signals),
	}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS, "QueueSubmit failed")
	gpu.frame_index += 1
	result := gpu.swapchain_interface.QueuePresent(gpu.swapchain.handle, swapchain_texture.release_semaphore, 0)
	if result == .OUT_OF_DATE do mbi.did_resize = true
	else do ensure(result == .SUCCESS, "QueuePresent failed")
}

@(private)
destroy_gpu :: proc() {
	gpu := &mbi.gpu
	if gpu.device == nil do return
	gpu.core.QueueWaitIdle(gpu.queue)
	destroy_frame_target()
	destroy_gpu_swapchain()
	destroy_gpu_draw_state()
	destroy_gpu_shared_resources()
	release_retired_gpu_objects(max(u64))
	delete(gpu.retired)
	for &frame in gpu.frames {
		destroy_gpu_upload_memory(&frame.upload)
		gpu.core.DestroyCommandBuffer(frame.command_buffer)
		gpu.core.DestroyCommandAllocator(frame.command_allocator)
	}
	gpu.core.DestroyFence(gpu.frame_fence)
	nri.DestroyDevice(gpu.device)
	gpu^ = {}
}

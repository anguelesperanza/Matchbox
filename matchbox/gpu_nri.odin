#+build windows, linux:android

package matchbox

/*
	GPU (PC, through NRI)
	=====================
	The PC draws through NRI, on D3D12, Vulkan or D3D11 (docs/nri_port_plan.md has why, and how it replaced the engine's own
	D3D11 code). This file has the device, the swapchain and the frame loop; drawing is in gpu_draw_nri.odin, passes
	and render targets in gpu_target_nri.odin.

	One frame, as render_start and render_end see it:
	- wait until the GPU has finished the frame that last used this frame's command buffer (two are in flight)
	- take the next swapchain texture, begin recording, and begin drawing into the frame target, cleared
	- clear_background clears it again inside the pass, as a draw would land there; a render target or the shadow map
  is a pass of its own in between (gpu_target_nri.odin)
	- at the end, resolve the frame target when it is multisampled, copy it into the swapchain texture, submit, present

	**Why a frame target, not the swapchain** (decision 5). The engine draws into a texture of its own, `RGBA8_SRGB`, at
	the window's size: the swapchain NRI hands out is `UNORM` on every backend (checked in N0), and D3D12 and Vulkan
	swapchains cannot be multisampled. Drawing into an sRGB texture keeps what the engine's D3D11 code did (linear blending,
	an sRGB rounding after every draw), so the look and the pixel tests' numbers stay the same; and MSAA becomes one more
	texture rather than a second path. The last step is a copy rather than a shader pass: the frame target matches the
	swapchain's size and channel order, and sRGB and UNORM of one layout copy as bytes, which is exactly the encoded
	picture the swapchain should show. A shader pass comes when there is something for it to do (a tonemap for HDR, or
	a frame target at another size).
*/

import "base:runtime"
import "core:time"

import nri "nri"

// Fixed array bounds, so constants. NRI asks for the number of textures and the driver may raise it (the test phone
// raised 3 to 4); eight is more than any driver has been seen to give
MAX_GPU_FRAMES :: 2
MAX_SWAPCHAIN_TEXTURES :: 8

// Everything NRI needs, under mbi.gpu
@(private)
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
	samplers: [Filter_Mode][Wrap_Mode]^nri.Descriptor,
	shadow_sampler: ^nri.Descriptor, // a comparison sampler, at s7 in every sampler set; the lit shaders read the map with Load now, so unused
	sky_sampler: ^nri.Descriptor,
	mipmap_program: Render_Pipeline, // draws a render target's mipmaps (gpu_target_nri.odin); made by the first target that has them
	white_texture: Texture, // the 1x1 white a draw with no texture samples
	constant_buffer_alignment: u32, // where a constant buffer may start in upload memory
	draw: Gpu_Draw_State, // pipelines, the layout and what the next draw binds (gpu_draw_nri.odin)
	timer: Gpu_Timer, // get_gpu_times' timestamps (gpu_timer_nri.odin)
	callback_context: runtime.Context, // init's context, with the game's logger, for NRI's messages
}

@(private)
Gpu_Frame :: struct {
	command_allocator: ^nri.CommandAllocator,
	command_buffer: ^nri.CommandBuffer,
	upload: Gpu_Upload_Memory, // this frame's constants (gpu_resource_nri.odin)
	descriptor_pools: [dynamic]Gpu_Descriptor_Pool, // this frame's texture and sampler sets (gpu_draw_nri.odin)
}

@(private)
Gpu_Swapchain :: struct {
	handle: ^nri.SwapChain,
	format: nri.Format,
	size: [2]u32,
	textures: [MAX_SWAPCHAIN_TEXTURES]Gpu_Swapchain_Texture,
	texture_count: u32,
	waitable: bool, // made so that wait_for_gpu_present (present_wait_windows.odin) can wait on it: PC, with vsync on
	present_id: u64, // the last frame handed to QueuePresent, counted from 1; 0 before the first
	waits_owed: int, // how many times wait_for_gpu_present has still to wait: once a frame, and once more for the first
}

@(private)
Gpu_Swapchain_Texture :: struct {
	texture: ^nri.Texture,
	acquire_semaphore: ^nri.Fence, // signalled when this slot's acquire is done; indexed by frame, not by texture
	release_semaphore: ^nri.Fence, // signalled when the copy into this texture is done, which present waits on
}

// The picture the engine draws into, at the window's size (see the top of the file)
@(private)
Gpu_Frame_Target :: struct {
	samples: u32, // 1, or the window_samples count
	color: Gpu_Attachment, // multisampled when samples > 1
	resolved: Gpu_Attachment, // the single-sample picture a multisampled `color` is averaged into; empty when samples is 1
	depth: Gpu_Attachment,
	memory: [4]^nri.Memory, // what AllocateAndBindMemory gave the three textures
	memory_count: u32,
}

@(private)
Gpu_Attachment :: struct {
	texture: ^nri.Texture,
	view: ^nri.Descriptor, // the colour or depth attachment view; nil for `resolved`, which is only copied from
}

@(private)
Gpu_Recording :: struct {
	active: bool,
	command_buffer: ^nri.CommandBuffer,
	swapchain_texture: u32,
	acquire_semaphore: ^nri.Fence,
	target_only: bool, // a render target drawn outside a frame: no frame pass to go back to, no swapchain texture
}

// Settings the PC's GPU code works with, in mbi.gpu_settings
@(private)
Gpu_Settings :: struct {
	frame_format: nri.Format, // the frame target's format when the swapchain is RGBA; BGRA8_SRGB when it is BGRA
	depth_format: nri.Format, // the shadow map's and ambient occlusion's, which are sampled and want no stencil
	depth_stencil_format: nri.Format, // the window's and render targets': depth with a stencil plane, for set_stencil
	swapchain_texture_count: u8, // asked for; the driver may give more
	// Where Vulkan finds HLSL's registers: binding = register + shift, for s, t, b and u. mbsc compiles the SPIR-V with
	// the same numbers and writes them in every .pc.spv (tools/mbsc/bytecode.odin), so the two must change together
	vulkan_binding_offsets: nri.VKBindingOffsets,
	upload_chunk_size: u64, // the least a frame's upload memory grows by (gpu_resource_nri.odin)
	texture_sets_per_pool: u32, // texture descriptor sets one descriptor pool holds; a frame that needs more adds a pool
}

/*
	Makes the device, its queue and everything a frame needs, then the swapchain on the window. Tries D3D12, then D3D11
	(decision 1), or only the API set_graphics_api forced, and logs which it got. Android has only Vulkan
*/
@(private)
create_gpu :: proc() {
	gpu := &mbi.gpu
	gpu.callback_context = context

	when ODIN_OS != .Windows {
		// Android has Vulkan and nothing else NRI can draw with, whatever set_graphics_api asked for
		ensure(create_gpu_device(.VK), "Vulkan would not start; the warning before this says why")
	} else {
		if forced, is_forced := mbi.graphics_api.?; is_forced {
			apis := [Graphics_Api]nri.GraphicsAPIEnum{.D3D12 = .D3D12, .D3D11 = .D3D11, .VULKAN = .VK}
			ensure(create_gpu_device(apis[forced]), "The graphics API set_graphics_api asked for would not start; the warning before this says why")
		} else {
			if !create_gpu_device(.D3D12) do create_gpu_device(.D3D11)
			ensure(gpu.device != nil, "No graphics API would start: tried D3D12, then D3D11")
		}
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
	create_gpu_timer()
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
		log_message(.Warning, "matchbox: %v has no hardware adapter", api)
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
		log_message(.Warning, "matchbox: %v would not start on %s", api, cstring(rawptr(&adapters[chosen].name[0])))
		gpu.device = nil
		return false
	}
	gpu.api = api
	log_message(.Info, "matchbox: drawing with %v on %s", api, cstring(rawptr(&adapters[chosen].name[0])))
	return true
}

@(private)
on_gpu_message :: proc "c" (level: nri.Message, file: cstring, line: u32, message: cstring, user: rawptr) {
	context = (^runtime.Context)(user)^
	switch level {
	case .INFO: log_message(.Info, "NRI: %s", message)
	case .WARNING: log_message(.Warning, "NRI: %s", message)
	case .ERROR, .MAX_NUM: log_message(.Error, "NRI: %s", message)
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
create_gpu_swapchain :: proc(size: [2]u32) {
	gpu := &mbi.gpu
	swapchain := &gpu.swapchain
	// Only the PC's poll_events waits (events_windows.odin), and a waitable swapchain nobody waits on is no use
	swapchain.waitable = ODIN_OS == .Windows && !mbi.vsync_off && gpu.core.GetDeviceDesc(gpu.device).features.waitableSwapChain
	flags := nri.SwapChainBits{.ALLOW_TEARING} if mbi.vsync_off else {.VSYNC} // set_vsync; tearing is what makes vsync off show a frame at once rather than queue it
	if swapchain.waitable do flags += {.WAITABLE}
	description := nri.SwapChainDesc{
		window = get_swapchain_window(), // the platform's: an HWND on PC, an ANativeWindow on Android
		queue = gpu.queue,
		width = nri.Dim_t(size[0]),
		height = nri.Dim_t(size[1]),
		textureNum = mbi.gpu_settings.swapchain_texture_count,
		format = .BT709_G22_8BIT, // plain 8-bit; NRI picks the RGBA or BGRA layout the backend has
		flags = flags,
		queuedFrameNum = 1 if swapchain.waitable else MAX_GPU_FRAMES, // one waiting to be shown is what keeps the wait short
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
	when ODIN_OS == .Windows do finish_present_wait()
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
	target.depth.texture = create(mbi.gpu_settings.depth_stencil_format, size, samples, {.DEPTH_STENCIL_ATTACHMENT})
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
	depth_view := nri.TextureViewDesc{texture = target.depth.texture, type = .DEPTH_STENCIL_ATTACHMENT, format = mbi.gpu_settings.depth_stencil_format}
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

/*set_window_samples: the frame target is remade at the new count; the swapchain is not multisampled and stays*/
@(private)
set_gpu_window_samples :: proc(samples: i32) -> i32 {
	ensure(!mbi.gpu.recording.active, "set_window_samples was called during a frame; call it between render_end and render_start")
	count := get_supported_gpu_samples(get_frame_format(), mbi.gpu_settings.depth_stencil_format, samples)
	if i32(count) == mbi.window_samples do return i32(count)
	gpu := &mbi.gpu
	gpu.core.QueueWaitIdle(gpu.queue)
	destroy_frame_target()
	create_frame_target(gpu.swapchain.size, count)
	mbi.window_samples = i32(count)
	return i32(count)
}

/*
	render_start's work. A minimised window has no size to draw at, so the frame is skipped: nothing records, the calls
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

	frame := reuse_gpu_frame_slot()
	swapchain := &gpu.swapchain
	recording := Gpu_Recording{command_buffer = frame.command_buffer}
	recording.acquire_semaphore = swapchain.textures[gpu.frame_index % u64(swapchain.texture_count)].acquire_semaphore
	result := gpu.swapchain_interface.AcquireNextTexture(swapchain.handle, recording.acquire_semaphore, &recording.swapchain_texture)
	if result == .OUT_OF_DATE {
		mbi.did_resize = true // the window changed under the swapchain; remade next frame
		return
	}
	ensure(result == .SUCCESS, "AcquireNextTexture failed")
	begin_gpu_recording(frame, recording)
}

/*The slot the next frame records into, once the GPU has finished the frame that last used it; its commands, upload memory and the objects retired by then are let go*/
@(private = "file")
reuse_gpu_frame_slot :: proc() -> ^Gpu_Frame {
	gpu := &mbi.gpu
	if gpu.frame_index >= MAX_GPU_FRAMES do gpu.core.Wait(gpu.frame_fence, 1 + gpu.frame_index - MAX_GPU_FRAMES)
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	reset_gpu_upload_memory(&frame.upload)
	release_retired_gpu_objects(gpu.core.GetFenceValue(gpu.frame_fence))
	read_gpu_frame_time()
	return frame
}

/*Begins recording into `frame`'s command buffer with the frame target's pass open and cleared*/
@(private = "file")
begin_gpu_recording :: proc(frame: ^Gpu_Frame, recording: Gpu_Recording) {
	gpu := &mbi.gpu
	recording := recording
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
	record_gpu_frame_start_time()
	begin_gpu_draws(frame)
	begin_gpu_pass(get_gpu_frame_pass(), [4]f32{0, 0, 0, 1})
}

/*
	A frame with no window, for the pixel tests: everything a frame has but the swapchain, so what render_start makes
	possible works between this and end_gpu_windowless_frame. The frame target is `size`, which read_window_pixels reads
*/
@(private)
begin_gpu_windowless_frame :: proc(size: [2]u32) {
	gpu := &mbi.gpu
	ensure(gpu.swapchain.handle == nil, "A windowless frame is for a device made without a window")
	if gpu.frame_target.color.texture == nil || gpu.swapchain.size != size {
		gpu.core.QueueWaitIdle(gpu.queue)
		destroy_frame_target()
		gpu.swapchain.size = size // what the frame pass and read_window_pixels measure, with no swapchain to say it
		create_frame_target(size, 1)
	}
	frame := reuse_gpu_frame_slot()
	begin_gpu_recording(frame, {command_buffer = frame.command_buffer})
}

/*Submits the windowless frame and waits for it, so its results and anything destroyed in it are settled*/
@(private)
end_gpu_windowless_frame :: proc() {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	end_gpu_pass()
	command_buffer := gpu.recording.command_buffer
	record_gpu_frame_end_time(command_buffer)
	gpu.recording = {}
	ensure(gpu.core.EndCommandBuffer(command_buffer) == .SUCCESS, "EndCommandBuffer failed")
	unmap_gpu_upload_memory(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload)
	signal := nri.FenceSubmitDesc{fence = gpu.frame_fence, value = 1 + gpu.frame_index, stages = nri.STAGEBITS_ALL}
	submit := nri.QueueSubmitDesc{commandBuffers = &command_buffer, commandBufferNum = 1, signalFences = &signal, signalFenceNum = 1}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS, "QueueSubmit failed")
	gpu.frame_index += 1
	gpu.core.Wait(gpu.frame_fence, gpu.frame_index)
	release_retired_gpu_objects(gpu.frame_index)
}

/*
	A render target drawn outside a frame (render_target.odin) records into the next frame slot, like a frame, but with no
	pass open: the target's pass is the only one. Taking a slot means the frame after it may wait for the GPU one frame
	sooner, which is the price of drawing it now rather than holding it for the next render_start
*/
@(private)
begin_gpu_target_recording :: proc() {
	gpu := &mbi.gpu
	frame := reuse_gpu_frame_slot()
	ensure(gpu.core.BeginCommandBuffer(frame.command_buffer, nil) == .SUCCESS, "BeginCommandBuffer failed")
	gpu.recording = {active = true, command_buffer = frame.command_buffer, target_only = true}
	begin_gpu_draws(frame)
}

/*
	Sends the target's commands without waiting for them: the queue runs submissions in order, so any later frame that
	samples the texture runs after it. The fence is signalled as for a frame, so the slot and retired objects are freed the same way
*/
@(private)
end_gpu_target_recording :: proc() {
	gpu := &mbi.gpu
	end_gpu_pass()
	command_buffer := gpu.recording.command_buffer
	gpu.recording = {}
	ensure(gpu.core.EndCommandBuffer(command_buffer) == .SUCCESS, "EndCommandBuffer failed")
	unmap_gpu_upload_memory(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload)
	signal := nri.FenceSubmitDesc{fence = gpu.frame_fence, value = 1 + gpu.frame_index, stages = nri.STAGEBITS_ALL}
	submit := nri.QueueSubmitDesc{commandBuffers = &command_buffer, commandBufferNum = 1, signalFences = &signal, signalFenceNum = 1}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS, "QueueSubmit failed")
	gpu.frame_index += 1
}

/*render_end: the frame target goes into the swapchain texture, which is presented*/
@(private)
end_gpu_frame :: proc() {
	gpu := &mbi.gpu
	if !gpu.recording.active {
		time.sleep(10 * time.Millisecond) // minimised: no frame, and no vsync to wait on either
		return
	}
	recording := gpu.recording
	command_buffer := recording.command_buffer
	target := &gpu.frame_target
	swapchain_texture := gpu.swapchain.textures[recording.swapchain_texture]
	end_gpu_pass()
	record_gpu_frame_end_time(command_buffer)

	copy_from := nri.AccessLayoutStage{access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}}
	copy_source := target.color.texture
	if target.samples > 1 {
		record_gpu_resolve(target.resolved.texture, {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, target.color.texture, get_gpu_color_attachment_state())
		record_gpu_texture_barrier(target.resolved.texture, get_gpu_resolve_destination_state(), copy_from)
		copy_source = target.resolved.texture
	} else {
		record_gpu_texture_barrier(target.color.texture, get_gpu_color_attachment_state(), copy_from)
	}

	to_destination := nri.TextureBarrierDesc{texture = swapchain_texture.texture, before = {layout = .UNDEFINED, stages = nri.STAGEBITS_NONE}, after = {access = {.COPY_DESTINATION}, layout = .COPY_DESTINATION, stages = {.COPY}}}
	gpu.core.CmdBarrier(command_buffer, &{textures = &to_destination, textureNum = 1})
	gpu.core.CmdCopyTexture(command_buffer, swapchain_texture.texture, nil, copy_source, nil)
	to_present := nri.TextureBarrierDesc{texture = swapchain_texture.texture, before = to_destination.after, after = {layout = .PRESENT, stages = nri.STAGEBITS_NONE}}
	gpu.core.CmdBarrier(command_buffer, &{textures = &to_present, textureNum = 1})
	gpu.recording = {}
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
	gpu.swapchain.present_id += 1
	// A new swapchain starts out with one frame's room to spare. Left there, every frame would be shown one later than it could
	gpu.swapchain.waits_owed += 2 if gpu.swapchain.present_id == 1 else 1
	result := gpu.swapchain_interface.QueuePresent(gpu.swapchain.handle, swapchain_texture.release_semaphore, gpu.swapchain.present_id)
	if result == .OUT_OF_DATE do mbi.did_resize = true
	else do ensure(result == .SUCCESS, "QueuePresent failed")
	show_window()
}

@(private)
destroy_gpu :: proc() {
	gpu := &mbi.gpu
	if gpu.device == nil do return
	gpu.core.QueueWaitIdle(gpu.queue)
	when ODIN_OS == .Windows do stop_present_wait_thread()
	destroy_frame_target()
	destroy_gpu_swapchain()
	destroy_gpu_draw_state()
	destroy_gpu_timer()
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

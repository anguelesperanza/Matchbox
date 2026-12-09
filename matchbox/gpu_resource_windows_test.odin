#+build windows

package matchbox

/*
	The NRI resource layer (gpu_resource_windows.odin) on a real device: D3D12 on WARP, with NRI's validation on, so a
	misuse it catches is logged as an error and fails the test. They call the GPU procs directly, below the public ones,
	on their own device. What a buffer or texture holds is read back from the GPU
	and compared byte for byte with what went up
*/

import "core:mem"
import "core:sync"
import "core:testing"

import nri "nri"

@(private = "file")
start_gpu :: proc() -> (saved: Backend_State, ok: bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = mbi.backend
	mbi.gpu = {}
	mbi.gpu.callback_context = context
	if !create_gpu_device(.D3D12, software = true, validation = true) do return saved, false
	create_gpu_queue_and_frames()
	return saved, true
}

@(private = "file")
stop_gpu :: proc(saved: Backend_State) {
	destroy_gpu()
	mbi.backend = saved
	sync.mutex_unlock(&render_queue_lock)
}

/*Records `record` into the first frame's command buffer, submits it and waits*/
@(private = "file")
run_gpu_commands :: proc(record: proc(command_buffer: ^nri.CommandBuffer, data: rawptr), data: rawptr) {
	gpu := &mbi.gpu
	frame := &gpu.frames[0]
	gpu.core.ResetCommandAllocator(frame.command_allocator)
	ensure(gpu.core.BeginCommandBuffer(frame.command_buffer, nil) == .SUCCESS)
	record(frame.command_buffer, data)
	ensure(gpu.core.EndCommandBuffer(frame.command_buffer) == .SUCCESS)
	submit := nri.QueueSubmitDesc{commandBuffers = &frame.command_buffer, commandBufferNum = 1}
	ensure(gpu.core.QueueSubmit(gpu.queue, &submit) == .SUCCESS)
	ensure(gpu.core.QueueWaitIdle(gpu.queue) == .SUCCESS)
}

@(private = "file")
create_readback_buffer :: proc(size: u64) -> (buffer: ^nri.Buffer) {
	gpu := &mbi.gpu
	description := nri.BufferDesc{size = size}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_READBACK), &description, &buffer) == .SUCCESS)
	return
}

/*What `buffer` holds, copied back to the CPU. `after` is where create_gpu_mesh left it*/
@(private = "file")
read_gpu_buffer :: proc(buffer: ^nri.Buffer, size: u64, after: nri.AccessStage) -> []u8 {
	Copy :: struct {
		source, destination: ^nri.Buffer,
		size: u64,
		after: nri.AccessStage,
	}
	copy := Copy{buffer, create_readback_buffer(size), size, after}
	run_gpu_commands(proc(command_buffer: ^nri.CommandBuffer, data: rawptr) {
		copy := (^Copy)(data)
		barrier := nri.BufferBarrierDesc{buffer = copy.source, before = copy.after, after = {access = {.COPY_SOURCE}, stages = {.COPY}}}
		mbi.gpu.core.CmdBarrier(command_buffer, &{buffers = &barrier, bufferNum = 1})
		mbi.gpu.core.CmdCopyBuffer(command_buffer, copy.destination, 0, copy.source, 0, copy.size)
	}, &copy)
	result := make([]u8, size, context.temp_allocator)
	mem.copy(raw_data(result), mbi.gpu.core.MapBuffer(copy.destination, 0, size), int(size))
	mbi.gpu.core.UnmapBuffer(copy.destination)
	mbi.gpu.core.DestroyBuffer(copy.destination)
	return result
}

@(test)
a_mesh_on_nri_holds_its_vertices_and_indices :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	vertices := []Vertex{
		{position = {0, 1, 0}, uv = {0.5, 0}, color = {1, 0, 0, 1}},
		{position = {-1, -1, 0}, uv = {0, 1}, color = {0, 1, 0, 1}},
		{position = {1, -1, 0}, uv = {1, 1}, color = {0, 0, 1, 0.5}},
	}
	indices := []u16{0, 1, 2}
	vertex_bytes := mem.slice_to_bytes(vertices)
	mesh := create_gpu_mesh(vertex_bytes, mem.slice_to_bytes(indices), false)
	defer destroy_gpu_mesh(mesh)

	testing.expect_value(t, mesh.index_count, 3)
	read_vertices := read_gpu_buffer(mesh.vertex_buffer, u64(len(vertex_bytes)), {access = {.VERTEX_BUFFER}, stages = {.VERTEX_SHADER}})
	testing.expect(t, mem.compare(read_vertices, vertex_bytes) == 0, "the vertex buffer does not hold the vertices")
	read_indices := read_gpu_buffer(mesh.index_buffer, 6, {access = {.INDEX_BUFFER}, stages = {.INDEX_INPUT}})
	testing.expect(t, mem.compare(read_indices, mem.slice_to_bytes(indices)) == 0, "the index buffer does not hold the indices")
}

@(test)
a_texture_on_nri_holds_its_pixels :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	// 3 x 2, so a row (12 bytes) is not a multiple of anything the GPU pads rows to
	pixels := [6][4]u8{{255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}, {10, 20, 30, 40}, {128, 128, 128, 255}, {255, 255, 255, 0}}
	texture := create_gpu_texture(&pixels, 3, 2, .POINT)
	defer destroy_gpu_texture(texture)
	testing.expect(t, texture.gpu_view != nil, "no texture view")
	testing.expect_value(t, texture.width, 3)
	testing.expect_value(t, texture.filter, Filter_Mode.POINT)

	Readback :: struct {
		texture: ^nri.Texture,
		buffer: ^nri.Buffer,
		row_pitch: u32,
	}
	gpu := &mbi.gpu
	alignment := gpu.core.GetDeviceDesc(gpu.device).memoryAlignment
	row_pitch := (12 + alignment.uploadBufferTextureRow - 1) / alignment.uploadBufferTextureRow * alignment.uploadBufferTextureRow
	size := u64(row_pitch) * 2
	readback := Readback{texture.gpu_texture, create_readback_buffer(size), row_pitch}
	run_gpu_commands(proc(command_buffer: ^nri.CommandBuffer, data: rawptr) {
		readback := (^Readback)(data)
		barrier := nri.TextureBarrierDesc{
			texture = readback.texture,
			before = {access = {.SHADER_RESOURCE}, layout = .SHADER_RESOURCE, stages = {.FRAGMENT_SHADER}},
			after = {access = {.COPY_SOURCE}, layout = .COPY_SOURCE, stages = {.COPY}},
		}
		mbi.gpu.core.CmdBarrier(command_buffer, &{textures = &barrier, textureNum = 1})
		layout := nri.TextureDataLayoutDesc{rowPitch = readback.row_pitch, slicePitch = readback.row_pitch * 2}
		region := nri.TextureRegionDesc{width = 3, height = 2, depth = 1, planes = {.COLOR}}
		mbi.gpu.core.CmdReadbackTextureToBuffer(command_buffer, readback.buffer, &layout, readback.texture, &region)
	}, &readback)
	read := ([^]u8)(gpu.core.MapBuffer(readback.buffer, 0, size))
	source := mem.slice_to_bytes(pixels[:])
	for row in 0 ..< 2 {
		testing.expectf(t, mem.compare(read[u32(row) * row_pitch:][:12], source[row * 12:][:12]) == 0, "row %v differs", row)
	}
	gpu.core.UnmapBuffer(readback.buffer)
	gpu.core.DestroyBuffer(readback.buffer)
}

@(test)
the_shared_resources_exist_on_nri :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return
	gpu := &mbi.gpu
	for wraps, mode in gpu.samplers do for sampler, wrap in wraps do testing.expectf(t, sampler != nil, "no %v %v sampler", mode, wrap)
	testing.expect(t, gpu.white_texture.gpu_view != nil, "no white texture")
	testing.expect(t, gpu.constant_buffer_alignment > 0, "no constant buffer alignment")
}

/*
	Upload memory hands out aligned pieces, grows by a chunk when it runs out, and at the next reset becomes one chunk
	the size of everything the frame had, so a steady game stops allocating
*/
@(test)
upload_memory_grows_then_settles_into_one_chunk :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	gpu := &mbi.gpu
	upload := &gpu.frames[0].upload
	chunk_size := mbi.gpu_settings.upload_chunk_size
	alignment := u64(gpu.constant_buffer_alignment)
	piece := u64(200) // not a multiple of the alignment, so every piece after the first is pushed forward

	written := 0
	for written * int(alignment) < int(chunk_size) * 3 / 2 {
		allocation := allocate_gpu_upload(upload, piece)
		testing.expectf(t, allocation.offset % alignment == 0, "offset %v is not aligned to %v", allocation.offset, alignment)
		allocation.memory[0] = u8(written)
		written += 1
	}
	testing.expect_value(t, len(upload.constants.chunks), 2)

	reset_gpu_upload_memory(upload)
	testing.expect_value(t, len(upload.constants.chunks), 1)
	testing.expect_value(t, upload.constants.chunks[0].size, chunk_size * 2)
	testing.expect_value(t, upload.constants.used, 0)
	for _ in 0 ..< written do allocate_gpu_upload(upload, piece)
	testing.expect_value(t, len(upload.constants.chunks), 1)
	unmap_gpu_upload_memory(upload)
}

/*
	The plan's done condition for N3: 1,000 meshes and textures made and destroyed leave the video memory where it was.
	Each is 256 KB, so a leak of either is 250 MB: VMA packs small resources into blocks it keeps, so 1,000 small ones
	leaked would fit in the block the first made and the usage would not move (checked: 16 x 16 textures leaked
	unseen). The first cycle runs before the measurement, for the same reason
*/
@(test)
a_thousand_meshes_and_textures_do_not_leak :: proc(t: ^testing.T) {
	saved, ok := start_gpu()
	defer stop_gpu(saved)
	if !testing.expect(t, ok, "no D3D12 WARP device") do return

	Cycle :: struct {
		vertices: []Vertex,
		indices: []u16,
		pixels: [][4]u8,
	}
	size :: 256 * 1024
	resources := Cycle{make([]Vertex, size / size_of(Vertex)), []u16{0, 1, 2}, make([][4]u8, size / 4)}
	defer delete(resources.vertices)
	defer delete(resources.pixels)
	cycle :: proc(resources: Cycle) {
		mesh := create_gpu_mesh(mem.slice_to_bytes(resources.vertices), mem.slice_to_bytes(resources.indices), false)
		texture := create_gpu_texture(raw_data(resources.pixels), 256, 256, .LINEAR)
		destroy_gpu_mesh(mesh)
		destroy_gpu_texture(texture)
	}
	cycle(resources)

	gpu := &mbi.gpu
	before, after: nri.VideoMemoryInfo
	ensure(gpu.helper.QueryVideoMemoryInfo(gpu.device, .DEVICE, &before) == .SUCCESS)
	for _ in 0 ..< 1000 do cycle(resources)
	ensure(gpu.helper.QueryVideoMemoryInfo(gpu.device, .DEVICE, &after) == .SUCCESS)

	testing.expect_value(t, len(gpu.retired), 0) // no frame in flight, so each went at once
	testing.expectf(t, after.usageSize == before.usageSize, "video memory went from %v to %v bytes", before.usageSize, after.usageSize)
}

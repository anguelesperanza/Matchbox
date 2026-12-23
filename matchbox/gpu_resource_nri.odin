#+build windows, linux:android

package matchbox

/*
	GPU resources (PC, through NRI)
	===============================
	Meshes, textures, samplers and the per-frame memory constants are written into: N3 of docs/nri_port_plan.md. The
	public procs (create_mesh, create_texture_from_pixels, destroy_mesh, destroy_texture) call these.

	**Memory.** Buffers and textures are placed resources with no memory of their own given: NRI then places them
	through VMA on D3D12 and Vulkan, and makes a committed resource on D3D11, which has no placement. One allocation per
	resource, as D3D11's CreateBuffer was, would run into Windows' limit on allocations long before a game ran out of
	memory; VMA packs them into large blocks.

	**Destroying.** D3D11 kept a released object alive until the GPU was done with it. D3D12 and Vulkan do not, so a mesh
	destroyed while a frame that draws it is in flight goes on `retired` with the frame fence value that frame signals,
	and is released at the start of a later frame once the fence has reached it.

	**Constants** go into the frame's upload memory: chunks of CPU-written, GPU-read memory, one list per frame in
	flight, so this frame's writes never touch what the GPU is still reading for the last one. A frame that runs out
	adds a chunk; at the start of the slot's next frame the chunks become one the size of everything it used, so a
	game settles on one chunk per frame after its busiest one.
*/

import "base:runtime"
import "core:mem"

import nri "nri"

@(private)
Gpu_Retired_Object :: struct {
	object: union {
		^nri.Buffer,
		^nri.Texture,
		^nri.Descriptor,
		^nri.Pipeline,
		^Gpu_Mesh,
	},
	fence_value: u64, // released once mbi.gpu.frame_fence reaches this
}

@(private)
Gpu_Upload_Memory :: struct {
	constants: Gpu_Upload_List,
	// Instanced draws' copies, read as a vertex stream. Their own buffers: D3D11 refuses a buffer that is both a constant and a vertex buffer
	instances: Gpu_Upload_List,
	mapped: bool, // the chunks are mapped (between reset and unmap); D3D11 cannot draw from a mapped buffer
}

@(private)
Gpu_Upload_List :: struct {
	chunks: [dynamic]Gpu_Upload_Chunk,
	used: u64, // bytes handed out of the last chunk
}

@(private)
Gpu_Upload_Chunk :: struct {
	buffer: ^nri.Buffer,
	size: u64, // what is handed out; a constant chunk's buffer is GPU_CONSTANT_VIEW_SIZE longer (create_gpu_upload_chunk)
	memory: [^]u8, // where the CPU writes it while mapped
	view: ^nri.Descriptor, // a constant buffer view of the start, which a draw binds at an offset; nil in a vertex chunk
	vertices: bool, // a vertex buffer, for instances
}

// The most of a constant buffer a shader can read past its offset: 64 KB, D3D's limit on one constant buffer and
// Vulkan's least maxUniformBufferRange on the PC's GPUs
GPU_CONSTANT_VIEW_SIZE :: 65536

// Where an allocation from upload memory landed: what to bind and where to write
@(private)
Gpu_Upload_Allocation :: struct {
	buffer: ^nri.Buffer,
	view: ^nri.Descriptor,
	offset: u64,
	memory: [^]u8,
}

/*Samplers for each Filter_Mode, the shadow map's and the sky's, and the white texture: made once with the device*/
@(private)
create_gpu_shared_resources :: proc() {
	gpu := &mbi.gpu
	gpu.constant_buffer_alignment = gpu.core.GetDeviceDesc(gpu.device).memoryAlignment.constantBufferOffset
	filters := [Filter_Mode]nri.Filter{.POINT = .NEAREST, .LINEAR = .LINEAR}
	addresses := [Wrap_Mode]nri.AddressMode{.CLAMP = .CLAMP_TO_EDGE, .REPEAT = .REPEAT}
	for filter, mode in filters {
		for address, wrap in addresses {
			description := nri.SamplerDesc{
				filters = {min = filter, mag = filter, mip = filter},
				mipMax = 16,
				addressModes = {u = address, v = address, w = address},
			}
			ensure(gpu.core.CreateSampler(gpu.device, &description, &gpu.samplers[mode][wrap]) == .SUCCESS, "Create sampler failed")
		}
	}
	// The shadow map's (shadow_nri.odin): it answers "is this point nearer than the map", and blends four such
	// answers bilinearly, as D3D11's COMPARISON_MIN_MAG_LINEAR_MIP_POINT
	shadow := nri.SamplerDesc{
		filters = {min = .LINEAR, mag = .LINEAR, mip = .NEAREST},
		mipMax = 16,
		addressModes = {u = .CLAMP_TO_EDGE, v = .CLAMP_TO_EDGE, w = .CLAMP_TO_EDGE},
		compareOp = .LESS_EQUAL,
	}
	ensure(gpu.core.CreateSampler(gpu.device, &shadow, &gpu.shadow_sampler) == .SUCCESS, "Create shadow sampler failed")
	// The sky's (skybox_nri.odin): wraps across u so a panorama's seam is smooth, clamps down v so the poles do not
	// bleed into each other
	sky := nri.SamplerDesc{
		filters = {min = .LINEAR, mag = .LINEAR, mip = .LINEAR},
		mipMax = 16,
		addressModes = {u = .REPEAT, v = .CLAMP_TO_EDGE, w = .CLAMP_TO_EDGE},
	}
	ensure(gpu.core.CreateSampler(gpu.device, &sky, &gpu.sky_sampler) == .SUCCESS, "Create sky sampler failed")
	white := [4]u8{255, 255, 255, 255}
	gpu.white_texture = create_gpu_texture(&white, 1, 1, .POINT)
}

@(private)
destroy_gpu_shared_resources :: proc() {
	gpu := &mbi.gpu
	destroy_gpu_texture(gpu.white_texture)
	gpu.white_texture = {}
	for wraps in gpu.samplers do for sampler in wraps do if sampler != nil do gpu.core.DestroyDescriptor(sampler)
	gpu.samplers = {}
	if gpu.shadow_sampler != nil do gpu.core.DestroyDescriptor(gpu.shadow_sampler)
	if gpu.sky_sampler != nil do gpu.core.DestroyDescriptor(gpu.sky_sampler)
	gpu.shadow_sampler, gpu.sky_sampler = nil, nil
}

/*
	Puts an object on the retired list, or releases it now when no frame that could use it is in flight: none is being
	recorded and the fence has reached the last one submitted
*/
@(private)
retire_gpu_object :: proc(object: Gpu_Retired_Object) {
	gpu := &mbi.gpu
	object := object
	object.fence_value = gpu.frame_index + (gpu.recording.active ? 1 : 0)
	if gpu.core.GetFenceValue(gpu.frame_fence) >= object.fence_value {
		release_gpu_object(object)
		return
	}
	append(&gpu.retired, object)
}

/*Releases every retired object whose frame the GPU has finished: `completed` is the frame fence's value*/
@(private)
release_retired_gpu_objects :: proc(completed: u64) {
	gpu := &mbi.gpu
	kept := 0
	for object in gpu.retired {
		if object.fence_value <= completed {
			release_gpu_object(object)
		} else {
			gpu.retired[kept] = object
			kept += 1
		}
	}
	resize(&gpu.retired, kept)
}

@(private = "file")
release_gpu_object :: proc(object: Gpu_Retired_Object) {
	gpu := &mbi.gpu
	switch handle in object.object {
	case ^nri.Buffer: gpu.core.DestroyBuffer(handle)
	case ^nri.Texture: gpu.core.DestroyTexture(handle)
	case ^nri.Descriptor: gpu.core.DestroyDescriptor(handle)
	case ^nri.Pipeline: gpu.core.DestroyPipeline(handle)
	case ^Gpu_Mesh: free(handle, runtime.heap_allocator())
	}
}

/*A buffer in GPU memory holding `data`, ready to be read as `after` says. Waits for the copy*/
@(private = "file")
create_gpu_buffer :: proc(data: []u8, usage: nri.BufferUsageBits, after: nri.AccessStage) -> (buffer: ^nri.Buffer) {
	gpu := &mbi.gpu
	description := nri.BufferDesc{size = u64(len(data)), usage = usage}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.DEVICE), &description, &buffer) == .SUCCESS, "Create buffer failed")
	upload := nri.BufferUploadDesc{data = raw_data(data), buffer = buffer, after = after}
	ensure(gpu.helper.UploadData(gpu.queue, nil, 0, &upload, 1) == .SUCCESS, "Upload buffer failed")
	return
}

/*
	A mesh's buffers, behind a pointer every copy of the Mesh shares, so update_mesh swaps them for all of them. On the heap
	allocator rather than the game's: it is freed through the retired list, perhaps frames later and under another context
*/
@(private)
Gpu_Mesh :: struct {
	vertex_buffer: ^nri.Buffer,
	index_buffer: ^nri.Buffer,
	index_count: u32,
	wide_indices: bool, // u32 indices rather than u16
	spares: [MAX_GPU_FRAMES + 1]Gpu_Spare_Buffer, // vertex buffers of the same size update_gpu_mesh_vertices took out of use, to write again
}

/*A buffer frames may still be reading, until the frame fence reaches `fence_value`*/
@(private)
Gpu_Spare_Buffer :: struct {
	buffer: ^nri.Buffer,
	fence_value: u64,
}

/*create_mesh_from_bytes: the vertex and index buffers in GPU memory, uploaded and waited for*/
@(private)
create_gpu_mesh :: proc(vertex_bytes, index_bytes: []u8, wide_indices: bool) -> (mesh: ^Gpu_Mesh) {
	mesh = new(Gpu_Mesh, runtime.heap_allocator())
	mesh.vertex_buffer = create_gpu_buffer(vertex_bytes, {.VERTEX}, {access = {.VERTEX_BUFFER}, stages = {.VERTEX_SHADER}})
	mesh.index_buffer = create_gpu_buffer(index_bytes, {.INDEX}, {access = {.INDEX_BUFFER}, stages = {.INDEX_INPUT}})
	mesh.index_count = u32(len(index_bytes) / (4 if wide_indices else 2))
	mesh.wide_indices = wide_indices
	return
}

/*
	update_mesh: new buffers in memory the CPU writes directly, so nothing is recorded or waited for, and the old ones retired, so
	a frame in flight goes on reading what it was given. Written in place instead, a frame the GPU was still drawing would read
	half the old mesh and half the new
*/
@(private)
update_gpu_mesh :: proc(mesh: ^Gpu_Mesh, vertex_bytes, index_bytes: []u8, wide_indices: bool) {
	retire_gpu_object({object = mesh.vertex_buffer})
	retire_gpu_object({object = mesh.index_buffer})
	mesh.vertex_buffer = create_gpu_written_buffer(vertex_bytes, {.VERTEX})
	mesh.index_buffer = create_gpu_written_buffer(index_bytes, {.INDEX})
	mesh.index_count = u32(len(index_bytes) / (4 if wide_indices else 2))
	mesh.wide_indices = wide_indices
}

/*
	update_gpu_mesh for as many vertices as before and the same triangles, on a mesh from create_gpu_written_mesh. The buffer swapped out
	is kept and written again once no frame reads it: making one is most of what an update costs (about 100 microseconds each on D3D12),
	and a face that is talking changes seven of them a frame
*/
@(private)
update_gpu_mesh_vertices :: proc(mesh: ^Gpu_Mesh, vertex_bytes: []u8) {
	gpu := &mbi.gpu
	completed := gpu.core.GetFenceValue(gpu.frame_fence)
	old := Gpu_Spare_Buffer{mesh.vertex_buffer, gpu.frame_index + (gpu.recording.active ? 1 : 0)}
	for &spare in mesh.spares {
		if spare.buffer == nil || spare.fence_value > completed do continue
		write_gpu_buffer(spare.buffer, vertex_bytes)
		mesh.vertex_buffer, spare = spare.buffer, old
		return
	}
	mesh.vertex_buffer = create_gpu_written_buffer(vertex_bytes, {.VERTEX})
	for &spare in mesh.spares {
		if spare.buffer != nil do continue
		spare = old
		return
	}
	retire_gpu_object({object = old.buffer}) // changed more often than there are frames, so every spare is in one
}

/*create_gpu_mesh in memory the CPU writes, which waits for nothing: for a mesh first made in the middle of a frame*/
@(private)
create_gpu_written_mesh :: proc(vertex_bytes, index_bytes: []u8, wide_indices: bool) -> (mesh: ^Gpu_Mesh) {
	mesh = new(Gpu_Mesh, runtime.heap_allocator())
	mesh.vertex_buffer = create_gpu_written_buffer(vertex_bytes, {.VERTEX})
	mesh.index_buffer = create_gpu_written_buffer(index_bytes, {.INDEX})
	mesh.index_count = u32(len(index_bytes) / (4 if wide_indices else 2))
	mesh.wide_indices = wide_indices
	return
}

/*A buffer in upload memory holding `data`, written through a mapping: the GPU reads it where it is*/
@(private = "file")
create_gpu_written_buffer :: proc(data: []u8, usage: nri.BufferUsageBits) -> (buffer: ^nri.Buffer) {
	gpu := &mbi.gpu
	description := nri.BufferDesc{size = u64(len(data)), usage = usage}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_UPLOAD), &description, &buffer) == .SUCCESS, "Create buffer failed")
	write_gpu_buffer(buffer, data)
	return
}

@(private = "file")
write_gpu_buffer :: proc(buffer: ^nri.Buffer, data: []u8) {
	gpu := &mbi.gpu
	memory := gpu.core.MapBuffer(buffer, 0, u64(len(data)))
	ensure(memory != nil, "Map buffer failed")
	mem.copy(memory, raw_data(data), len(data))
	gpu.core.UnmapBuffer(buffer)
}

@(private)
destroy_gpu_mesh :: proc(mesh: ^Gpu_Mesh) {
	if mesh == nil do return
	if mesh.vertex_buffer != nil do retire_gpu_object({object = mesh.vertex_buffer})
	if mesh.index_buffer != nil do retire_gpu_object({object = mesh.index_buffer})
	for spare in mesh.spares do if spare.buffer != nil do retire_gpu_object({object = spare.buffer})
	retire_gpu_object({object = mesh}) // queued items still read it until their frame is done
}

/*
	create_texture_from_pixels: RGBA8 sRGB, so sampling decodes to
	linear light, or RGBA8 as stored when `linear` (a normal map). Uploaded and waited for
*/
@(private)
create_gpu_texture :: proc(pixels: rawptr, width, height: i32, filter: Filter_Mode, mipmaps := false, linear := false) -> (texture: Texture) {
	format := nri.Format.RGBA8_UNORM if linear else nri.Format.RGBA8_SRGB
	gpu := &mbi.gpu
	mip_count := calculate_mip_count(width, height) if mipmaps else 1
	description := nri.TextureDesc{
		type = .TEXTURE_2D,
		usage = {.SHADER_RESOURCE},
		format = format,
		width = nri.Dim_t(width),
		height = nri.Dim_t(height),
		depth = 1,
		mipNum = nri.Dim_t(mip_count),
		layerNum = 1,
		sampleNum = 1,
	}
	ensure(gpu.core.CreatePlacedTexture(gpu.device, nil, u64(nri.MemoryLocation.DEVICE), &description, &texture.gpu_texture) == .SUCCESS, "Create texture failed")
	// Every level is uploaded at once: NRI wants them all in one upload
	levels: [][]u8
	if mip_count > 1 do levels = create_mipmap_levels(([^]u8)(pixels)[:int(width) * int(height) * 4], width, height, context.temp_allocator, linear)
	subresources := make([]nri.TextureSubresourceUploadDesc, mip_count, context.temp_allocator)
	for &subresource, level in subresources {
		size := calculate_mip_size(width, height, i32(level))
		row := u32(size.x) * 4
		data := ([^]u8)(pixels) if level == 0 else raw_data(levels[level - 1])
		subresource = {slices = data, sliceNum = 1, rowPitch = row, slicePitch = row * u32(size.y)}
	}
	upload := nri.TextureUploadDesc{
		subresources = raw_data(subresources),
		texture = texture.gpu_texture,
		after = {access = {.SHADER_RESOURCE}, layout = .SHADER_RESOURCE, stages = {.FRAGMENT_SHADER}},
		planes = {.COLOR},
	}
	ensure(gpu.helper.UploadData(gpu.queue, &upload, 1, nil, 0) == .SUCCESS, "Upload texture failed")
	view := nri.TextureViewDesc{texture = texture.gpu_texture, type = .TEXTURE, format = format}
	ensure(gpu.core.CreateTextureView(&view, &texture.gpu_view) == .SUCCESS, "Create texture view failed")
	texture.filter = filter
	texture.width = width
	texture.height = height
	texture.mip_count = mip_count
	texture.linear = linear
	return
}

/*
	update_texture: `pixels` (region width * 4 bytes a row) copied into `region` {x, y, width, height} of mip level 0, or into every
	level when `levels` holds the smaller ones too. The texture keeps its GPU objects, so every copy of the Texture (a sprite's, a
	model part's) shows the change. The copy is recorded where the frame is being recorded, outside its pass: draws recorded
	before it sample the old pixels and draws after the new, and the barrier around it waits for every frame in flight that
	samples it, so none reads a half-written texture. Between frames there is nothing to record into, so the GPU is made idle and
	a command buffer lent, as a read-back does
*/
@(private)
update_gpu_texture :: proc(texture: Texture, pixels: rawptr, region: [4]i32, levels: [][]u8 = nil) {
	gpu := &mbi.gpu
	// The bytes are RGBA8, 4 a pixel. An RGBA16F render target's texture is 8 a pixel: copied as 4 it would fill half the region with garbage
	format := gpu.core.GetTextureDesc(texture.gpu_texture).format
	ensure(format == .RGBA8_UNORM || format == .RGBA8_SRGB, "update_texture takes RGBA8 pixels: an RGBA16F render target's texture cannot be updated")
	alignment := gpu.core.GetDeviceDesc(gpu.device).memoryAlignment
	row_alignment := u64(max(alignment.uploadBufferTextureRow, 1))
	slice_alignment := u64(max(alignment.uploadBufferTextureSlice, 1))

	// One staging buffer for every level, each starting where a texture copy may and with its rows padded as the GPU wants them
	level_count := 1 + len(levels)
	offsets := make([]u64, level_count, context.temp_allocator)
	pitches := make([]u32, level_count, context.temp_allocator)
	sizes := make([][2]i32, level_count, context.temp_allocator)
	total: u64 = 0
	for level in 0 ..< level_count {
		sizes[level] = {region[2], region[3]} if level == 0 else calculate_mip_size(texture.width, texture.height, i32(level))
		pitches[level] = u32((u64(sizes[level].x) * 4 + row_alignment - 1) / row_alignment * row_alignment)
		offsets[level] = (total + slice_alignment - 1) / slice_alignment * slice_alignment
		total = offsets[level] + u64(pitches[level]) * u64(sizes[level].y)
	}
	staging: ^nri.Buffer
	description := nri.BufferDesc{size = total}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_UPLOAD), &description, &staging) == .SUCCESS, "Create staging buffer failed")
	mapped := ([^]u8)(gpu.core.MapBuffer(staging, 0, total))
	ensure(mapped != nil, "Map staging buffer failed")
	for level in 0 ..< level_count {
		source := ([^]u8)(pixels) if level == 0 else raw_data(levels[level - 1])
		row_bytes := int(sizes[level].x) * 4
		for row in 0 ..< int(sizes[level].y) {
			mem.copy(&mapped[offsets[level] + u64(row) * u64(pitches[level])], &source[row * row_bytes], row_bytes)
		}
	}
	gpu.core.UnmapBuffer(staging)

	in_frame := gpu.recording.active
	was_open := gpu.draw.pass.open
	if in_frame {
		end_gpu_pass()
	} else {
		begin_gpu_readback()
	}
	command_buffer := gpu.recording.command_buffer
	copy_into := nri.AccessLayoutStage{access = {.COPY_DESTINATION}, layout = .COPY_DESTINATION, stages = {.COPY}}
	record_gpu_texture_barrier(texture.gpu_texture, get_gpu_sampled_state(), copy_into)
	for level in 0 ..< level_count {
		destination := nri.TextureRegionDesc{width = nri.Dim_t(sizes[level].x), height = nri.Dim_t(sizes[level].y), depth = 1, mipOffset = nri.Dim_t(level), planes = {.COLOR}}
		if level == 0 do destination.x, destination.y = nri.Dim_t(region[0]), nri.Dim_t(region[1])
		layout := nri.TextureDataLayoutDesc{offset = offsets[level], rowPitch = pitches[level], slicePitch = pitches[level] * u32(sizes[level].y)}
		gpu.core.CmdUploadBufferToTexture(command_buffer, texture.gpu_texture, &destination, staging, &layout)
	}
	record_gpu_texture_barrier(texture.gpu_texture, copy_into, get_gpu_sampled_state())

	if in_frame {
		if was_open do begin_gpu_pass(gpu.draw.pass, nil)
		retire_gpu_object({object = staging}) // read when the frame runs
	} else {
		finish_gpu_readback()
		gpu.core.DestroyBuffer(staging)
	}
}

@(private)
destroy_gpu_texture :: proc(texture: Texture) {
	if texture.gpu_view != nil do retire_gpu_object({object = texture.gpu_view})
	if texture.gpu_texture != nil do retire_gpu_object({object = texture.gpu_texture})
}

/*
	`size` bytes of the frame's upload memory, starting where a constant buffer may. Adds a chunk when the last one is
	full; maps the chunks first if this is the frame's first allocation
*/
@(private)
allocate_gpu_upload :: proc(upload: ^Gpu_Upload_Memory, size: u64) -> (allocation: Gpu_Upload_Allocation) {
	return allocate_gpu_upload_from(upload, &upload.constants, size, u64(max(mbi.gpu.constant_buffer_alignment, 1)), false)
}

/*`size` bytes of the frame's upload memory a draw reads as a vertex stream: an instanced draw's copies (batch_nri.odin)*/
@(private)
allocate_gpu_instance_upload :: proc(upload: ^Gpu_Upload_Memory, size: u64) -> (allocation: Gpu_Upload_Allocation) {
	return allocate_gpu_upload_from(upload, &upload.instances, size, 16, true)
}

@(private = "file")
allocate_gpu_upload_from :: proc(upload: ^Gpu_Upload_Memory, list: ^Gpu_Upload_List, size: u64, alignment: u64, vertices: bool) -> (allocation: Gpu_Upload_Allocation) {
	gpu := &mbi.gpu
	map_gpu_upload_memory(upload)
	offset := (list.used + alignment - 1) / alignment * alignment
	if len(list.chunks) == 0 || offset + size > list.chunks[len(list.chunks) - 1].size {
		chunk := create_gpu_upload_chunk(max(size, mbi.gpu_settings.upload_chunk_size), vertices)
		chunk.memory = ([^]u8)(gpu.core.MapBuffer(chunk.buffer, 0, chunk.size))
		ensure(chunk.memory != nil, "Map upload memory failed")
		append(&list.chunks, chunk)
		offset = 0
	}
	chunk := list.chunks[len(list.chunks) - 1]
	list.used = offset + size
	return {buffer = chunk.buffer, view = chunk.view, offset = offset, memory = chunk.memory[offset:]}
}

/*
	The view is GPU_CONSTANT_VIEW_SIZE long whatever the offset a draw binds it at, and Vulkan refuses a binding that runs
	past the buffer's end; so the buffer is that much longer than what is handed out, and a block at the last offset
	still has a whole view behind it. A vertex chunk has no view: a draw binds the buffer itself
*/
@(private = "file")
create_gpu_upload_chunk :: proc(size: u64, vertices: bool) -> (chunk: Gpu_Upload_Chunk) {
	gpu := &mbi.gpu
	chunk.size = size
	chunk.vertices = vertices
	description := nri.BufferDesc{size = size + GPU_CONSTANT_VIEW_SIZE, usage = {.CONSTANT}}
	if vertices do description = {size = size, usage = {.VERTEX}}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_UPLOAD), &description, &chunk.buffer) == .SUCCESS, "Create upload memory failed")
	if vertices do return
	view := nri.BufferViewDesc{buffer = chunk.buffer, type = .CONSTANT_BUFFER, size = GPU_CONSTANT_VIEW_SIZE}
	ensure(gpu.core.CreateBufferView(&view, &chunk.view) == .SUCCESS, "Create upload memory view failed")
	return
}

/*
	Maps the chunks for writing. D3D12 and Vulkan keep buffers mapped and this costs nothing; D3D11 has no persistent
	mapping, so the chunks are mapped from the first write of a frame until it is submitted
*/
@(private = "file")
map_gpu_upload_memory :: proc(upload: ^Gpu_Upload_Memory) {
	if upload.mapped do return
	for list in ([2]^Gpu_Upload_List{&upload.constants, &upload.instances}) {
		for &chunk in list.chunks {
			chunk.memory = ([^]u8)(mbi.gpu.core.MapBuffer(chunk.buffer, 0, chunk.size))
			ensure(chunk.memory != nil, "Map upload memory failed")
		}
	}
	upload.mapped = true
}

/*Called before a frame is submitted, so the GPU reads what was written*/
@(private)
unmap_gpu_upload_memory :: proc(upload: ^Gpu_Upload_Memory) {
	if !upload.mapped do return
	for list in ([2]^Gpu_Upload_List{&upload.constants, &upload.instances}) {
		for &chunk in list.chunks {
			mbi.gpu.core.UnmapBuffer(chunk.buffer)
			chunk.memory = nil
		}
	}
	upload.mapped = false
}

/*
	At the start of the slot's frame, once the GPU has finished the last one that used it: everything is free again.
	More than one chunk means the last frame outgrew the first, so they become one big enough for all of it
*/
@(private)
reset_gpu_upload_memory :: proc(upload: ^Gpu_Upload_Memory) {
	unmap_gpu_upload_memory(upload)
	for list in ([2]^Gpu_Upload_List{&upload.constants, &upload.instances}) {
		if len(list.chunks) > 1 {
			total: u64 = 0
			vertices := list.chunks[0].vertices
			for chunk in list.chunks {
				total += chunk.size
				destroy_gpu_upload_chunk(chunk)
			}
			clear(&list.chunks)
			append(&list.chunks, create_gpu_upload_chunk(total, vertices))
		}
		list.used = 0
	}
}

@(private)
destroy_gpu_upload_memory :: proc(upload: ^Gpu_Upload_Memory) {
	unmap_gpu_upload_memory(upload)
	for list in ([2]^Gpu_Upload_List{&upload.constants, &upload.instances}) {
		for chunk in list.chunks do destroy_gpu_upload_chunk(chunk)
		delete(list.chunks)
	}
	upload^ = {}
}

@(private = "file")
destroy_gpu_upload_chunk :: proc(chunk: Gpu_Upload_Chunk) {
	if chunk.view != nil do mbi.gpu.core.DestroyDescriptor(chunk.view)
	mbi.gpu.core.DestroyBuffer(chunk.buffer)
}

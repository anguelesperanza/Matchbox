#+build windows, linux:android

package matchbox

/*
	GPU drawing (PC, through NRI)
	=============================
	render_item's draw: N4 of docs/nri_port_plan.md. What D3D11 set as separate states (depth, blend,
	rasterizer, input layout, shaders) is one pipeline here, made the first time a combination is drawn and kept.

	**Binding.** One pipeline layout serves every shader, built-in and game:
	- the constant blocks are root descriptors, root index = Block_Kind = the `b` register mbsc gives each block
	  (checked as each shader is loaded). Each draw's blocks are written into the frame's upload memory and bound by
	  offset, so no per-draw buffer or view is made
	- textures are descriptor set 0 (register space 1), t0..t7: the draw's texture at the shader's first texture, the
	  shadow map at t7 once the camera has drawn one, the emissive texture at t6, the ambient occlusion map at t5 once the
	  camera has drawn one, the normal texture at t4, and the white texture everywhere else, which leaves the colour
	  as it is when it is multiplied in
	- samplers are descriptor set 1 (register space 2), s0..s6 all the draw's Filter_Mode and Wrap_Mode, and s7 the shadow map's
	  comparison sampler always: a shader declaring s7 a SamplerComparisonState is never handed a plain one
	The spaces are what tools/mbsc/hlsl.odin's REGISTER_SPACES gives under dxc; fxc's DXBC has none and the D3D11
	backend reads flat registers, which is the same layout.

	**Descriptor sets** come from pools kept per frame in flight, reset when the frame comes round again, as the upload
	memory is. Sorting puts a texture's draws together, so a set is made when the texture changes, not per draw.
	A D3D12 descriptor pool is the descriptor heap the GPU reads, and only one can be bound, so each pool holds its
	own sampler sets rather than one shared pool holding them.
*/

import "core:encoding/endian"
import "core:mem"
import "core:strings"

import nri "nri"

// t0..t7 and s0..s7: the shadow map is t7 / s7 (shadow_nri.odin), so eight covers every register a shader uses
MAX_GPU_TEXTURE_REGISTERS :: 8
// The emissive texture's register, t6, where mbsc's light_emissive reads it (tools/mbsc/lighting.odin)
EMISSIVE_TEXTURE_REGISTER :: 6
// The normal texture's register, t4, where mbsc's light_normal_map reads it
NORMAL_TEXTURE_REGISTER :: 4

// The compiled stages of one shader for the API in use, and what meshes it draws. Part of Render_Pipeline
@(private)
Gpu_Program :: struct {
	vertex: []u8,
	fragment: []u8,
	vertex_entry: cstring,
	fragment_entry: cstring,
	file: []u8, // a game shader's bytecode file, which `vertex` and `fragment` point into; nil for the embedded built-ins
	lit: bool,
	skinned: bool,
	instanced: bool, // reads each copy's model, tint and uv rectangle from a second stream (instancing_nri.odin)
}

// Everything that makes one NRI pipeline differ from another
@(private)
Gpu_Pipeline_Key :: struct {
	program: ^Render_Pipeline,
	vertex_stride: u32,
	depth: Depth_Mode,
	blend: Blend_Mode,
	cull: Cull_Mode,
	lines: bool,
	color_format: nri.Format,
	depth_format: nri.Format,
	samples: u32,
	stencil: Stencil_Settings, // its reference zeroed: that is set per draw (CmdSetStencilReference), not made into pipelines
}

// Where a constant block was written this frame, for CmdSetRootDescriptor
@(private)
Gpu_Constant_Binding :: struct {
	view: ^nri.Descriptor,
	offset: u32,
	frame: u64, // the frame_index it was written in: upload memory is reused after that, so an older one is stale
}

@(private)
Gpu_Descriptor_Pool :: struct {
	pool: ^nri.DescriptorPool,
	texture_sets_used: u32,
	sampler_sets: [Filter_Mode][Wrap_Mode]^nri.DescriptorSet,
	sky_sampler_set: ^nri.DescriptorSet, // the skybox's sampler at s0 (skybox_nri.odin)
}

// What the draw path keeps, under mbi.gpu.draw
@(private)
Gpu_Draw_State :: struct {
	layout: ^nri.PipelineLayout,
	pipelines: map[Gpu_Pipeline_Key]^nri.Pipeline,
	depth: Depth_Mode, // set_render_state's, for the next draw
	blend: Blend_Mode,
	cull: Cull_Mode,
	stencil: Stencil_Settings,
	bound_pipeline: ^nri.Pipeline, // reset each frame
	constants: [Block_Kind]Gpu_Constant_Binding, // FRAME and LIGHTS per camera; RENDER, SKIN and the built-in's GAME per draw
	texture_set: ^nri.DescriptorSet, // the last one made, reused while the texture stays the same
	texture_set_view: ^nri.Descriptor,
	texture_set_slot: int,
	texture_set_shadow: ^nri.Descriptor, // the shadow map view at t7 in texture_set, or white
	texture_set_emissive: ^nri.Descriptor, // the emissive texture's view at t6, or white
	texture_set_occlusion: ^nri.Descriptor, // the ambient occlusion map's view at t5, or white
	texture_set_normal: ^nri.Descriptor, // the normal texture's view at t4, or white
	texture_set_game: [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor, // set_shader_texture's views in texture_set, by register
	pool_index: int, // into the frame's pools; -1 before the frame's first set
	pass: Gpu_Pass, // what is being drawn into (gpu_target_nri.odin)
	queued_instances: Gpu_Instance_Stream, // where camera_end wrote mbi.instances this pass, which instanced items draw from
	depth_instances: Gpu_Instance_Stream, // the opaque items' models, one per item, for the depth passes' runs (batch_nri.odin); count 0 before
}

/*Where an instanced draw's copies are: a vertex buffer in the frame's upload memory, and the copies from `offset` on*/
@(private)
Gpu_Instance_Stream :: struct {
	buffer: ^nri.Buffer,
	offset: u64,
	count: u32,
}

/*The layout, the built-in shaders and the descriptor pools' first set; made with the device*/
@(private)
create_gpu_draw_state :: proc() {
	gpu := &mbi.gpu
	// Every constant block is a root descriptor, which Vulkan makes a push descriptor. A GPU without
	// VK_KHR_push_descriptor (the Android emulator's, host or SwiftShader) reports 0 here, and NRI would call a null
	// vkCmdPushDescriptorSet at the first draw: stopping here says why instead of crashing there. Logged first, as a
	// panic's message goes to stderr, which is logcat on Android and not the log file
	if gpu.core.GetDeviceDesc(gpu.device).pipelineLayout.rootDescriptorMaxNum < len(Block_Kind) {
		message :: "This GPU cannot draw with Matchbox: its Vulkan has no VK_KHR_push_descriptor (NRI's root descriptors)"
		log_message(.Error, message)
		panic(message)
	}
	stages := nri.StageBits{.VERTEX_SHADER, .FRAGMENT_SHADER}
	root_descriptors: [Block_Kind]nri.RootDescriptorDesc
	for &root, kind in root_descriptors do root = {registerIndex = u32(kind), descriptorType = .CONSTANT_BUFFER, shaderStages = stages}
	texture_range := nri.DescriptorRangeDesc{baseRegisterIndex = 0, descriptorNum = MAX_GPU_TEXTURE_REGISTERS, descriptorType = .TEXTURE, shaderStages = stages}
	sampler_range := nri.DescriptorRangeDesc{baseRegisterIndex = 0, descriptorNum = MAX_GPU_TEXTURE_REGISTERS, descriptorType = .SAMPLER, shaderStages = stages}
	sets := [2]nri.DescriptorSetDesc{
		{registerSpace = 1, ranges = &texture_range, rangeNum = 1},
		{registerSpace = 2, ranges = &sampler_range, rangeNum = 1},
	}
	layout := nri.PipelineLayoutDesc{
		rootRegisterSpace = 0,
		rootDescriptors = &root_descriptors[Block_Kind(0)],
		rootDescriptorNum = len(Block_Kind),
		descriptorSets = &sets[0],
		descriptorSetNum = len(sets),
		shaderStages = stages,
	}
	ensure(gpu.core.CreatePipelineLayout(gpu.device, &layout, &gpu.draw.layout) == .SUCCESS, "Create pipeline layout failed")
	gpu.draw.pool_index = -1
	create_gpu_built_in_programs()
}

@(private)
destroy_gpu_draw_state :: proc() {
	gpu := &mbi.gpu
	// The built-ins first: destroying a program takes its pipelines out of the map, so what is left is game shaders'
	destroy_gpu_built_in_programs()
	// Made by the first target with mipmaps and kept for the device's life: it was only freed when the window's samples changed,
	// so every device that drew one leaked its two entry names
	destroy_gpu_program(&gpu.mipmap_program)
	for _, pipeline in gpu.draw.pipelines do gpu.core.DestroyPipeline(pipeline)
	delete(gpu.draw.pipelines)
	for &frame in gpu.frames {
		for pool in frame.descriptor_pools do gpu.core.DestroyDescriptorPool(pool.pool)
		delete(frame.descriptor_pools)
	}
	if gpu.draw.layout != nil do gpu.core.DestroyPipelineLayout(gpu.draw.layout)
	gpu.draw = {}
}

/*
	The five built-in shaders, from the bytecode mbsc writes next to each .pc.hlsl (decision 4). All three formats are
	embedded and the one for the API init got is used: which that is is only known at run time
*/
@(private = "file")
create_gpu_built_in_programs :: proc() {
	Built_In :: struct {
		pipeline: ^Render_Pipeline,
		reflection: string,
		bytecode: [3][]u8, // DXIL, DXBC, SPIR-V
		lit: bool,
		skinned: bool,
		instanced: bool,
	}
	built_ins := [?]Built_In{
		{&mbi.pipeline, #load("shaders/mesh.pc.refl", string), {#load("shaders/mesh.pc.dxil"), #load("shaders/mesh.pc.dxbc"), #load("shaders/mesh.pc.spv")}, false, false, false},
		{&mbi.lit_pipeline, #load("shaders/mesh_lit.pc.refl", string), {#load("shaders/mesh_lit.pc.dxil"), #load("shaders/mesh_lit.pc.dxbc"), #load("shaders/mesh_lit.pc.spv")}, true, false, false},
		{&mbi.vertex_lit_pipeline, #load("shaders/mesh_vertex_lit.pc.refl", string), {#load("shaders/mesh_vertex_lit.pc.dxil"), #load("shaders/mesh_vertex_lit.pc.dxbc"), #load("shaders/mesh_vertex_lit.pc.spv")}, true, false, false},
		{&mbi.skinned_pipeline, #load("shaders/mesh_skinned.pc.refl", string), {#load("shaders/mesh_skinned.pc.dxil"), #load("shaders/mesh_skinned.pc.dxbc"), #load("shaders/mesh_skinned.pc.spv")}, true, true, false},
		{&mbi.skinned_lit_pipeline, #load("shaders/mesh_skinned_lit.pc.refl", string), {#load("shaders/mesh_skinned_lit.pc.dxil"), #load("shaders/mesh_skinned_lit.pc.dxbc"), #load("shaders/mesh_skinned_lit.pc.spv")}, true, true, false},
		{&mbi.instanced_pipeline, #load("shaders/mesh_instanced.pc.refl", string), {#load("shaders/mesh_instanced.pc.dxil"), #load("shaders/mesh_instanced.pc.dxbc"), #load("shaders/mesh_instanced.pc.spv")}, false, false, true},
		{&mbi.lit_instanced_pipeline, #load("shaders/mesh_lit_instanced.pc.refl", string), {#load("shaders/mesh_lit_instanced.pc.dxil"), #load("shaders/mesh_lit_instanced.pc.dxbc"), #load("shaders/mesh_lit_instanced.pc.spv")}, true, false, true},
		{&mbi.vertex_lit_instanced_pipeline, #load("shaders/mesh_vertex_lit_instanced.pc.refl", string), {#load("shaders/mesh_vertex_lit_instanced.pc.dxil"), #load("shaders/mesh_vertex_lit_instanced.pc.dxbc"), #load("shaders/mesh_vertex_lit_instanced.pc.spv")}, true, false, true},
	}
	format := get_gpu_bytecode_format()
	for built_in in built_ins {
		message := create_gpu_program(built_in.pipeline, built_in.reflection, built_in.bytecode[format - 1], built_in.lit, built_in.skinned, built_in.instanced)
		ensure(message == "", message)
	}
	// As create_pipeline: the game block is mesh.mbs's alone, set by set_shader_value
	ensure(!mbi.lit_pipeline.reflection.blocks[.GAME].present, "mesh_lit.mbs declares game uniforms, which set_shader_value can't reach")
	ensure(!mbi.vertex_lit_pipeline.reflection.blocks[.GAME].present, "mesh_vertex_lit.mbs declares game uniforms, which set_shader_value can't reach")
	if game := mbi.pipeline.reflection.blocks[.GAME]; game.present {
		mbi.game_shadow = make([]byte, game.size)
		mbi.game_dirty = true
	}
}

@(private = "file")
destroy_gpu_built_in_programs :: proc() {
	for pipeline in ([?]^Render_Pipeline{&mbi.pipeline, &mbi.lit_pipeline, &mbi.vertex_lit_pipeline, &mbi.skinned_pipeline, &mbi.skinned_lit_pipeline, &mbi.instanced_pipeline, &mbi.lit_instanced_pipeline, &mbi.vertex_lit_instanced_pipeline}) {
		destroy_gpu_program(pipeline)
	}
	delete(mbi.game_shadow)
	mbi.game_shadow = nil
}

/*The MBBC format number (tools/mbsc/bytecode.odin) the API in use reads: 1 DXIL, 2 DXBC, 3 SPIR-V*/
@(private)
get_gpu_bytecode_format :: proc() -> int {
	#partial switch mbi.gpu.api {
	case .D3D12: return 1
	case .D3D11: return 2
	case .VK: return 3
	}
	panic("no bytecode for this graphics API")
}

/*The bytecode file's extension for the API in use, for a game shader's file*/
@(private)
get_gpu_bytecode_extension :: proc() -> string {
	extensions := [3]string{".pc.dxil", ".pc.dxbc", ".pc.spv"}
	return extensions[get_gpu_bytecode_format() - 1]
}

/*
	Fills `pipeline` from a reflection and an MBBC file. The file is read in place: `pipeline.gpu.vertex` and
	`fragment` point into `bytecode`, which must outlive it. `message` is empty, or what is wrong
*/
@(private)
create_gpu_program :: proc(pipeline: ^Render_Pipeline, reflection_text: string, bytecode: []u8, lit, skinned: bool, instanced := false) -> (message: string) {
	ok: bool
	pipeline.reflection, ok, message = parse_reflection(reflection_text)
	if !ok do return
	message = check_engine_blocks(&pipeline.reflection)
	if message != "" {
		destroy_reflection(&pipeline.reflection)
		return
	}
	for block, kind in pipeline.reflection.blocks {
		if block.present && block.register != int(kind) {
			destroy_reflection(&pipeline.reflection)
			return "the shader's blocks are not at the registers the engine binds them to: generate it again with this mbsc"
		}
	}
	for texture in pipeline.reflection.textures {
		if texture.slot >= MAX_GPU_TEXTURE_REGISTERS {
			destroy_reflection(&pipeline.reflection)
			return "the shader declares more textures than the engine binds"
		}
	}
	vertex_name, fragment_name: string
	pipeline.gpu.vertex, pipeline.gpu.fragment, vertex_name, fragment_name, message = decode_gpu_bytecode(bytecode)
	if message != "" {
		destroy_reflection(&pipeline.reflection)
		return
	}
	pipeline.gpu.vertex_entry = strings.clone_to_cstring(vertex_name)
	pipeline.gpu.fragment_entry = strings.clone_to_cstring(fragment_name)
	pipeline.gpu.lit = lit
	pipeline.gpu.skinned = skinned
	pipeline.gpu.instanced = instanced
	return ""
}

/*Frees a program and retires every pipeline made from it*/
@(private)
destroy_gpu_program :: proc(pipeline: ^Render_Pipeline) {
	gpu := &mbi.gpu
	for key, made in gpu.draw.pipelines {
		if key.program == pipeline {
			retire_gpu_object({object = made})
			delete_key(&gpu.draw.pipelines, key)
		}
	}
	destroy_reflection(&pipeline.reflection)
	delete(pipeline.gpu.vertex_entry)
	delete(pipeline.gpu.fragment_entry)
	delete(pipeline.gpu.file)
	pipeline^ = {}
}

/*
	The vertex and fragment stages of an MBBC file (tools/mbsc/bytecode.odin writes it): "MBBC", version, format, the
	four Vulkan shifts, then the entries. A file with two fragment entries (the skybox's) is asked for one by name. The format has to be the API's and, for SPIR-V, the shifts the ones the device
	was made with, or the shader would read its resources from the wrong bindings
*/
@(private)
decode_gpu_bytecode :: proc(data: []u8, wanted_fragment := "") -> (vertex, fragment: []u8, vertex_name, fragment_name: string, message: string) {
	position := 0
	read :: proc(data: []u8, position: ^int) -> (value: u32, ok: bool) {
		if position^ + 4 > len(data) do return 0, false
		value = endian.unchecked_get_u32le(data[position^:])
		position^ += 4
		return value, true
	}
	if len(data) < 4 || string(data[:4]) != "MBBC" do return nil, nil, "", "", "not a bytecode file (mbsc --emit-bytecode writes one)"
	position = 4
	header: [7]u32
	for &word in header {
		ok: bool
		if word, ok = read(data, &position); !ok do return nil, nil, "", "", "the bytecode file is cut short"
	}
	if header[0] != 1 do return nil, nil, "", "", "the bytecode file is a version this engine does not read"
	if int(header[1]) != get_gpu_bytecode_format() do return nil, nil, "", "", "the bytecode is for another graphics API"
	if header[1] == 3 {
		offsets := mbi.gpu_settings.vulkan_binding_offsets
		if header[2] != offsets.sRegister || header[3] != offsets.tRegister || header[4] != offsets.bRegister || header[5] != offsets.uRegister {
			return nil, nil, "", "", "the SPIR-V was compiled with Vulkan binding shifts other than the engine's"
		}
	}
	for _ in 0 ..< header[6] {
		stage, name_length, code_size: u32
		ok: bool
		if stage, ok = read(data, &position); !ok do break
		if name_length, ok = read(data, &position); !ok do break
		if position + int(name_length) > len(data) do break
		name := string(data[position:][:name_length])
		position += (int(name_length) + 3) / 4 * 4
		if code_size, ok = read(data, &position); !ok do break
		if position + int(code_size) > len(data) do break
		code := data[position:][:code_size]
		position += (int(code_size) + 3) / 4 * 4
		switch stage {
		case 1: vertex, vertex_name = code, name
		case 2: if wanted_fragment == "" || name == wanted_fragment do fragment, fragment_name = code, name
		}
	}
	if vertex == nil || fragment == nil do return nil, nil, "", "", "the bytecode file lacks a vertex or a fragment stage"
	return
}

/*The pipeline for `key`, made on first use*/
@(private)
get_gpu_pipeline :: proc(key: Gpu_Pipeline_Key) -> ^nri.Pipeline {
	gpu := &mbi.gpu
	if made, found := gpu.draw.pipelines[key]; found do return made
	program := &key.program.gpu
	reflection := &key.program.reflection

	attributes := make([]nri.VertexAttributeDesc, len(reflection.attributes), context.temp_allocator)
	for attribute, index in reflection.attributes {
		found, message := find_vertex_attribute(attribute, program.lit, program.skinned, program.instanced)
		ensure(message == "", message)
		attributes[index] = {
			// The semantic is the attribute's name, as mbsc writes it; Vulkan's location is its place in the input struct,
			// which is the reflection's order
			d3d = {semanticName = strings.clone_to_cstring(attribute.name, context.temp_allocator)},
			vk = {location = u32(index)},
			offset = found.offset,
			format = found.format,
			streamIndex = 1 if found.instance else 0,
		}
	}
	// An instanced program's copies are the second stream, stepped once a copy rather than once a vertex
	streams := [2]nri.VertexStreamDesc{
		{bindingSlot = 0, stepRate = .PER_VERTEX, stride = u16(key.vertex_stride)},
		{bindingSlot = 1, stepRate = .PER_INSTANCE, stride = size_of(Render_Instance)},
	}
	vertex_input := nri.VertexInputDesc{attributes = raw_data(attributes), attributeNum = u8(len(attributes)), streams = &streams[0], streamNum = 2 if program.instanced else 1}
	// The skybox makes its triangle from the vertex index and reads no buffer
	vertex_input_pointer: ^nri.VertexInputDesc = &vertex_input if key.vertex_stride > 0 else nil

	color := nri.ColorAttachmentDesc{format = key.color_format, colorWriteMask = nri.COLORWRITEBITS_RGBA}
	color.blendEnabled = key.blend != .NONE
	// Alpha is coverage where it is kept: what a render target drawn over something else later is blended by
	switch key.blend {
	case .NONE:
	case .ALPHA:
		color.colorBlend = {srcFactor = .SRC_ALPHA, dstFactor = .ONE_MINUS_SRC_ALPHA, op = .ADD}
		color.alphaBlend = {srcFactor = .ONE, dstFactor = .ONE_MINUS_SRC_ALPHA, op = .ADD}
	case .ADDITIVE:
		color.colorBlend = {srcFactor = .SRC_ALPHA, dstFactor = .ONE, op = .ADD}
		color.alphaBlend = {srcFactor = .ONE, dstFactor = .ONE, op = .ADD}
	case .MULTIPLY:
		// The source's alpha is left out: weighing it in needs the colour premultiplied (dst * (src * a + 1 - a)), which the
		// shaders do not output. The destination's alpha stays, as shading changes no coverage
		color.colorBlend = {srcFactor = .DST_COLOR, dstFactor = .ZERO, op = .ADD}
		color.alphaBlend = {srcFactor = .ZERO, dstFactor = .ONE, op = .ADD}
	case .PREMULTIPLIED:
		color.colorBlend = {srcFactor = .ONE, dstFactor = .ONE_MINUS_SRC_ALPHA, op = .ADD}
		color.alphaBlend = {srcFactor = .ONE, dstFactor = .ONE_MINUS_SRC_ALPHA, op = .ADD}
	}
	if key.stencil.hide_color do color.colorWriteMask = {}
	depth := [Depth_Mode]nri.DepthAttachmentDesc{
		.OPAQUE = {compareOp = .LESS, write = true},
		.TRANSPARENT = {compareOp = .LESS, write = false},
		.DISABLED = {compareOp = .ALWAYS, write = false},
	}
	depth_state := depth[key.depth]
	if key.depth_format == .UNKNOWN do depth_state = {} // a no_depth target: nothing to test against
	stencil_state: nri.StencilAttachmentDesc
	if is_stencil_used(key.stencil) {
		compares := [Stencil_Compare]nri.CompareOp{.ALWAYS = .ALWAYS, .NEVER = .NEVER, .EQUAL = .EQUAL, .NOT_EQUAL = .NOT_EQUAL, .LESS = .LESS, .LESS_EQUAL = .LESS_EQUAL, .GREATER = .GREATER, .GREATER_EQUAL = .GREATER_EQUAL}
		operations := [Stencil_Operation]nri.StencilOp{.KEEP = .KEEP, .REPLACE = .REPLACE, .ZERO = .ZERO, .INCREMENT = .INCREMENT_AND_CLAMP, .DECREMENT = .DECREMENT_AND_CLAMP, .INVERT = .INVERT}
		// Both faces alike: sprites and two-sided parts show their backs, and a mask should not care which way it was wound
		face := nri.StencilDesc{compareOp = compares[key.stencil.compare], failOp = .KEEP, passOp = operations[key.stencil.operation], depthFailOp = .KEEP, writeMask = 0xFF, compareMask = 0xFF}
		stencil_state = {front = face, back = face}
	}
	multisample := nri.MultisampleDesc{sampleMask = max(u32), sampleNum = nri.Sample_t(key.samples)}
	// A pass with no colour (the shadow map) runs the vertex stage alone: depth is all it wants, written without shading
	color_count: u32 = 1 if key.color_format != .UNKNOWN else 0
	shaders := [2]nri.ShaderDesc{
		{stage = {.VERTEX_SHADER}, bytecode = raw_data(program.vertex), size = u64(len(program.vertex)), entryPointName = program.vertex_entry},
		{stage = {.FRAGMENT_SHADER}, bytecode = raw_data(program.fragment), size = u64(len(program.fragment)), entryPointName = program.fragment_entry},
	}
	culls := [Cull_Mode]nri.CullMode{.BACK = .BACK, .NONE = .NONE, .FRONT = .FRONT}
	description := nri.GraphicsPipelineDesc{
		pipelineLayout = gpu.draw.layout,
		vertexInput = vertex_input_pointer,
		inputAssembly = {topology = .LINE_LIST if key.lines else .TRIANGLE_LIST},
		// Counter-clockwise is the front, as the D3D11 path's FrontCounterClockwise
		rasterization = {fillMode = .SOLID, cullMode = culls[key.cull], frontCounterClockwise = true},
		multisample = &multisample,
		outputMerger = {colors = &color, colorNum = color_count, depth = depth_state, stencil = stencil_state, depthStencilFormat = key.depth_format},
		shaders = &shaders[0],
		shaderNum = 1 + color_count,
	}
	made: ^nri.Pipeline
	ensure(gpu.core.CreateGraphicsPipeline(gpu.device, &description, &made) == .SUCCESS, "Create pipeline failed")
	gpu.draw.pipelines[key] = made
	return made
}

/*Whether a draw reads or writes the stencil at all: comparing ALWAYS and keeping is the same as no stencil*/
@(private)
is_stencil_used :: proc(stencil: Stencil_Settings) -> bool {
	return stencil.compare != .ALWAYS || stencil.operation != .KEEP
}

/*Whether a depth format has a stencil plane*/
@(private)
is_gpu_stencil_format :: proc(format: nri.Format) -> bool {
	return format == .D32_SFLOAT_S8_UINT || format == .D24_UNORM_S8_UINT
}

/*Called by begin_gpu_frame once recording has begun: the layout, and a fresh start for the frame's descriptor sets*/
@(private)
begin_gpu_draws :: proc(frame: ^Gpu_Frame) {
	gpu := &mbi.gpu
	for pool in frame.descriptor_pools do gpu.core.ResetDescriptorPool(pool.pool)
	for &pool in frame.descriptor_pools {
		pool.texture_sets_used = 0
		allocate_gpu_sampler_sets(&pool)
	}
	gpu.draw.pool_index = -1
	gpu.draw.texture_set = nil
	gpu.draw.bound_pipeline = nil
	command_buffer := gpu.recording.command_buffer
	gpu.core.CmdSetPipelineLayout(command_buffer, .GRAPHICS, gpu.draw.layout)
}

/*
	After a read-back started a new command buffer mid-frame: the layout and descriptor pool again, before the pass is
	reopened. The frame's descriptor sets and upload memory are kept, so what camera_start wrote is still bound by its offset
*/
@(private)
resume_gpu_draws :: proc() {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	gpu.draw.bound_pipeline = nil
	gpu.core.CmdSetPipelineLayout(command_buffer, .GRAPHICS, gpu.draw.layout)
	if gpu.draw.pool_index >= 0 do gpu.core.CmdSetDescriptorPool(command_buffer, frame.descriptor_pools[gpu.draw.pool_index].pool)
}

/*Writes `size` bytes into the frame's upload memory, where a constant buffer may start, and says where for binding*/
@(private)
write_gpu_constants :: proc(data: rawptr, size: int) -> Gpu_Constant_Binding {
	gpu := &mbi.gpu
	allocation := allocate_gpu_upload(&gpu.frames[gpu.frame_index % MAX_GPU_FRAMES].upload, u64(size))
	mem.copy(allocation.memory, data, size)
	return {view = allocation.view, offset = u32(allocation.offset), frame = gpu.frame_index}
}

/*set_scissor's work: the scissor of the draws that follow*/
@(private)
set_gpu_scissor :: proc(rectangle: [4]i32) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	scissor := nri.Rect{x = i16(rectangle[0]), y = i16(rectangle[1]), width = nri.Dim_t(max(rectangle[2] - rectangle[0], 0)), height = nri.Dim_t(max(rectangle[3] - rectangle[1], 0))}
	gpu.core.CmdSetScissors(gpu.recording.command_buffer, &scissor, 1)
}

/*
	render_item's draw: the shader choose_render_pipeline picks, then one pipeline, the blocks, the texture and the draw.
	`program` overrides the choice: the shadow pass draws every caster with the unlit shader's vertex stage. Given
	`instances`, it draws that many copies of the item's mesh, each placed, tinted and mapped as the stream says, through
	the instanced shader that stands for the one chosen; render_mesh_instanced's items find their copies themselves
*/
@(private)
render_gpu_item :: proc(item: Render_Item, program: ^Render_Pipeline = nil, instances: Gpu_Instance_Stream = {}) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	command_buffer := gpu.recording.command_buffer
	pipeline, custom := choose_render_pipeline(item)
	if program != nil do pipeline, custom = program, nil
	instances := instances
	if item.instance_count > 0 {
		instances = gpu.draw.queued_instances
		instances.offset += u64(item.instance_offset * size_of(Render_Instance))
		instances.count = u32(item.instance_count)
	}
	if instances.count > 0 {
		// A game shader has no instanced form, so its copies are drawn by the built-in it stands in for (render_mesh_instanced says so)
		pipeline, custom = get_instanced_pipeline(pipeline), nil
		ensure(pipeline != nil, "an instanced draw with no instanced shader to draw it")
	}

	stride: u32 = size_of(Lit_Vertex) if item.mesh.lit else size_of(Vertex)
	if item.mesh.skinned do stride = size_of(Skinned_Vertex)
	pass := &gpu.draw.pass
	key := Gpu_Pipeline_Key{
		program = pipeline,
		vertex_stride = stride,
		depth = gpu.draw.depth,
		blend = gpu.draw.blend,
		cull = gpu.draw.cull,
		lines = item.mesh.lines,
		color_format = pass.color_format,
		depth_format = pass.depth_format,
		samples = pass.samples,
	}
	// Only a depth buffer with a stencil plane has one to test (the shadow map and a no_depth target do not); hide_color holds without
	key.stencil = {hide_color = gpu.draw.stencil.hide_color}
	if is_gpu_stencil_format(pass.depth_format) do key.stencil = {compare = gpu.draw.stencil.compare, operation = gpu.draw.stencil.operation, hide_color = gpu.draw.stencil.hide_color}
	made := get_gpu_pipeline(key)
	if made != gpu.draw.bound_pipeline {
		gpu.core.CmdSetPipeline(command_buffer, made)
		gpu.draw.bound_pipeline = made
	}
	if is_stencil_used(key.stencil) do gpu.core.CmdSetStencilReference(command_buffer, gpu.draw.stencil.reference, gpu.draw.stencil.reference)

	// The blocks this draw writes; FRAME and LIGHTS were written for the camera
	constants := &gpu.draw.constants
	render := Render_Constants{
		model = item.model,
		tint = item.tint,
		uv_rectangle = item.uv_rectangle,
		alpha_cutoff = item.alpha_cutoff,
		shininess = item.material.shininess,
		specular_strength = item.material.specular_strength,
		fade = item.fade,
	}
	emissive := calculate_linear_color({item.material.emissive.r, item.material.emissive.g, item.material.emissive.b, 0})
	render.emissive = {emissive.r, emissive.g, emissive.b, 0}
	// No normal texture leans nothing: white is bound at t4 then, and a scale of 0 keeps (1, 1, 1) straight out
	if item.normal_texture.gpu_view != nil do render.normal_scale = item.normal_scale
	if pipeline.reflection.blocks[.RENDER].present do constants[.RENDER] = write_gpu_constants(&render, size_of(Render_Constants))
	if item.mesh.skinned && pipeline.reflection.blocks[.SKIN].present {
		rows := get_skin_rows(item)
		constants[.SKIN] = write_gpu_constants(raw_data(rows), len(rows) * size_of([4]f32))
	}
	if pipeline.reflection.blocks[.GAME].present {
		// The values as the item was queued, when they are its shader's: the game shader drawing it, or the built-in for an item queued
		// with none. An item whose game shader leaves its mesh to the built-in reads the built-in's as they are now
		if item.shader_values > 0 && (custom != nil || item.shader.data == nil) {
			constants[.GAME] = get_gpu_shader_values(item)
		} else if custom != nil {
			if custom.game_dirty || custom.gpu_game_constants.frame != gpu.frame_index || custom.gpu_game_constants.view == nil {
				custom.gpu_game_constants = write_gpu_constants(raw_data(custom.game_shadow), len(custom.game_shadow))
				custom.game_dirty = false
			}
			constants[.GAME] = custom.gpu_game_constants
		} else {
			if mbi.game_dirty || mbi.gpu_game_constants.frame != gpu.frame_index || mbi.gpu_game_constants.view == nil {
				mbi.gpu_game_constants = write_gpu_constants(raw_data(mbi.game_shadow), len(mbi.game_shadow))
				mbi.game_dirty = false
			}
			constants[.GAME] = mbi.gpu_game_constants
		}
	}
	for block, kind in pipeline.reflection.blocks {
		if !block.present do continue
		binding := constants[kind]
		ensure(binding.view != nil && binding.frame == gpu.frame_index, "A shader reads a constant block nothing wrote this frame")
		gpu.core.CmdSetRootDescriptor(command_buffer, &{rootDescriptorIndex = u32(kind), descriptor = binding.view, offset = binding.offset, bindPoint = .GRAPHICS})
	}

	// The draw's texture at the shader's first texture register; white wherever else
	texture_view := item.texture.gpu_view if item.texture.gpu_view != nil else gpu.white_texture.gpu_view
	slot := pipeline.reflection.textures[0].slot if len(pipeline.reflection.textures) > 0 else 0
	emissive_view := item.emissive_texture.gpu_view if item.emissive_texture.gpu_view != nil else gpu.white_texture.gpu_view
	// A game shader's own textures, as they were when the item was queued; an instanced or shadow draw has no game shader to read them
	game_views: [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor
	if custom != nil && item.shader_textures > 0 do game_views = mbi.shader_texture_sets[item.shader_textures - 1]
	pool := get_gpu_texture_set(texture_view, slot, get_gpu_shadow_view(), emissive_view, get_gpu_occlusion_view(), game_views, item.normal_texture.gpu_view)
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 0, descriptorSet = gpu.draw.texture_set, bindPoint = .GRAPHICS})
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 1, descriptorSet = pool.sampler_sets[item.texture.filter][item.texture.wrap], bindPoint = .GRAPHICS})

	buffers := item.mesh.gpu
	vertex_buffers := [2]nri.VertexBufferDesc{
		{buffer = buffers.vertex_buffer, stride = stride},
		{buffer = instances.buffer, offset = instances.offset, stride = size_of(Render_Instance)},
	}
	gpu.core.CmdSetVertexBuffers(command_buffer, 0, &vertex_buffers[0], 2 if instances.count > 0 else 1)
	gpu.core.CmdSetIndexBuffer(command_buffer, buffers.index_buffer, 0, .UINT32 if buffers.wide_indices else .UINT16)
	gpu.core.CmdDrawIndexed(command_buffer, &{indexNum = buffers.index_count, instanceNum = max(instances.count, 1)})
	mbi.draw_count += 1
}

/*
	Leaves gpu.draw.texture_set holding `view` at `slot`, `shadow` at the shadow map's register, `emissive` (if given) at t6, `occlusion` (if
	given) at t5, `normal` (if given) at t4, a game shader's own textures (`game`, by register, nil for none) and white elsewhere,
	making one if the last one differs, and returns the pool it came from (whose sampler sets go with it)
*/
@(private)
get_gpu_texture_set :: proc(view: ^nri.Descriptor, slot: int, shadow: ^nri.Descriptor, emissive: ^nri.Descriptor = nil, occlusion: ^nri.Descriptor = nil, game: [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor = {}, normal: ^nri.Descriptor = nil) -> ^Gpu_Descriptor_Pool {
	gpu := &mbi.gpu
	frame := &gpu.frames[gpu.frame_index % MAX_GPU_FRAMES]
	if gpu.draw.texture_set != nil && gpu.draw.texture_set_view == view && gpu.draw.texture_set_slot == slot && gpu.draw.texture_set_shadow == shadow && gpu.draw.texture_set_emissive == emissive && gpu.draw.texture_set_occlusion == occlusion && gpu.draw.texture_set_normal == normal && gpu.draw.texture_set_game == game {
		return &frame.descriptor_pools[gpu.draw.pool_index]
	}
	capacity := mbi.gpu_settings.texture_sets_per_pool
	if gpu.draw.pool_index < 0 || frame.descriptor_pools[gpu.draw.pool_index].texture_sets_used == capacity {
		gpu.draw.pool_index += 1
		if gpu.draw.pool_index == len(frame.descriptor_pools) do append(&frame.descriptor_pools, create_gpu_descriptor_pool())
		// The pool is the heap the GPU reads descriptors from (D3D12), so a new one has to be bound
		gpu.core.CmdSetDescriptorPool(gpu.recording.command_buffer, frame.descriptor_pools[gpu.draw.pool_index].pool)
	}
	pool := &frame.descriptor_pools[gpu.draw.pool_index]
	set: ^nri.DescriptorSet
	ensure(gpu.core.AllocateDescriptorSets(pool.pool, gpu.draw.layout, 0, &set, 1, 0) == .SUCCESS, "Allocate texture descriptor set failed")
	pool.texture_sets_used += 1
	views: [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor
	for &each in views do each = gpu.white_texture.gpu_view
	views[SHADOW_MAP_REGISTER] = shadow
	if emissive != nil do views[EMISSIVE_TEXTURE_REGISTER] = emissive
	if occlusion != nil do views[OCCLUSION_TEXTURE_REGISTER] = occlusion
	if normal != nil do views[NORMAL_TEXTURE_REGISTER] = normal
	views[slot] = view // last: a game shader's own texture at t6 wins over the emissive one it then can't be reading
	// set_shader_texture refuses the draw's own register, so these never cover `view`
	for each, register in game do if each != nil do views[register] = each
	update := nri.UpdateDescriptorRangeDesc{descriptorSet = set, rangeIndex = 0, descriptors = &views[0], descriptorNum = len(views)}
	gpu.core.UpdateDescriptorRanges(&update, 1)
	gpu.draw.texture_set = set
	gpu.draw.texture_set_view = view
	gpu.draw.texture_set_slot = slot
	gpu.draw.texture_set_shadow = shadow
	gpu.draw.texture_set_emissive = emissive
	gpu.draw.texture_set_occlusion = occlusion
	gpu.draw.texture_set_normal = normal
	gpu.draw.texture_set_game = game
	return pool
}

@(private = "file")
create_gpu_descriptor_pool :: proc() -> (pool: Gpu_Descriptor_Pool) {
	gpu := &mbi.gpu
	sets := mbi.gpu_settings.texture_sets_per_pool
	description := nri.DescriptorPoolDesc{
		descriptorSetMaxNum = sets + len(Filter_Mode) * len(Wrap_Mode) + 1,
		samplerMaxNum = (len(Filter_Mode) * len(Wrap_Mode) + 1) * MAX_GPU_TEXTURE_REGISTERS,
		textureMaxNum = sets * MAX_GPU_TEXTURE_REGISTERS,
	}
	ensure(gpu.core.CreateDescriptorPool(gpu.device, &description, &pool.pool) == .SUCCESS, "Create descriptor pool failed")
	allocate_gpu_sampler_sets(&pool)
	return
}

/*
	A pool's sampler sets: one per Filter_Mode and Wrap_Mode, and the sky's, each that sampler at every register but the shadow map's
	comparison sampler at s7. Again after each reset, which frees them
*/
@(private = "file")
allocate_gpu_sampler_sets :: proc(pool: ^Gpu_Descriptor_Pool) {
	gpu := &mbi.gpu
	allocate :: proc(pool: ^Gpu_Descriptor_Pool, sampler: ^nri.Descriptor) -> (set: ^nri.DescriptorSet) {
		gpu := &mbi.gpu
		ensure(gpu.core.AllocateDescriptorSets(pool.pool, gpu.draw.layout, 1, &set, 1, 0) == .SUCCESS, "Allocate sampler descriptor set failed")
		samplers: [MAX_GPU_TEXTURE_REGISTERS]^nri.Descriptor
		for &each in samplers do each = sampler
		samplers[SHADOW_MAP_REGISTER] = gpu.shadow_sampler
		update := nri.UpdateDescriptorRangeDesc{descriptorSet = set, rangeIndex = 0, descriptors = &samplers[0], descriptorNum = len(samplers)}
		gpu.core.UpdateDescriptorRanges(&update, 1)
		return
	}
	for mode in Filter_Mode do for wrap in Wrap_Mode do pool.sampler_sets[mode][wrap] = allocate(pool, gpu.samplers[mode][wrap])
	pool.sky_sampler_set = allocate(pool, gpu.sky_sampler)
}

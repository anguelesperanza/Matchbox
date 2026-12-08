#+build windows

package matchbox

import "core:math/linalg"
import "core:strings"

import nri "nri"

/*
	Screen-space ambient occlusion (PC; Lighting_Settings.ambient_occlusion). At the top of camera_end, before anything lit is drawn:
	  - a depth-only pass of the camera's opaque things, into a depth map of its own at the camera's size. The camera's own depth buffer is
	    not ready yet (nothing is drawn into it until after this) and may be multisampled, which a shader cannot Load from on D3D11
	  - shaders/ambient_occlusion.pc.hlsl's two screen passes: the occlusion, then a blur
	The lit shaders read the result at t5 (mbsc's mbs_light_occlusion) and darken only the ambient with it.
	The depth pass draws every caster with the unlit shader's vertex stage, as the shadow atlas does, the skinned shader's for a skinned
	mesh: a game shader that moves its vertices is seen where its mesh is, not where it draws it
*/
Ambient_Occlusion_Map :: struct {
	gpu_depth:^nri.Texture,
	gpu_depth_attachment:^nri.Descriptor,
	gpu_depth_view:^nri.Descriptor,
	gpu_raw:^nri.Texture, // the occlusion pass's output, R8
	gpu_raw_attachment:^nri.Descriptor,
	gpu_raw_view:^nri.Descriptor,
	gpu_blurred:^nri.Texture, // the blur's, which the lit shaders read
	gpu_blurred_attachment:^nri.Descriptor,
	gpu_blurred_view:^nri.Descriptor,
	size:[2]u32,
	rendered:bool, // whether this camera's map is in place, so a lit draw binds it
	gpu_occlusion:Render_Pipeline,
	gpu_blur:Render_Pipeline,
	gpu_ready:bool,
}

// Where the lit shaders read the map, as mbsc declares it; the blur reads the depth there too
OCCLUSION_TEXTURE_REGISTER :: 5

// Matches occlusion_block in shaders/ambient_occlusion.pc.hlsl
@(private = "file")
Occlusion_Constants :: struct {
	inverse:[4][4]f32, // rows
	projection:[3][4]f32, // the x, y and w rows
	settings:[4]f32,
}
#assert(size_of(Occlusion_Constants) == 128)

/*Whether the camera being drawn gets a map: lighting and the setting on, and a 3D camera (a screen pass has no depth to work from)*/
@(private)
is_ambient_occlusion_drawn :: proc() -> bool {
	settings := mbi.lighting.settings
	return settings.enabled && settings.ambient_occlusion.enabled && !mbi.screen_pass
}

/*
	The lights block's projection rows and occlusion row for this camera: the projection is what camera_start set, the view undone, and
	the size the pass the camera draws into, which is what the map is made at
*/
@(private)
set_occlusion_rows :: proc(block:^Lights_Block) {
	if !is_ambient_occlusion_drawn() do return
	projection := mbi.camera_view_projection * linalg.inverse(mbi.view)
	block.eye_to_clip_x = {projection[0, 0], projection[0, 1], projection[0, 2], projection[0, 3]}
	block.eye_to_clip_y = {projection[1, 0], projection[1, 1], projection[1, 2], projection[1, 3]}
	block.eye_to_clip_w = {projection[3, 0], projection[3, 1], projection[3, 2], projection[3, 3]}
	size := mbi.gpu.draw.pass.size
	block.occlusion_parameters = {1, f32(size[0]), f32(size[1]), 0}
}

/*Draws this camera's map when it gets one. Like the shadow atlas, the camera's pass is ended and reopened around it*/
@(private)
render_ambient_occlusion :: proc() {
	occlusion := &mbi.ambient_occlusion
	occlusion.rendered = false
	gpu := &mbi.gpu
	if !is_ambient_occlusion_drawn() || !gpu.recording.active do return
	camera_pass := gpu.draw.pass
	size := camera_pass.size
	if occlusion.gpu_depth == nil || occlusion.size != size {
		destroy_ambient_occlusion_map()
		create_ambient_occlusion_map(size)
	}
	if !occlusion.gpu_ready do create_gpu_occlusion_programs()
	end_gpu_pass()

	// The depth of the opaque things, as the camera sees them
	record_gpu_texture_barrier(occlusion.gpu_depth, get_gpu_sampled_state(), get_gpu_depth_attachment_state())
	depth_pass := Gpu_Pass{depth = {texture = occlusion.gpu_depth, view = occlusion.gpu_depth_attachment}, size = size, depth_format = mbi.gpu_settings.depth_format, samples = 1}
	begin_gpu_pass(depth_pass, [4]f32{})
	draws := mbi.draw_count
	for item in mbi.opaque_items {
		if item.mesh.lines do continue
		set_render_state(.OPAQUE, .NONE, item.cull)
		render_gpu_item(item, &mbi.skinned_pipeline if item.mesh.skinned else &mbi.pipeline)
	}
	mbi.draw_count = draws // not the game's draws
	end_gpu_pass()
	record_gpu_texture_barrier(occlusion.gpu_depth, get_gpu_depth_attachment_state(), get_gpu_sampled_state())

	settings := get_ambient_occlusion_settings(mbi.lighting.settings.ambient_occlusion)
	projection := mbi.camera_view_projection * linalg.inverse(mbi.view)
	inverse := linalg.inverse(projection)
	constants := Occlusion_Constants{settings = {settings.radius, settings.strength, f32(size[0]), f32(size[1])}}
	for row in 0 ..< 4 do constants.inverse[row] = {inverse[row, 0], inverse[row, 1], inverse[row, 2], inverse[row, 3]}
	for row, index in ([3]int{0, 1, 3}) do constants.projection[index] = {projection[row, 0], projection[row, 1], projection[row, 2], projection[row, 3]}

	render_occlusion_pass(&occlusion.gpu_occlusion, &constants, occlusion.gpu_raw, occlusion.gpu_raw_attachment, occlusion.gpu_depth_view, nil, size)
	render_occlusion_pass(&occlusion.gpu_blur, &constants, occlusion.gpu_blurred, occlusion.gpu_blurred_attachment, occlusion.gpu_raw_view, occlusion.gpu_depth_view, size)

	begin_gpu_pass(camera_pass, nil)
	set_frame_constants(mbi.camera_view_projection, mbi.view)
	set_render_state(.OPAQUE, .NONE, .BACK) // the state a pass begins with, which the skybox that is drawn next relies on
	occlusion.rendered = true
}

/*One screen pass into `output`: `source` at t0, `depth` (if any) at t5, the constants at b0*/
@(private = "file")
render_occlusion_pass :: proc(program:^Render_Pipeline, constants:^Occlusion_Constants, output:^nri.Texture, attachment, source, depth:^nri.Descriptor, size:[2]u32) {
	gpu := &mbi.gpu
	command_buffer := gpu.recording.command_buffer
	record_gpu_texture_barrier(output, get_gpu_sampled_state(), get_gpu_color_attachment_state())
	begin_gpu_pass({color = {texture = output, view = attachment}, size = size, color_format = .R8_UNORM, samples = 1}, [4]f32{1, 1, 1, 1})
	set_render_state(.DISABLED, .NONE, .NONE)
	key := Gpu_Pipeline_Key{program = program, depth = .DISABLED, blend = .NONE, cull = .NONE, color_format = .R8_UNORM, samples = 1}
	made := get_gpu_pipeline(key)
	if made != gpu.draw.bound_pipeline {
		gpu.core.CmdSetPipeline(command_buffer, made)
		gpu.draw.bound_pipeline = made
	}
	binding := write_gpu_constants(constants, size_of(Occlusion_Constants))
	gpu.core.CmdSetRootDescriptor(command_buffer, &{rootDescriptorIndex = u32(Block_Kind.FRAME), descriptor = binding.view, offset = binding.offset, bindPoint = .GRAPHICS})
	pool := get_gpu_texture_set(source, 0, gpu.white_texture.gpu_view, nil, depth)
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 0, descriptorSet = gpu.draw.texture_set, bindPoint = .GRAPHICS})
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 1, descriptorSet = pool.sampler_sets[.POINT][.CLAMP], bindPoint = .GRAPHICS})
	gpu.core.CmdDraw(command_buffer, &{vertexNum = 3, instanceNum = 1})
	end_gpu_pass()
	record_gpu_texture_barrier(output, get_gpu_color_attachment_state(), get_gpu_sampled_state())
}

/*What a lit draw binds at t5: the map once this camera has drawn it, else nil, which leaves white there*/
@(private)
get_gpu_occlusion_view :: proc() -> ^nri.Descriptor {
	occlusion := &mbi.ambient_occlusion
	return occlusion.gpu_blurred_view if occlusion.rendered else nil
}

@(private = "file")
create_ambient_occlusion_map :: proc(size:[2]u32) {
	occlusion := &mbi.ambient_occlusion
	depth_format := mbi.gpu_settings.depth_format
	occlusion.gpu_depth = create_gpu_attachment_texture(depth_format, size, 1, {.DEPTH_STENCIL_ATTACHMENT, .SHADER_RESOURCE}, get_gpu_sampled_state())
	occlusion.gpu_depth_attachment = create_gpu_texture_view(occlusion.gpu_depth, .DEPTH_STENCIL_ATTACHMENT, depth_format)
	occlusion.gpu_depth_view = create_gpu_texture_view(occlusion.gpu_depth, .TEXTURE, depth_format)
	occlusion.gpu_raw = create_gpu_attachment_texture(.R8_UNORM, size, 1, {.COLOR_ATTACHMENT, .SHADER_RESOURCE}, get_gpu_sampled_state())
	occlusion.gpu_raw_attachment = create_gpu_texture_view(occlusion.gpu_raw, .COLOR_ATTACHMENT, .R8_UNORM)
	occlusion.gpu_raw_view = create_gpu_texture_view(occlusion.gpu_raw, .TEXTURE, .R8_UNORM)
	occlusion.gpu_blurred = create_gpu_attachment_texture(.R8_UNORM, size, 1, {.COLOR_ATTACHMENT, .SHADER_RESOURCE}, get_gpu_sampled_state())
	occlusion.gpu_blurred_attachment = create_gpu_texture_view(occlusion.gpu_blurred, .COLOR_ATTACHMENT, .R8_UNORM)
	occlusion.gpu_blurred_view = create_gpu_texture_view(occlusion.gpu_blurred, .TEXTURE, .R8_UNORM)
	occlusion.size = size
}

/*Frees the map's textures, and with `programs` its shaders too (at shut down)*/
@(private)
destroy_ambient_occlusion_map :: proc(programs := false) {
	occlusion := &mbi.ambient_occlusion
	views := [?]^nri.Descriptor{occlusion.gpu_depth_view, occlusion.gpu_depth_attachment, occlusion.gpu_raw_view, occlusion.gpu_raw_attachment, occlusion.gpu_blurred_view, occlusion.gpu_blurred_attachment}
	for view in views do if view != nil do retire_gpu_object({object = view})
	for texture in ([?]^nri.Texture{occlusion.gpu_depth, occlusion.gpu_raw, occlusion.gpu_blurred}) do if texture != nil do retire_gpu_object({object = texture})
	occlusion.gpu_depth, occlusion.gpu_raw, occlusion.gpu_blurred = nil, nil, nil
	occlusion.gpu_depth_view, occlusion.gpu_depth_attachment, occlusion.gpu_raw_view, occlusion.gpu_raw_attachment, occlusion.gpu_blurred_view, occlusion.gpu_blurred_attachment = nil, nil, nil, nil, nil, nil
	occlusion.size = {}
	occlusion.rendered = false
	if programs && occlusion.gpu_ready {
		destroy_gpu_program(&occlusion.gpu_occlusion)
		destroy_gpu_program(&occlusion.gpu_blur)
		occlusion.gpu_ready = false
	}
}

/*The two programs, from the bytecode mbsc compiled from the hand-written ambient_occlusion.pc.hlsl; made by the first camera that wants them*/
@(private = "file")
create_gpu_occlusion_programs :: proc() {
	occlusion := &mbi.ambient_occlusion
	bytecode := [3][]u8{#load("shaders/ambient_occlusion.pc.dxil"), #load("shaders/ambient_occlusion.pc.dxbc"), #load("shaders/ambient_occlusion.pc.spv")}
	data := bytecode[get_gpu_bytecode_format() - 1]
	programs := [2]^Render_Pipeline{&occlusion.gpu_occlusion, &occlusion.gpu_blur}
	entries := [2]string{"fragment_occlusion", "fragment_blur"}
	for program, index in programs {
		vertex_name, fragment_name, message: string
		program.gpu.vertex, program.gpu.fragment, vertex_name, fragment_name, message = decode_gpu_bytecode(data, entries[index])
		ensure(message == "", message)
		ensure(fragment_name == entries[index], "ambient_occlusion.pc's bytecode lacks an entry: generate it again with mbsc")
		program.gpu.vertex_entry = strings.clone_to_cstring(vertex_name)
		program.gpu.fragment_entry = strings.clone_to_cstring(fragment_name)
	}
	occlusion.gpu_ready = true
}

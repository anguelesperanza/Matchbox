#+build windows, linux:android

package matchbox

/*
	Skybox (PC)
	===========
	Types and the maths are in skybox.odin. This is the PC half: the textures, the one hand-written shader
	(shaders/skybox.pc.hlsl, compiled to bytecode by mbsc) and the draw.

	`render_skybox` only records which sky to draw, like every other render_ call. camera_end draws it first, before the
	opaque items, with depth off, so it is a background and not a very large object.
*/

import "core:image"
import "core:slice"
import "core:strings"

import nri "nri"

/*What only a PC skybox has: its texture, a cube for a cube map and a plain 2D one for a panorama. Embedded in Skybox with `using`*/
@(private)
Backend_Skybox :: struct {
	gpu_texture:^nri.Texture,
	gpu_view:^nri.Descriptor, // a cube view for a cube map
}

/*The sky's programs, made by the first sky (make_skybox_state). `pending` is the sky render_skybox recorded for this camera*/
Skybox_State :: struct {
	pending:Skybox,
	has_pending:bool,
	// The two fragment entries of skybox.pc.hlsl, each with the one vertex entry. No reflection: the sky reads no
	// vertex buffer, and its block, texture and sampler are bound by draw_gpu_skybox itself
	gpu_cubemap:Render_Pipeline,
	gpu_panorama:Render_Pipeline,
	gpu_ready:bool,
}

// Matches skybox_block in shaders/skybox.pc.hlsl
@(private = "file")
Skybox_Constants :: struct {
	rays:Skybox_Rays,
	tint:[4]f32,
}
#assert(size_of(Skybox_Constants) == 64)

/*
	A cube map from six faces of `face_size` x `face_size` RGBA pixels (8 bits a channel), in the order +X, -X, +Y, -Y,
	+Z, -Z, labelled as a cube map is (see skybox.odin on handedness). The caller owns the pixels and can free them afterwards.

	The colour is stored as sRGB, like every picture load_texture reads, and decoded to linear light when sampled: a sky and the
	same image drawn as a sprite show the same colour
*/
create_skybox_cubemap :: proc(faces:[6]rawptr, face_size:i32) -> (skybox:Skybox) {
	ensure(face_size > 0, "A skybox face needs a size")
	make_skybox_state()
	layers := faces
	for face in layers do ensure(face != nil, "A skybox face has no pixels")
	skybox.gpu_texture, skybox.gpu_view = create_gpu_sky_texture(layers[:], face_size, face_size)
	skybox.kind = .CUBEMAP
	skybox.tint = {1, 1, 1, 1}
	return
}

/*A panorama from RGBA pixels (8 bits a channel, `width * 4` bytes a row) of an equirectangular picture, normally 2:1. The
caller owns the pixels and can free them afterwards*/
create_skybox_panorama :: proc(pixels:rawptr, width, height:i32) -> (skybox:Skybox) {
	make_skybox_state()
	layers := [1]rawptr{pixels}
	skybox.gpu_texture, skybox.gpu_view = create_gpu_sky_texture(layers[:], width, height)
	skybox.kind = .PANORAMA
	skybox.tint = {1, 1, 1, 1}
	return
}

/*
	A cube map from a picture of a horizontal cross in assets/images: four cells across, three down, 4:3 (see
	split_cubemap_cross). Stops with a message if the picture is any other shape, since a vertical cross cut as if it were
	horizontal would load into six wrong faces without complaint
*/
load_skybox_cubemap :: proc(filename:string) -> (skybox:Skybox) {
	ok:bool
	skybox, ok = load_skybox_cubemap_checked(filename)
	ensure(ok, "Failed to load the cube map: see the message above")
	return
}

/*The same as load_skybox_cubemap, but a missing file, one that will not decode, one that is not 8 bits a channel or a picture of the wrong shape is `ok` = false (with the reason printed) and not a stop. Nothing is allocated when `ok` is false*/
load_skybox_cubemap_checked :: proc(filename:string) -> (skybox:Skybox, ok:bool) {
	pixels, width, height, read_ok := read_skybox_image(filename)
	if read_ok == false do return {}, false
	defer delete(pixels)

	faces, face_size, split_ok := split_cubemap_cross(pixels, width, height)
	if split_ok == false {
		print(filename, "is not a horizontal cross of square faces: four cells across, three down")
		return {}, false
	}
	defer delete(faces[0])

	return create_skybox_cubemap({raw_data(faces[0]), raw_data(faces[1]), raw_data(faces[2]), raw_data(faces[3]), raw_data(faces[4]), raw_data(faces[5])}, i32(face_size)), true
}

/*A panorama from an equirectangular picture in assets/images. Meant to be 2:1; another ratio still loads, a crop being
legitimate, but a cube cross handed to this loader looks like a squashed sky that turns at the wrong rate*/
load_skybox_panorama :: proc(filename:string) -> (skybox:Skybox) {
	ok:bool
	skybox, ok = load_skybox_panorama_checked(filename)
	ensure(ok, "Failed to load the panorama: see the message above")
	return
}

/*The same as load_skybox_panorama, but a missing file, one that will not decode or one that is not 8 bits a channel is `ok` = false (with the reason printed) and not a stop. Nothing is allocated when `ok` is false*/
load_skybox_panorama_checked :: proc(filename:string) -> (skybox:Skybox, ok:bool) {
	pixels, width, height, read_ok := read_skybox_image(filename)
	if read_ok == false do return {}, false
	defer delete(pixels)

	ratio := f32(width) / f32(height)
	if abs(ratio - 2) > 0.01 {
		print(filename, "is", width, "x", height, ", not the 2:1 of an equirectangular panorama")
	}
	return create_skybox_panorama(raw_data(pixels), i32(width), i32(height)), true
}

/*Reads a picture as RGBA pixels, or says why it could not (printed). The caller deletes the pixels*/
@(private = "file")
read_skybox_image :: proc(filename:string) -> (pixels:[][4]u8, width, height:int, ok:bool) {
	path, found := find_asset(filename, .IMAGE)
	if found == false {
		print("No such image file:", filename)
		return nil, 0, 0, false
	}
	defer delete(path)

	loaded, err := image.load_from_file(path, options = {.alpha_add_if_missing})
	if err != nil {
		print("Could not read image", path)
		return nil, 0, 0, false
	}
	defer image.destroy(loaded)
	if loaded.depth != 8 || loaded.channels != 4 {
		print("A skybox picture must be 8 bits per channel:", path)
		return nil, 0, 0, false
	}

	pixels = slice.clone(slice.reinterpret([][4]u8, loaded.pixels[:]))
	return pixels, loaded.width, loaded.height, true
}

/*Frees the sky's texture*/
destroy_skybox :: proc(skybox:Skybox) {
	if skybox.gpu_view != nil do retire_gpu_object({object = skybox.gpu_view})
	if skybox.gpu_texture != nil do retire_gpu_object({object = skybox.gpu_texture})
}

/*Draws `skybox` behind everything in the camera being drawn, at camera_end. Only the camera's rotation is used: a sky
is infinitely far. Call it once per camera; a second call replaces the first. A 3D camera only: a screen camera has no
direction to look in*/
render_skybox :: proc(skybox:Skybox) {
	ensure(mbi.camera_active == true, "Drawing must happen between camera_start and camera_end")
	ensure(mbi.screen_pass == false, "A skybox needs a 3D camera, not a screen camera")
	ensure(skybox.gpu_view != nil, "render_skybox needs a skybox from load_skybox_cubemap, load_skybox_panorama or their create_ versions")

	mbi.skybox.pending = skybox
	mbi.skybox.has_pending = true
}

/*Draws the sky render_skybox recorded, if any. camera_end calls it before the first item*/
@(private)
draw_pending_skybox :: proc() {
	state := &mbi.skybox
	if state.has_pending == false do return
	state.has_pending = false
	sky := state.pending

	// An orthographic camera has no angle (its size is in world units), so it is given a perspective one: a sky with no
	// perspective is a single flat colour, which is never what was wanted
	fov_y := mbi.camera_fov_y if mbi.camera_fov_y > 0 else 70
	constants := Skybox_Constants{rays = calculate_skybox_rays(mbi.view, fov_y, calculate_window_aspect()), tint = calculate_linear_color(sky.tint)} // the tint multiplies a sample already decoded to linear, so it is decoded too
	draw_gpu_skybox(sky, &constants)
}

/*
	Makes the sky's programs the first time a sky is made, and not before: a game with no sky has no use for them
*/
@(private = "file")
make_skybox_state :: proc() {
	if !mbi.skybox.gpu_ready do create_gpu_skybox_state()
}

@(private)
destroy_skybox_state :: proc() {
	state := &mbi.skybox
	if state.gpu_ready {
		destroy_gpu_program(&state.gpu_cubemap)
		destroy_gpu_program(&state.gpu_panorama)
	}
	state^ = {}
}

/*
	The sky's programs, from the bytecode mbsc compiled from the hand-written skybox.pc.hlsl (CLAUDE.md: rebuild
	it with --emit-bytecode after an edit). One file holds both fragment entries, so each program asks for its own
*/
@(private = "file")
create_gpu_skybox_state :: proc() {
	state := &mbi.skybox
	bytecode := [3][]u8{#load("shaders/skybox.pc.dxil"), #load("shaders/skybox.pc.dxbc"), #load("shaders/skybox.pc.spv")}
	data := bytecode[get_gpu_bytecode_format() - 1]
	programs := [2]^Render_Pipeline{&state.gpu_cubemap, &state.gpu_panorama}
	entries := [2]string{"fragment_cubemap", "fragment_panorama"}
	for program, index in programs {
		vertex_name, fragment_name, message: string
		program.gpu.vertex, program.gpu.fragment, vertex_name, fragment_name, message = decode_gpu_bytecode(data, entries[index])
		ensure(message == "", message)
		ensure(fragment_name == entries[index], "skybox.pc's bytecode lacks a fragment entry the sky needs: generate it again with mbsc")
		program.gpu.vertex_entry = strings.clone_to_cstring(vertex_name)
		program.gpu.fragment_entry = strings.clone_to_cstring(fragment_name)
	}
	state.gpu_ready = true
}

/*
	A sky's texture: RGBA8 sRGB, one layer per picture in `layers`. Six are a cube map, read through a cube
	view; one is a panorama
*/
@(private = "file")
create_gpu_sky_texture :: proc(layers:[]rawptr, width, height:i32) -> (texture:^nri.Texture, view:^nri.Descriptor) {
	gpu := &mbi.gpu
	description := nri.TextureDesc{
		type = .TEXTURE_2D,
		usage = {.SHADER_RESOURCE},
		format = .RGBA8_SRGB,
		width = nri.Dim_t(width),
		height = nri.Dim_t(height),
		depth = 1,
		mipNum = 1,
		layerNum = nri.Dim_t(len(layers)),
		sampleNum = 1,
	}
	ensure(gpu.core.CreatePlacedTexture(gpu.device, nil, u64(nri.MemoryLocation.DEVICE), &description, &texture) == .SUCCESS, "Create skybox texture failed")
	row := u32(width) * 4
	subresources := make([]nri.TextureSubresourceUploadDesc, len(layers), context.temp_allocator)
	for layer, index in layers do subresources[index] = {slices = ([^]u8)(layer), sliceNum = 1, rowPitch = row, slicePitch = row * u32(height)}
	upload := nri.TextureUploadDesc{
		subresources = raw_data(subresources),
		texture = texture,
		after = {access = {.SHADER_RESOURCE}, layout = .SHADER_RESOURCE, stages = {.FRAGMENT_SHADER}},
		planes = {.COLOR},
	}
	ensure(gpu.helper.UploadData(gpu.queue, &upload, 1, nil, 0) == .SUCCESS, "Upload skybox texture failed")
	view = create_gpu_texture_view(texture, .TEXTURE_CUBE if len(layers) == 6 else .TEXTURE, .RGBA8_SRGB)
	return
}

/*
	The sky's draw: one triangle the vertex shader makes from the vertex index, depth off, no culling. The
	block goes at b0, the root slot camera_start's FRAME block was in: the next item binds its own blocks again, so
	nothing of the camera's is lost
*/
@(private = "file")
draw_gpu_skybox :: proc(sky:Skybox, constants:^Skybox_Constants) {
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	command_buffer := gpu.recording.command_buffer
	state := &mbi.skybox
	set_render_state(.DISABLED, .NONE, .NONE)
	pass := &gpu.draw.pass
	key := Gpu_Pipeline_Key{
		program = &state.gpu_cubemap if sky.kind == .CUBEMAP else &state.gpu_panorama,
		depth = .DISABLED,
		blend = .NONE,
		cull = .NONE,
		color_format = pass.color_format,
		depth_format = pass.depth_format,
		samples = pass.samples,
	}
	made := get_gpu_pipeline(key)
	if made != gpu.draw.bound_pipeline {
		gpu.core.CmdSetPipeline(command_buffer, made)
		gpu.draw.bound_pipeline = made
	}
	binding := write_gpu_constants(constants, size_of(Skybox_Constants))
	gpu.core.CmdSetRootDescriptor(command_buffer, &{rootDescriptorIndex = u32(Block_Kind.FRAME), descriptor = binding.view, offset = binding.offset, bindPoint = .GRAPHICS})
	pool := get_gpu_texture_set(sky.gpu_view, 0, get_gpu_shadow_view())
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 0, descriptorSet = gpu.draw.texture_set, bindPoint = .GRAPHICS})
	gpu.core.CmdSetDescriptorSet(command_buffer, &{setIndex = 1, descriptorSet = pool.sky_sampler_set, bindPoint = .GRAPHICS})
	gpu.core.CmdDraw(command_buffer, &{vertexNum = 3, instanceNum = 1})
}

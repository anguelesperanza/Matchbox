#+build windows

package matchbox

import "core:math/linalg"

import nri "nri"

/*
	PC's shadow map: the depth of everything queued under set_shadow_casting(true), seen from the one light that casts (Light.casts_shadow).
	The lit shaders look it up per pixel at t7 / s7 (mbsc's mbs_light_shadow), through mbi.gpu.shadow_sampler, a comparison sampler: it
	answers "is this point nearer than the map", and bilinearly blends four such answers. A depth-only pass at the top of camera_end draws
	it, with the unlit mesh pipeline's vertex shader and no pixel shader, so the map needed no shader of its own.
*/
Shadow_Map :: struct {
	gpu_texture:^nri.Texture, // D32, written as depth and sampled as a float
	gpu_depth_view:^nri.Descriptor,
	gpu_view:^nri.Descriptor,
	resolution:int,
	rendered:bool, // whether this camera's map is in place, so a draw binds it
}

// Where the lit shaders read the map and its sampler, as mbsc declares them.
SHADOW_MAP_REGISTER :: 7

@(private)
create_shadow_map :: proc(resolution:int) {
	shadow := &mbi.shadow_map
	format := mbi.gpu_settings.depth_format
	size := [2]u32{u32(resolution), u32(resolution)}
	shadow.gpu_texture = create_gpu_attachment_texture(format, size, 1, {.DEPTH_STENCIL_ATTACHMENT, .SHADER_RESOURCE}, get_gpu_sampled_state())
	shadow.gpu_depth_view = create_gpu_texture_view(shadow.gpu_texture, .DEPTH_STENCIL_ATTACHMENT, format)
	shadow.gpu_view = create_gpu_texture_view(shadow.gpu_texture, .TEXTURE, format)
	shadow.resolution = resolution
}

@(private)
destroy_shadow_map :: proc() {
	shadow := &mbi.shadow_map
	if shadow.gpu_view != nil do retire_gpu_object({object = shadow.gpu_view})
	if shadow.gpu_depth_view != nil do retire_gpu_object({object = shadow.gpu_depth_view})
	if shadow.gpu_texture != nil do retire_gpu_object({object = shadow.gpu_texture})
	shadow.gpu_view, shadow.gpu_depth_view, shadow.gpu_texture = nil, nil, nil
	shadow.resolution = 0
}

/*
	Draws the shadow map for the camera about to be drawn, when a light casts. The map is cleared to the far plane even when nothing was queued
	to cast, so a lit shader reading it finds light everywhere rather than whatever was left in it. The pass the camera draws to and the frame
	constants are put back afterwards: this runs in the middle of camera_end
*/
@(private)
render_shadow_map :: proc() {
	mbi.shadow_map.rendered = false
	if mbi.lighting.settings.enabled == false || mbi.screen_pass do return
	caster := calculate_shadow_caster(mbi.lighting)
	if caster < 0 do return
	render_gpu_shadow_map(caster)
}

/*
	The camera's pass ends, the map's depth-only pass draws the casters, and the camera's pass is reopened over what it
	had: a pass is begun on attachments, so the map cannot be drawn in the middle of the camera's
*/
@(private = "file")
render_gpu_shadow_map :: proc(caster:int) {
	shadow := &mbi.shadow_map
	gpu := &mbi.gpu
	if !gpu.recording.active do return
	settings := get_shadow_settings(mbi.lighting.settings.shadow)
	if shadow.gpu_texture == nil || shadow.resolution != settings.resolution {
		destroy_shadow_map()
		create_shadow_map(settings.resolution)
	}

	camera_pass := gpu.draw.pass
	end_gpu_pass()
	// The last camera's draws read the map; they are done before it is written
	record_gpu_texture_barrier(shadow.gpu_texture, get_gpu_sampled_state(), get_gpu_depth_attachment_state())
	map_pass := Gpu_Pass{
		depth = {texture = shadow.gpu_texture, view = shadow.gpu_depth_view},
		size = {u32(settings.resolution), u32(settings.resolution)},
		depth_format = mbi.gpu_settings.depth_format,
		samples = 1,
	}
	// Cleared to the far plane even with nothing queued to cast, so a lit shader reading it finds light everywhere
	begin_gpu_pass(map_pass, [4]f32{})

	light_matrix := calculate_shadow_matrix(mbi.lighting.lights[caster], mbi.lighting.settings.shadow)
	set_frame_constants(light_matrix, linalg.MATRIX4F32_IDENTITY)
	draws := mbi.draw_count
	for item in mbi.opaque_items {
		// A skinned mesh has its own vertex shader, a see-through one does not hide the light, and a screen item is not in the world
		if item.casts_shadow == false || item.mesh.skinned || item.mesh.lines do continue
		set_render_state(.OPAQUE, .NONE, item.cull)
		render_gpu_item(item, &mbi.pipeline)
	}
	mbi.draw_count = draws // the casters are not the game's draws

	end_gpu_pass()
	record_gpu_texture_barrier(shadow.gpu_texture, get_gpu_depth_attachment_state(), get_gpu_sampled_state())
	begin_gpu_pass(camera_pass, nil)
	set_frame_constants(mbi.camera_view_projection, mbi.view)
	set_render_state(.OPAQUE, .NONE, .BACK) // the state a pass begins with, which the skybox that is drawn next relies on
	shadow.rendered = true
}

/*What a draw binds at t7: the map once this camera has drawn it, white before (a shader told there is no shadow reads nothing there)*/
@(private)
get_gpu_shadow_view :: proc() -> ^nri.Descriptor {
	shadow := &mbi.shadow_map
	return shadow.gpu_view if shadow.rendered && shadow.gpu_view != nil else mbi.gpu.white_texture.gpu_view
}

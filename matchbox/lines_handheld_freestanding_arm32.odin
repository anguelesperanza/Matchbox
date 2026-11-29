#+build freestanding arm32

package matchbox

/*3D lines on the 3DS and Vita: camera-facing one-pixel quads through the unlit shader, a pass's lines in one draw, as the 3DS's command buffer holds only a few hundred draws a frame*/

import "core:log"
import "core:math/linalg"

/*One line of a pass, as camera_end faces it: in the world, with a colour at each end, and the blend and clip it was queued with*/
@(private)
Line_Segment :: struct {
	ends:[2][3]f32,
	colors:[2][4]f32,
	blend:Blend_Mode,
	clip:Clip_Rectangle,
	clipped:bool,
}

/*The lines a pass has queued, and the memory this frame's are drawn from. Lives in `mbi.line_batch`*/
@(private)
Line_Batch :: struct {
	segments:[dynamic]Line_Segment, // emptied by camera_end
	memory:Line_Memory, // the backend's: GPU memory handed out a frame at a time (render_<target>.odin)
	warned_full:bool, // the frame limit has logged its one warning
}

/*Fixed values the handhelds' 3D lines work with, in each backend's BACKEND_DEFAULTS*/
@(private)
Line_Settings :: struct {
	width_pixels:f32, // how wide a line's quad is on screen: one, the nearest to PC's line list
	frame_quad_limit:int, // the lines one frame can draw across every pass; the memory for them is made on the first frame that draws one
}

/*A one pixel line from `start` to `end` in the world, hidden behind anything nearer. Inside camera_start / camera_end of a 3D camera*/
render_line_3d :: proc(start, end:[3]f32, color:[4]f32) {
	ensure(mbi.camera_active == true, "Drawing must happen between camera_start and camera_end")
	append(&mbi.line_batch.segments, Line_Segment{ends = {start, end}, colors = {color, color}, blend = shape_blend(color), clip = mbi.clip.current, clipped = mbi.clip.active})
}

/*A line list, each pair of indices one line; kept on the CPU and faced at each draw, as PC's lines are one pixel at any distance and a fixed cross of quads would thicken up close*/
create_line_mesh :: proc(vertices:[]Vertex, indices:[]u16) -> (mesh:Mesh) {
	assert(len(vertices) >= 2 && len(indices) >= 2, "A line mesh needs two or more vertices and a pair of indices")
	mesh.line_ends = make([]Vertex, len(indices) / 2 * 2)
	for &vertex, index in mesh.line_ends do vertex = vertices[indices[index]]
	return
}

/*Faces every line of the pass (line meshes taken out of the queue too) and queues one item per run of the same blend and clip, almost always one; camera_end calls it before sorting*/
@(private)
queue_line_batches :: proc() {
	batch := &mbi.line_batch
	take_line_mesh_items(&mbi.opaque_items)
	take_line_mesh_items(&mbi.transparent_items)
	if len(batch.segments) == 0 do return

	settings := mbi.line_settings
	vertices := make([dynamic]Vertex, 0, 4 * len(batch.segments), context.temp_allocator)
	indices := make([dynamic]u16, 0, 6 * len(batch.segments), context.temp_allocator)
	done := make([]bool, len(batch.segments), context.temp_allocator)

	for first, first_index in batch.segments {
		if done[first_index] do continue
		clear(&vertices)
		clear(&indices)
		depth_total: f32
		for segment, index in batch.segments[first_index:] {
			if done[first_index + index] || segment.blend != first.blend || segment.clipped != first.clipped || (segment.clipped && segment.clip != first.clip) do continue
			// 16-bit indices: a run past 65536 vertices goes on in the next item
			if len(vertices) + 4 > 65536 do break
			done[first_index + index] = true
			corners := calculate_line_quad(mbi.view, mbi.camera_fov_y, mbi.camera_view_height, mbi.camera_window_height, settings.width_pixels, segment.ends[0], segment.ends[1])
			base := u16(len(vertices))
			for corner, corner_index in corners {
				append(&vertices, Vertex{position = corner, color = segment.colors[corner_index / 2]})
			}
			append(&indices, base, base + 1, base + 2, base, base + 2, base + 3)
			middle := (segment.ends[0] + segment.ends[1]) * 0.5
			depth_total += -(mbi.view * [4]f32{middle.x, middle.y, middle.z, 1}).z
		}
		if len(vertices) == 0 do continue

		mesh, ok := upload_line_geometry(vertices[:], indices[:])
		if !ok {
			if !batch.warned_full do log.warnf("3D lines past this frame's %d are not drawn (line_settings.frame_quad_limit)", settings.frame_quad_limit)
			batch.warned_full = true
			continue
		}
		queue_render(mesh, linalg.MATRIX4F32_IDENTITY, {1, 1, 1, 1}, first.blend, .NONE, {}, {0, 0, 1, 1}, 0, shader = {})

		// queue_render gave it the clip open now, at camera_end; the lines carry the one they were drawn under
		items := &mbi.opaque_items if first.blend == .NONE else &mbi.transparent_items
		item := &items[len(items) - 1]
		item.clip = first.clip
		item.clipped = first.clipped
		// A see-through run sorts at its lines' average depth, not at the world origin its identity model would give
		if first.blend == .ALPHA || mbi.screen_pass do item.depth = depth_total / f32(len(vertices) / 4)
	}
}

/*Moves the line meshes in `items` into the pass's segments, their ends placed by the item's model and their colours tinted, and drops them from the queue*/
@(private = "file")
take_line_mesh_items :: proc(items:^[dynamic]Render_Item) {
	kept := 0
	for item in items {
		if item.mesh.line_ends == nil {
			items[kept] = item
			kept += 1
			continue
		}
		for index := 0; index + 1 < len(item.mesh.line_ends); index += 2 {
			start, end := item.mesh.line_ends[index], item.mesh.line_ends[index + 1]
			append(&mbi.line_batch.segments, Line_Segment{
				ends = {
					(item.model * [4]f32{start.position.x, start.position.y, start.position.z, 1}).xyz,
					(item.model * [4]f32{end.position.x, end.position.y, end.position.z, 1}).xyz,
				},
				colors = {start.color * item.tint, end.color * item.tint},
				blend = item.blend,
				clip = item.clip,
				clipped = item.clipped,
			})
		}
	}
	resize(items, kept)
}

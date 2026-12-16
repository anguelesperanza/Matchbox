#+build windows, linux:android

package matchbox

/*
	3D lines -- PC
	==============
	Each line is one draw of a shared two-vertex mesh, stretched between its ends by the model matrix: no vertices are built
	per frame. A 40 by 40 grid is 82 draws. A line has no thickness to give: a thick one would have to be a quad turned to
	face the camera, whose width in pixels changes along its length, and nothing needs one yet
*/

/*A one pixel line from `start` to `end` in the world, hidden behind anything nearer. Inside camera_start / camera_end of a 3D camera*/
render_line_3d :: proc(start, end:[3]f32, color:[4]f32) {
	// The mesh runs 0..1 along X, so X is the whole line and the other axes only have to be something
	model := calculate_basis_matrix(end - start, {0, 1, 0}, {0, 0, 1}, start)
	queue_render(mbi.line_mesh, model, color, shape_blend(color), .NONE, {}, {0, 0, 1, 1}, 0)
}

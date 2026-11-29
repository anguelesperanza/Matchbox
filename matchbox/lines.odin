package matchbox

/*
	Lines in the 3D world
	=====================
	One pixel wide, tested against the depth buffer, so a grid or a wire box is hidden behind what is in front of it.
	render_line is not that: it is a flat quad in the XY plane, so a line along Z or seen edge-on vanishes.

	render_grid and render_bounds_wires are made of render_line_3d calls, and are the same on every target. How one line is
	drawn is the target's: PC draws a line list (lines_windows.odin), the handhelds a quad turned to face the camera, one
	pixel wide, all of a pass's lines in one draw (lines_handheld_freestanding_arm32.odin)
*/

import "core:math"
import "core:math/linalg"

/*
	A grid on the ground plane (Y = `height`), `slices` squares across and `spacing` wide each, centred on the origin. The two
	lines through the origin are drawn brighter (twice the alpha), so which way is X and which is Z can be read off it.
	`slices` is rounded up to even so there is a line through the origin
*/
render_grid :: proc(slices:int, spacing:f32, color:[4]f32, height:f32 = 0) {
	count := slices + slices % 2
	if count <= 0 || spacing <= 0 do return

	half := f32(count) * spacing * 0.5
	axis := [4]f32{color.r, color.g, color.b, min(color.a * 2, 1)}

	for index in 0 ..= count {
		at := -half + f32(index) * spacing
		line_color := axis if index == count / 2 else color
		render_line_3d({at, height, -half}, {at, height, half}, line_color)
		render_line_3d({-half, height, at}, {half, height, at}, line_color)
	}
}

/*
	The twelve edges of a box from `lower` to `upper` in its own space, placed in the world by `model`. With no `model` it is
	an upright box between two corners (what a level's shape bounds are); with one it is a turned, scaled box, such as a model
	that would not load drawn as a unit cube
*/
render_bounds_wires :: proc(lower, upper:[3]f32, color:[4]f32, model:matrix[4, 4]f32 = linalg.MATRIX4F32_IDENTITY) {
	corners: [8][3]f32
	for &corner, index in corners {
		local := [4]f32{
			lower.x if index & 1 == 0 else upper.x,
			lower.y if index & 2 == 0 else upper.y,
			lower.z if index & 4 == 0 else upper.z,
			1,
		}
		corner = (model * local).xyz
	}

	// Corner numbers are the bits (x, y, z), so an edge joins two that differ in exactly one bit
	edges := [12][2]int{{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}
	for edge in edges do render_line_3d(corners[edge[0]], corners[edge[1]], color)
}

/*A quad along `start` to `end`, `width_pixels` wide on screen and facing the camera (start's two corners, then end's); a line pointing at the eye has no side to widen toward and gets none*/
@(private)
calculate_line_quad :: proc(view:matrix[4, 4]f32, fov_y, view_height, window_height, width_pixels:f32, start, end:[3]f32) -> (corners:[4][3]f32) {
	camera_right := [3]f32{view[0, 0], view[0, 1], view[0, 2]}
	camera_up := [3]f32{view[1, 0], view[1, 1], view[1, 2]}
	camera_back := [3]f32{view[2, 0], view[2, 1], view[2, 2]}
	direction := end - start

	// Perpendicular to the line and to the ray from the eye: along the line that is one direction, since the ray to any of its points is start's plus some of `direction`
	toward := camera_back
	if fov_y > 0 {
		translation := [3]f32{view[0, 3], view[1, 3], view[2, 3]}
		eye := -(camera_right * translation.x + camera_up * translation.y + camera_back * translation.z)
		toward = start - eye
	}
	side := linalg.cross(direction, toward)
	if linalg.length2(side) < 1e-12 do return {start, start, end, end}
	side = linalg.normalize(side)

	if fov_y <= 0 {
		half := 0.5 * width_pixels * view_height / window_height
		return {start + side * half, start - side * half, end - side * half, end + side * half}
	}

	// The depth is signed, not clamped as a billboard's is: a pixel's size grows with depth along the line, so the quad's width stays exact up to the near plane, past which it is clipped anyway
	per_depth := 0.5 * width_pixels * 2 * math.tan(linalg.to_radians(fov_y) * 0.5) / window_height
	start_half := per_depth * -(view * [4]f32{start.x, start.y, start.z, 1}).z
	end_half := per_depth * -(view * [4]f32{end.x, end.y, end.z, 1}).z
	return {start + side * start_half, start - side * start_half, end - side * end_half, end + side * end_half}
}

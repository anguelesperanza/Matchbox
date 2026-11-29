#+build windows

package matchbox

/*
	The handhelds' 3D line quads, measured the way the GPU will see them: each corner projected to window pixels by
	calculate_world_to_screen (the camera maths, not calculate_line_quad's own), and the quad's width taken across the line on screen
*/

import "core:math"
import "core:math/linalg"
import "core:testing"

// How wide the quad is on screen at its start and at its end, in pixels, across the projected line
@(private = "file")
measure_line_quad :: proc(camera:Camera, window:[2]f32, start, end:[3]f32) -> (at_start, at_end:f32) {
	view := calculate_camera_view_matrix(camera)
	fov_y := camera.fov_y if camera.projection == .PERSPECTIVE else 0
	corners := calculate_line_quad(view, fov_y, calculate_camera_view_height(camera), window.y, 1, start, end)

	pixels: [4][2]f32
	for corner, index in corners do pixels[index], _ = calculate_world_to_screen(camera, corner, {0, 0}, window)
	line_start, _ := calculate_world_to_screen(camera, start, {0, 0}, window)
	line_end, _ := calculate_world_to_screen(camera, end, {0, 0}, window)
	along := linalg.normalize(line_end - line_start)
	across := [2]f32{-along.y, along.x}
	return math.abs(linalg.dot(pixels[0] - pixels[1], across)), math.abs(linalg.dot(pixels[3] - pixels[2], across))
}

@(test)
perspective_line_is_one_pixel_wide_at_both_ends :: proc(t:^testing.T) {
	camera := create_camera_3d({0, 3, 6}, {0, 0, 0}, 60)
	// Diagonal, and running away from the camera, so its two ends are at different depths (about 6.7 and 9.3 units)
	at_start, at_end := measure_line_quad(camera, {400, 240}, {-2, 0, 0}, {2, 0, -3})
	testing.expectf(t, math.abs(at_start - 1) < 0.02, "start is %v pixels wide", at_start)
	testing.expectf(t, math.abs(at_end - 1) < 0.02, "end is %v pixels wide", at_end)
}

@(test)
orthographic_line_is_one_pixel_wide :: proc(t:^testing.T) {
	camera := Camera{position = {0, 5, 5}, target = {0, 0, 0}, up = {0, 1, 0}, view_height = 10, zoom = 1, near = 0.1, far = 100, projection = .ORTHOGRAPHIC}
	at_start, at_end := measure_line_quad(camera, {960, 544}, {-3, 0, 1}, {4, 1, -2})
	testing.expectf(t, math.abs(at_start - 1) < 0.01, "start is %v pixels wide", at_start)
	testing.expectf(t, math.abs(at_end - 1) < 0.01, "end is %v pixels wide", at_end)
}

@(test)
line_through_the_eye_gets_no_width_and_no_nan :: proc(t:^testing.T) {
	view := calculate_camera_view_matrix(create_camera_3d({0, 0, 5}, {0, 0, 0}, 60))
	corners := calculate_line_quad(view, 60, 0, 240, 1, {0, 0, 0}, {0, 0, -5})
	for corner in corners do testing.expect(t, !math.is_nan(corner.x) && !math.is_nan(corner.y) && !math.is_nan(corner.z))
	testing.expect_value(t, corners[0], [3]f32{0, 0, 0})
	testing.expect_value(t, corners[2], [3]f32{0, 0, -5})
}

#+build windows

package matchbox

import "core:math/linalg"
import "core:math/rand"
import "core:sync"
import "core:testing"

/*
	is_quad_outside_view against the camera's own projection: a quad is off screen when all four of its corners, projected,
	are past the same edge. Random orthographic cameras (moved, tilted, turned, zoomed) and random quads (turned, scaled,
	pivoted); cases within a hair of an edge are skipped, where rounding decides
*/
@(test)
view_culling_matches_projection_test :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)

	saved_view, saved_culling, saved_casting := mbi.view, mbi.view_culling, mbi.lighting.casting
	defer mbi.view, mbi.view_culling, mbi.lighting.casting = saved_view, saved_culling, saved_casting
	mbi.lighting.casting = false

	state := rand.create(11)
	generator := rand.default_random_generator(&state)
	random :: proc(low, high:f32, generator:rand.Generator) -> f32 { return rand.float32_range(low, high, generator) }

	culled, kept := 0, 0
	for _ in 0 ..< 5000 {
		camera := create_camera_2d(240)
		camera.position = {random(-50, 50, generator), random(-50, 50, generator), 10}
		camera.target = camera.position + {random(-3, 3, generator), random(-3, 3, generator), -10}
		camera.up = {random(-1, 1, generator), 1, 0}
		camera.zoom = random(0.5, 4, generator)
		aspect := random(0.5, 2, generator)

		mbi.view = calculate_camera_view_matrix(camera)
		set_view_culling(camera, aspect)

		rotation := linalg.quaternion_angle_axis_f32(random(-3, 3, generator), {0, 0, 1})
		position := camera.position.xy + {random(-150, 150, generator), random(-150, 150, generator)}
		model := calculate_model_matrix_offset(
			calculate_model_matrix({position.x, position.y, 0}, rotation, {random(1, 40, generator), random(1, 40, generator), 1}),
			{random(-0.5, 0.5, generator), random(-0.5, 0.5, generator), 0})

		// The reference: every corner through the full products, into normalised device coordinates
		clip := calculate_camera_projection_gl(camera, aspect) * mbi.view * model
		low, high := [2]f32{max(f32), max(f32)}, [2]f32{min(f32), min(f32)}
		for corner in ([4][2]f32{{-0.5, -0.5}, {0.5, -0.5}, {0.5, 0.5}, {-0.5, 0.5}}) {
			point := clip * [4]f32{corner.x, corner.y, 0, 1}
			low = linalg.min(low, point.xy / point.w)
			high = linalg.max(high, point.xy / point.w)
		}
		gap := max(low.x - 1, -1 - high.x, low.y - 1, -1 - high.y) // above zero: past an edge by that much
		if abs(gap) < 1e-3 do continue

		expected := gap > 0
		testing.expectf(t, is_quad_outside_view(model) == expected, "culled %v, want %v (gap %v)", !expected, expected, gap)
		if expected do culled += 1
		else do kept += 1
	}
	// Both answers came up often, so neither was tested by chance alone
	testing.expectf(t, culled > 500 && kept > 500, "culled %d, kept %d", culled, kept)
}

/*Culling stays off where it would be wrong: through a perspective camera, and while shadows are cast*/
@(test)
view_culling_off_test :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	defer sync.mutex_unlock(&mbi_lock)

	saved_view, saved_culling, saved_casting := mbi.view, mbi.view_culling, mbi.lighting.casting
	defer mbi.view, mbi.view_culling, mbi.lighting.casting = saved_view, saved_culling, saved_casting

	far_away := calculate_model_matrix({10000, 0, 0}, linalg.QUATERNIONF32_IDENTITY, {1, 1, 1})

	camera := create_camera_2d(240)
	mbi.view = calculate_camera_view_matrix(camera)
	set_view_culling(camera, 1)
	mbi.lighting.casting = false
	testing.expect(t, is_quad_outside_view(far_away), "an orthographic camera culls a quad far off screen")

	mbi.lighting.casting = true
	testing.expect(t, !is_quad_outside_view(far_away), "a shadow casting quad is kept")

	mbi.lighting.casting = false
	camera.projection = .PERSPECTIVE
	set_view_culling(camera, 1)
	testing.expect(t, !is_quad_outside_view(far_away), "a perspective camera culls nothing")
}

#+build windows

package matchbox

import "core:math/linalg"
import "core:math/rand"
import "core:testing"

/*The matrices written out for the handhelds (camera.odin) against the products they replace, over random inputs*/
@(test)
model_matrix_matches_product_test :: proc(t:^testing.T) {
	state := rand.create(7)
	generator := rand.default_random_generator(&state)
	random :: proc(generator:rand.Generator) -> f32 { return rand.float32_range(-50, 50, generator) }

	for _ in 0 ..< 1000 {
		position := [3]f32{random(generator), random(generator), random(generator)}
		scale := [3]f32{random(generator), random(generator), random(generator)}
		axis := linalg.normalize([3]f32{random(generator), random(generator), random(generator)})
		rotation := linalg.quaternion_angle_axis_f32(random(generator), axis)
		offset := [3]f32{random(generator), random(generator), random(generator)}
		view := linalg.matrix4_look_at_f32({random(generator), random(generator), random(generator)}, {0, 0, 0}, {0, 1, 0})

		expected := linalg.matrix4_translate_f32(position) * linalg.matrix4_from_quaternion_f32(rotation) * linalg.matrix4_scale_f32(scale)
		model := calculate_model_matrix(position, rotation, scale)
		expected_offset := expected * linalg.matrix4_translate_f32(offset)
		model_offset := calculate_model_matrix_offset(model, offset)
		expected_depth := (view * expected_offset * [4]f32{0, 0, 0, 1}).z
		depth := view[2, 0] * model_offset[0, 3] + view[2, 1] * model_offset[1, 3] + view[2, 2] * model_offset[2, 3] + view[2, 3] * model_offset[3, 3]

		for row in 0 ..< 4 {
			for column in 0 ..< 4 {
				testing.expectf(t, abs(model[row, column] - expected[row, column]) < 1e-3, "model [%d, %d]: %v, want %v", row, column, model[row, column], expected[row, column])
				testing.expectf(t, abs(model_offset[row, column] - expected_offset[row, column]) < 1e-1, "offset [%d, %d]: %v, want %v", row, column, model_offset[row, column], expected_offset[row, column])
			}
		}
		testing.expectf(t, abs(depth - expected_depth) < 1e-1, "depth: %v, want %v", depth, expected_depth)
	}
}

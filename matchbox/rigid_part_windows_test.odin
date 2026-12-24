#+build windows

package matchbox

import "core:math"
import "core:math/linalg"
import "core:os"
import "core:testing"

// A head with a body skinned to it, and a hat hung off it that is skinned to nothing, half a unit above
HAT_GLTF :: `{"asset":{"version":"2.0"},"buffers":[{"byteLength":96,"uri":"data:application/octet-stream;base64,AAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAAAAAACAPwAAAAAAAAAAAAAAAAAAgD8AAAAAAAAAAAAAAAAAAIA/AAAAAAAAAAAAAAAA"}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":12},{"buffer":0,"byteOffset":48,"byteLength":48}],"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]},{"bufferView":1,"componentType":5121,"count":3,"type":"VEC4"},{"bufferView":2,"componentType":5126,"count":3,"type":"VEC4"}],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"JOINTS_0":1,"WEIGHTS_0":2}}]},{"primitives":[{"attributes":{"POSITION":0}}]}],"nodes":[{"name":"head","translation":[0,1,0],"children":[1]},{"name":"hat","translation":[0,0.5,0],"mesh":1},{"name":"body","mesh":0,"skin":0}],"skins":[{"joints":[0]}],"scenes":[{"nodes":[0,2]}],"scene":0}`

@(test)
an_unskinned_part_follows_the_joint_it_hangs_off :: proc(t:^testing.T) {
	path :: "rigid_part_test.gltf"
	testing.expect(t, os.write_entire_file(path, HAT_GLTF) == nil)
	defer os.remove(path)
	data, ok := read_gltf_model(path, 256)
	if testing.expect(t, ok) == false do return
	defer destroy_model_data(data)
	testing.expect_value(t, len(data.parts), 2)

	hat, body := data.parts[0], data.parts[1]
	if len(hat.skinned_vertices) > 0 do hat, body = body, hat
	testing.expect_value(t, hat.rigid_node, u32(1))
	testing.expect_value(t, body.rigid_node, nil)
	testing.expect(t, linalg.distance(hat.vertices[0].position, [3]f32{0, 1.5, 0}) < 1e-5) // where it stands at rest

	rest := calculate_skeleton_rest_globals(data.skeleton, context.temp_allocator)
	parts := [1]Model_Part{{rigid_node = hat.rigid_node, rest_inverse = linalg.inverse(rest[1])}}
	model := Model{parts = parts[:], skeleton = data.skeleton}
	locals := make([]Transform, len(rest), context.temp_allocator)
	copy(locals, data.skeleton.rest)
	animator:Animator
	animator.pose.globals = make([]matrix[4, 4]f32, len(rest), context.temp_allocator)

	expect_at :: proc(t:^testing.T, model:Model, animator:Animator, locals:[]Transform, want:[3]f32, loc := #caller_location) {
		resolve_skeleton_pose(model, locals, animator.pose.globals, nil)
		got := (calculate_rigid_part_matrix(model, animator, model.parts[0]) * [4]f32{0, 1.5, 0, 1}).xyz
		testing.expectf(t, linalg.distance(got, want) < 1e-5, "the hat is at %v, not %v", got, want, loc = loc)
	}
	expect_at(t, model, animator, locals, {0, 1.5, 0})
	locals[0].rotation = linalg.quaternion_angle_axis_f32(math.PI * 0.5, {0, 0, 1}) // the head tips over to its side
	expect_at(t, model, animator, locals, {-0.5, 1, 0})
	locals[0].position = {2, 1, 0}
	expect_at(t, model, animator, locals, {1.5, 1, 0})
}

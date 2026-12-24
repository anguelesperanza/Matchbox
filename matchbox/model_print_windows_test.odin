#+build windows

package matchbox

import "core:strings"
import "core:testing"

/*The rig development/make_test_skinned_model.py writes: node 1 is an armature and no joint, node 2 is joint 0 of skin 0*/
@(test)
a_skeleton_prints_its_nodes_joints_and_roles :: proc(t:^testing.T) {
	data, ok := read_gltf_model("development/testdata/models/test_arm.glb")
	if testing.expect(t, ok, "the test rig did not read") == false do return
	defer destroy_model_data(data)
	model := Model{skeleton = data.skeleton, animations = data.animations}
	model.skeleton.roles = {.NONE, .NONE, .HIPS, .NONE, .NONE}

	lines := describe_skeleton(model)
	if testing.expect_value(t, len(lines), 7) == false do return
	testing.expect_value(t, lines[0], "model: 5 nodes, 1 skins, 0 parts, 3 clips")
	testing.expect_value(t, lines[3], "   1  -                -  armature")
	testing.expect_value(t, lines[4], "   2  0/0              1  J0  HIPS")

	clips := describe_animations(model)
	if testing.expect_value(t, len(clips), 4) == false do return
	testing.expect_value(t, clips[1], "  [0] Wave                             2.00s  3 tracks")
}

@(test)
a_model_with_nothing_to_print_says_so :: proc(t:^testing.T) {
	testing.expect_value(t, len(describe_skeleton({})), 1)
	testing.expect_value(t, len(describe_animations({})), 1)
	testing.expect(t, strings.contains(describe_animations({animations = {{name = "Walk"}}})[1], "1 clips"))
}

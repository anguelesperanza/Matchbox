#+build windows

package matchbox

import nri "nri"

/*
	The pixel tests' start_device and stop_device (render_target_, screen_pass_, shader_ and skybox_windows_test.odin).
	Their numbers are the ones they had on D3D11 (decision 7 of docs/nri_port_plan.md).

	D3D12 on WARP with NRI's validation on, so a misuse it catches stops the test. A test runs inside one windowless
	frame (begin_gpu_windowless_frame): drawing records into a frame's command buffer, and the read-backs split that
	frame as they do in a game. The caller holds render_queue_lock and puts `mbi` back
*/

@(private)
start_test_gpu :: proc(size := [2]u32{64, 64}, api := nri.GraphicsAPIEnum.D3D12, software := true) -> bool {
	mbi.gpu = {}
	mbi.gpu.callback_context = context
	if !create_gpu_device(api, software = software, validation = true) do return false
	create_gpu_queue_and_frames()
	create_built_in_meshes()
	begin_gpu_windowless_frame(size)
	return true
}

@(private)
stop_test_gpu :: proc() {
	if mbi.gpu.device == nil do return
	end_gpu_windowless_frame()
	destroy_post_state()
	destroy_shadow_map()
	destroy_ambient_occlusion_map(programs = true)
	destroy_skybox_state()
	destroy_built_in_meshes()
	mbi.sprite_mesh, mbi.triangle_mesh, mbi.line_mesh, mbi.circle_mesh, mbi.fade_mesh = {}, {}, {}, {}, {}
	destroy_gpu()
	// What shutdown frees besides the GPU's objects
	delete(mbi.opaque_items)
	delete(mbi.transparent_items)
	delete(mbi.skin_state.rows)
	mbi.skin_state.rows = {} // as instances: the next device's test appends to it
	delete(mbi.instances)
	mbi.instances = {} // a test drawing on several devices in a row (gpu_api_comparison_windows_test.odin) starts the next with none
	delete(mbi.shader_texture_sets)
	mbi.shader_texture_sets = {}
	delete(mbi.shader_values.bytes)
	delete(mbi.shader_values.snapshots)
	mbi.shader_values = {}
}

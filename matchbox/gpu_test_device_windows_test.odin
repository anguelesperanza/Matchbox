#+build windows

package matchbox

import nri "nri"

/*
	The NRI half of the pixel tests' start_device and stop_device (render_target_, screen_pass_, shader_ and
	skybox_windows_test.odin), used when they are built with `-define:MATCHBOX_NRI=true`. The public procs those tests
	call go to whichever path the build has, so the same test checks D3D11 in the default build and NRI in this one,
	with the same numbers (decision 7 of docs/nri_port_plan.md).

	D3D12 on WARP with NRI's validation on, so a misuse it catches stops the test. A test runs inside one windowless
	frame (begin_gpu_windowless_frame): D3D11 could draw into a target with no frame begun, NRI records into a frame's
	command buffer, and the read-backs split that frame as they do in a game. The caller holds render_queue_lock and
	puts `mbi` back, as before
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
	destroy_shadow_map()
	destroy_skybox_state()
	destroy_built_in_meshes()
	mbi.sprite_mesh, mbi.triangle_mesh, mbi.line_mesh, mbi.circle_mesh = {}, {}, {}, {}
	destroy_gpu()
	// What destroy_pipeline frees on D3D11, besides its GPU objects
	delete(mbi.opaque_items)
	delete(mbi.transparent_items)
	delete(mbi.skin_state.rows)
}

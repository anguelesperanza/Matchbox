#+build windows

package matchbox

/*get_gpu_times on PC: after a few frames that draw something, both times are there and plausible, on each API NRI has*/

import "core:log"
import "core:math/linalg"
import "core:sync"
import "core:testing"

import nri "nri"

@(test)
the_gpu_times_arrive_a_few_frames_later :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	saved_backend, saved_opaque, saved_transparent, saved_camera := mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active
	defer mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active = saved_backend, saved_opaque, saved_transparent, saved_camera

	Api :: struct {
		api:nri.GraphicsAPIEnum,
		software:bool,
		name:string,
	}
	for entry in ([3]Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		if !start_test_gpu({256, 256}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		testing.expectf(t, get_gpu_times() == {0, 0}, "%v: no frame has finished, so there is nothing to answer yet", entry.name)
		for _ in 0 ..< MAX_GPU_FRAMES + 2 {
			camera_start(create_screen_camera(256))
			for index in 0 ..< 200 do queue_render(mbi.sprite_mesh, linalg.matrix4_scale_f32({256, 256, 1}), {1, 1, 1, 0.5}, .ALPHA, .NONE, {}, {0, 0, 1, 1}, 0)
			camera_end()
			end_gpu_windowless_frame()
			begin_gpu_windowless_frame({256, 256})
		}
		times := get_gpu_times()
		log.infof("%v: get_gpu_times %v ms", entry.name, times)
		testing.expectf(t, times[0] > 0 && times[0] < 5000, "%v: the CPU time %v ms", entry.name, times[0])
		if mbi.gpu.timer.queries != nil {
			testing.expectf(t, times[1] > 0 && times[1] < 5000, "%v: the GPU time %v ms", entry.name, times[1])
		} else {
			log.infof("%v reports no timestamps", entry.name)
		}
		stop_test_gpu()
	}
}

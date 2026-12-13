#+build windows

package matchbox

/*get_gpu_times on PC: after a few frames that draw something, both times are there and plausible, on each API NRI has*/

import "core:log"
import "core:sync"
import "core:testing"

import nri "nri"

@(test)
the_gpu_times_arrive_a_few_frames_later :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock) // window_size is written below
	defer sync.mutex_unlock(&mbi_lock)
	saved_backend, saved_opaque, saved_transparent, saved_camera := mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active
	defer mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active = saved_backend, saved_opaque, saved_transparent, saved_camera
	// The screen camera's aspect is the window's: left at zero, the camera sees nothing and the frames time an empty pass
	saved_window := mbi.window_size
	defer mbi.window_size = saved_window
	mbi.window_size = {256, 256}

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
			for _ in 0 ..< 200 do render_rectangle({0, 0, 0}, {256, 256}, {1, 1, 1, 0.5})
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

/*The GPU time follows the GPU's work: frames of 400 full-target see-through quads (26 million blended pixels) take far longer than frames that only clear, on each API*/
@(test)
a_heavier_frame_reports_more_gpu_time :: proc(t:^testing.T) {
	sync.mutex_lock(&render_queue_lock)
	defer sync.mutex_unlock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock) // window_size is written below
	defer sync.mutex_unlock(&mbi_lock)
	saved_backend, saved_opaque, saved_transparent, saved_camera := mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active
	defer mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active = saved_backend, saved_opaque, saved_transparent, saved_camera
	// The screen camera's aspect is the window's: left at zero, the camera sees nothing and the frames time an empty pass
	saved_window := mbi.window_size
	defer mbi.window_size = saved_window
	mbi.window_size = {256, 256}

	Api :: struct {
		api:nri.GraphicsAPIEnum,
		software:bool,
		name:string,
	}
	// The newest finished frame's GPU time, after enough frames of `quads` each for the read-back to catch up
	measure :: proc(quads:int) -> f32 {
		slowest:f32
		for frame in 0 ..< MAX_GPU_FRAMES + 4 {
			camera_start(create_screen_camera(256))
			for _ in 0 ..< quads do render_rectangle({0, 0, 0}, {256, 256}, {1, 1, 1, 0.5})
			camera_end()
			end_gpu_windowless_frame()
			begin_gpu_windowless_frame({256, 256})
			// The last few frames' times, the least of them: one frame can be slowed by something else on the machine
			if frame >= MAX_GPU_FRAMES + 1 do slowest = get_gpu_times()[1] if slowest == 0 else min(slowest, get_gpu_times()[1])
		}
		return slowest
	}
	for entry in ([3]Api{{.D3D12, true, "D3D12"}, {.D3D11, true, "D3D11"}, {.VK, false, "Vulkan"}}) {
		mbi.opaque_items, mbi.transparent_items = {}, {}
		if !start_test_gpu({256, 256}, entry.api, entry.software) {
			log.infof("%v did not start, skipped", entry.name)
			continue
		}
		if mbi.gpu.timer.queries == nil {
			log.infof("%v reports no timestamps", entry.name)
			stop_test_gpu()
			continue
		}
		empty := measure(0)
		heavy := measure(400)
		log.infof("%v: GPU time %v ms clearing, %v ms with 400 quads", entry.name, empty, heavy)
		// Measured on 2026-12-13: WARP 0.03 ms clearing and 22 to 33 ms with the quads, the RTX 5080 (Vulkan) 0.0012 and 0.185.
		// Ten times is far inside both, and far outside what an empty pass timed twice would give
		testing.expectf(t, empty > 0 && heavy > empty * 10, "%v: %v ms clearing, %v ms with 400 quads", entry.name, empty, heavy)
		stop_test_gpu()
	}
}

package frame_check

/*
	The frame loop alone: clear, present, resize, minimise, change the window's samples. Written for the NRI port's N2,
	where the NRI path can do nothing else yet, and kept as the smallest program that shows a backend presents at all.
	Run from the repository root:

		odin run examples/frame-check -debug                          D3D11, as the PC is today
		odin run examples/frame-check -debug -define:MATCHBOX_NRI=true   NRI: D3D12, falling back to D3D11
		... -define:MATCHBOX_NRI=true -- vulkan                         forces one API (or d3d11, d3d12): set_graphics_api

	The first three seconds are a fixed colour, sRGB {0.2, 0.4, 0.6}, so a capture can check the bytes (51, 102, 153 on every
	backend); then it cycles, so a frozen picture shows presenting stopped. 1, 2, 4 and 8 ask for that many window
	samples, which a clear cannot show: the point is that the frame target is remade without a crash or a validation
	message. Escape quits.
*/

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"

import mb "../../matchbox"

main :: proc() {
	context.logger = log.create_console_logger(.Info)
	if len(os.args) > 1 {
		switch os.args[1] {
		case "d3d12": mb.set_graphics_api(.D3D12)
		case "d3d11": mb.set_graphics_api(.D3D11)
		case "vulkan": mb.set_graphics_api(.VULKAN)
		case: fmt.panicf("unknown API %q: d3d12, d3d11 or vulkan", os.args[1])
		}
	}
	mb.init("frame check", 640, 400)

	time: f32 = 0
	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do break
		for key, samples in ([4]mb.Key{._1, ._2, ._4, ._8}) {
			if mb.is_key_pressed(key) {
				got := mb.set_window_samples(i32(1) << uint(samples))
				fmt.printfln("asked for %v samples, got %v", i32(1) << uint(samples), got)
			}
		}

		time += mb.get_delta_time()
		color := [4]f32{0.2, 0.4, 0.6, 1}
		if time > 3 do color = {0.2, 0.4 + 0.2 * math.sin(time), 0.6, 1}

		mb.render_start()
		mb.clear_background(color)
		mb.render_end()
	}
	mb.cleanup()
}

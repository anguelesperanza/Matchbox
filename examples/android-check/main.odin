package android_check

/*
	The check for Matchbox on Android (#21): a lit cube turning in 3D under a 2D layer of text and shapes, the two passes
	every game has, through NRI's Vulkan backend on the phone. Built for PC too, as a check that it is one game.

	On screen, top left: the frame count and frame time, the window's size, the display scale, where the finger is and
	whether it is down, and how many times the window was resized. A circle follows the finger and turns green while
	it is held. Back (ESCAPE) quits.

	Things to try on the phone:
	- leave the app (home, or another app) and come back: the frame count carries on and nothing is lost; the log file
	  says when the window went and came back
	- turn the phone: the window is resized, the count of resizes goes up, and the picture fills the new shape

	android_build.bat examples\android-check install, then the log:
	adb shell cat /sdcard/Android/data/org.matchbox.androidcheck/files/matchbox_log.txt
*/

import "core:fmt"
import "core:math"
import "core:math/linalg"

import mb "../../matchbox"

main :: proc() {
	mb.init("android-check", 960, 540)
	defer mb.shutdown()

	cube := mb.create_cube_mesh()
	defer mb.destroy(cube)

	mb.set_lights({mb.create_directional_light({-0.5, -1, -0.7})})
	mb.set_lighting({enabled = true, ambient = {0.25, 0.25, 0.25, 1}})

	font_size := 24 * mb.get_display_scale() / 2 // a phone's scale is 2 to 4; this keeps the text readable on one
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, max(font_size, 16), 1)
	defer mb.destroy(font)

	mb.print("check: started, window", mb.get_window_size(), "display scale", mb.get_display_scale())

	frames := 0
	resizes := 0
	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()
		if mb.is_window_resized() {
			resizes += 1
			mb.print("check: resized to", mb.get_window_size(), "at frame", frames)
		}

		window := mb.get_window_size()
		time := f32(mb.get_time())

		mb.render_start()
		mb.clear_background({0.1, 0.12, 0.18, 1})

		mb.camera_start(mb.create_camera_3d({0, 1.5, 3.5}, {0, 0, 0}))
		mb.render_mesh(cube, linalg.matrix4_rotate_f32(time, linalg.normalize([3]f32{0.3, 1, 0.2})))
		mb.camera_end()

		// A 2D layer in window pixels, the origin at the middle of the screen and +y up
		screen := mb.create_screen_camera(f32(window.y))
		mb.camera_start(screen)
		half := [2]f32{f32(window.x), f32(window.y)} / 2
		line_height := mb.calculate_line_height(font)
		lines := [?]string{
			fmt.tprintf("android-check  frame %d  %.1f ms", frames, mb.get_delta_time() * 1000),
			fmt.tprintf("window %v  scale %.2f", window, mb.get_display_scale()),
			fmt.tprintf("touch %v  %s", mb.get_mouse_position(), "down" if mb.is_mouse_held(.LEFT) else "up"),
			fmt.tprintf("resizes %d", resizes),
		}
		for line, index in lines {
			mb.render_text(font, line, {-half.x + 16, half.y - line_height * f32(index + 1) - 16, 0})
		}

		touch := mb.calculate_mouse_world_position(screen)
		held := mb.is_mouse_held(.LEFT)
		mb.render_circle({touch.x, touch.y, 0}, 40 + 8 * math.sin(time * 4), {0.2, 0.9, 0.3, 1} if held else {0.9, 0.9, 0.9, 0.6})
		mb.render_rectangle({0, -half.y + 40, 0}, {f32(window.x) - 32, 16}, {0.9, 0.5, 0.1, 1})
		mb.camera_end()

		mb.render_end()

		frames += 1
		if frames % 600 == 0 do mb.print("check: frame", frames, "time", mb.get_time())
	}
	mb.print("check: stopped after", frames, "frames")
}

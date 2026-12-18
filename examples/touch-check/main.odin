package touch_check

/*
	The check for the touches (touch.odin, #124): every finger on the screen at once. Built for PC and Android; on a PC
	without a touch screen it only shows the mouse.

	On screen: a ring under each finger with its slot number, a line between the first two with the pinch's distance, a
	small dot where the mouse is (the first finger, as LEFT), and a line of text with the finger count and whether touch
	is the input in use. Each finger landing or lifting is also a "check:" line in the log. Back (ESCAPE) quits.

	Things to try on the phone:
	- two, three, five fingers down: a ring under each, and the count follows
	- lift the first finger while another stays: the other keeps its slot and its ring
	- pinch: the line's number grows and shrinks
	- the mouse dot sits on the first finger down and stays with it until it lifts

	android_build.bat examples\touch-check install, then the log:
	adb shell cat /sdcard/Android/data/org.matchbox.touchcheck/files/matchbox_log.txt
*/

import "core:fmt"

import mb "../../matchbox"

main :: proc() {
	mb.init("touch-check", 960, 540)
	defer mb.shutdown()

	// A phone's display scale is 2 to 4, so the text and the rings grow with it to stay readable under a finger
	scale := max(mb.get_display_scale(), 1)
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 18 * scale, 1)
	defer mb.destroy_font(font)
	mb.print("check: started, window", mb.get_window_size())

	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()

		for slot in 0 ..< mb.MAX_TOUCHES {
			touch := mb.get_touch(slot)
			if touch.pressed do mb.print("check: slot", slot, "down at", touch.position, "id", touch.id, "pressure", touch.pressure)
			if touch.released do mb.print("check: slot", slot, "up at", touch.position)
		}

		size := mb.get_window_size()
		width, height := f32(size.x), f32(size.y)
		// Window pixels (top left, y down) to the screen pass's units: one a pixel, the origin in the middle, y up
		to_screen := proc(position:[2]f32, width, height:f32) -> [3]f32 {
			return {position.x - width / 2, height / 2 - position.y, 0}
		}

		mb.render_start()
		mb.clear_background({0.1, 0.12, 0.18, 1})
		mb.set_screen_height(height)
		mb.screen_start()

		colors := [?][4]f32{{0.95, 0.4, 0.4, 1}, {0.4, 0.85, 0.5, 1}, {0.4, 0.6, 0.95, 1}, {0.95, 0.8, 0.3, 1}, {0.8, 0.5, 0.95, 1}}
		for slot in 0 ..< mb.MAX_TOUCHES {
			touch := mb.get_touch(slot)
			if !touch.active do continue
			color := colors[slot % len(colors)]
			if !touch.held do color.a = 0.4 // lifted this frame
			centre := to_screen(touch.position, width, height)
			mb.render_circle_outline(centre, 60 * scale, 6 * scale, color)
			mb.render_text(font, fmt.tprint(slot), centre + {-8 * scale, 80 * scale, 0}, color)
		}

		if distance, _, ok := mb.calculate_pinch(); ok {
			first, second: mb.Touch
			found := 0
			for slot in 0 ..< mb.MAX_TOUCHES {
				touch := mb.get_touch(slot)
				if !touch.active do continue
				if found == 0 do first = touch
				if found == 1 do second = touch
				found += 1
			}
			start, end := to_screen(first.position, width, height), to_screen(second.position, width, height)
			mb.render_line(start, end, 3 * scale, {1, 1, 1, 0.6})
			mb.render_text(font, fmt.tprintf("%.0f", distance), (start + end) / 2 + {0, 20 * scale, 0}, mb.WHITE)
		}

		mouse := mb.get_mouse_position()
		mb.render_circle(to_screen({f32(mouse.x), f32(mouse.y)}, width, height), 10 * scale, mb.WHITE)

		status := fmt.tprintf("fingers %v   touch in use %v   mouse held %v", mb.get_touch_count(), mb.is_touch_active(), mb.is_mouse_held(.LEFT))
		mb.render_text(font, status, {-width / 2 + 20 * scale, height / 2 - 40 * scale, 0}, mb.WHITE)

		mb.screen_end()
		mb.render_end()
	}
}

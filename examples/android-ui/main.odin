package android_ui

/*
	The check for Matchbox's desktop calls on Android (#72): the UI widgets on a phone, the soft keyboard, the clipboard, a
	link, and a pad's rumble. Built for PC too, where the same buttons do the PC's thing.

	On screen: a text field, and under it Copy (the field to the clipboard), Paste (the clipboard into the field), Link
	(opens https://odin-lang.org) and Rumble (pad 0 for half a second). The status line says what each did, and every
	change is also a "check:" line in the log. Back (ESCAPE) quits; with the keyboard up, Back puts the keyboard away first.

	Things to try on the phone:
	- tap the field: the keyboard comes up. Type, and the letters appear; tap outside the field and the keyboard goes
	- put the keyboard away with Back, then tap the field again: it comes back
	- Copy, then paste into another app; copy in another app, then Paste here

	android_build.bat examples\android-ui install, then the log:
	adb shell cat /sdcard/Android/data/org.matchbox.androidui/files/matchbox_log.txt
*/

import "core:fmt"

import mb "../../matchbox"

main :: proc() {
	mb.init("android-ui", 960, 540)
	defer mb.shutdown()

	// A phone's display scale is 2 to 4: laid out in units of a third of that, the widgets are a thumb's size
	mb.set_ui_scale(max(mb.get_display_scale() / 1.5, 1))

	field: mb.Text_Field
	defer mb.destroy_text_field(&field)
	field.label = "Type here"
	field.placeholder = "tap to type"
	status: mb.Status_Line
	mb.set_status(&status, "Ready", .GOOD)
	mb.print("check: started, window", mb.get_window_size(), "ui scale", mb.get_ui_scale())

	shown := ""
	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) do mb.stop_running()

		mb.ui_frame_start()
		screen := mb.get_screen_rectangle()
		width := min(screen.max.x - screen.min.x - 40, 500)
		x := -width / 2
		top := screen.max.y - 120

		mb.render_start()
		mb.clear_background({0.1, 0.12, 0.18, 1})
		mb.screen_start()

		mb.render_text(mb.get_default_ui_font()^, "Matchbox UI on Android", {x, top, 0}, mb.WHITE)
		top -= 60

		mb.place_text_field(&field, {x, top}, {width, 40})
		mb.update_text_field(&field)
		mb.render_text_field(&field)
		top -= mb.calculate_text_field_height(&field, 40) + 24

		if text := mb.get_text_field_string(&field); text != shown {
			mb.print("check: field is", fmt.tprintf("%q", text))
			delete(shown)
			shown = fmt.aprint(text)
		}

		button_width := (width - 3 * 12) / 4
		buttons := [?]string{"Copy", "Paste", "Link", "Rumble"}
		for name, index in buttons {
			rectangle := mb.create_rectangle({x + f32(index) * (button_width + 12), top}, {button_width, 48})
			if !mb.button(rectangle, name) do continue
			message: string
			switch name {
			case "Copy":
				copied := mb.set_clipboard_text(mb.get_text_field_string(&field))
				message = fmt.tprintf("copied: %v", copied)
			case "Paste":
				pasted := mb.get_clipboard_text()
				mb.set_text_field_text(&field, pasted)
				message = fmt.tprintf("pasted %q", pasted)
			case "Link":
				message = fmt.tprintf("opened the link: %v", mb.open_url("https://odin-lang.org"))
			case "Rumble":
				connected := mb.is_gamepad_connected(0)
				mb.set_gamepad_rumble(1, 1, 0.5, 0)
				message = fmt.tprintf("rumble on pad 0 (connected: %v)", connected)
			}
			mb.set_status(&status, message, .INFO, 5)
			mb.print("check:", message)
		}
		top -= 48 + 24

		mb.render_status(&status, {x, top})

		mb.screen_end()
		mb.render_end()
		mb.ui_frame_end()
	}
	delete(shown)
	mb.print("check: stopped")
}

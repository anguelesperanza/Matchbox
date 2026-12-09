#+build windows

package matchbox

import "core:slice"
import "core:sync"
import "core:testing"
import win "core:sys/windows"
import gi "vendor:windows/GameInput"

/*
	Frame pacing, the fixed step, per-pad sticks and rumble, and the window's title, icon, focus and resize news. The
	window ones use a hidden window of their own; pads are driven with synthetic GameInput states. All write the one
	shared `mbi`, so each takes mbi_lock and puts back what it touched. render_queue_lock as well, first as the others take
	them: the GPU tests put back all of `mbi.backend`, which holds the pads, the window's status and the frame pacing
*/

@(private = "file")
Saved_Platform :: struct {
	clock:          Clock,
	frame_pacing:   Frame_Pacing,
	gamepads:       [MAX_GAMEPADS]Gamepad_State,
	trigger_values: [2]f32,
	window:         win.HWND,
	window_icon:    win.HICON,
	window_size:    [2]i32,
	window_status:  Window_Status,
	did_resize:     bool,
	layout:         Bottom_Screen_Layout,
}

@(private = "file")
save_platform :: proc() -> Saved_Platform {
	sync.mutex_lock(&render_queue_lock)
	sync.mutex_lock(&mbi_lock)
	saved := Saved_Platform{
		mbi.clock, mbi.frame_pacing, mbi.gamepads, {mbi.left_trigger_as_button_value, mbi.right_trigger_as_button_value},
		mbi.window, mbi.window_icon, mbi.window_size, mbi.window_status, mbi.did_resize, mbi.bottom_screen_layout,
	}
	mbi.clock = {}
	mbi.frame_pacing = {}
	mbi.gamepads = {}
	mbi.window_icon = nil
	mbi.window_status = {}
	return saved
}

@(private = "file")
restore_platform :: proc(saved: Saved_Platform) {
	destroy_frame_timer()
	if mbi.window_icon != nil do win.DestroyIcon(mbi.window_icon)
	mbi.clock = saved.clock
	mbi.frame_pacing = saved.frame_pacing
	mbi.gamepads = saved.gamepads
	mbi.left_trigger_as_button_value, mbi.right_trigger_as_button_value = saved.trigger_values.x, saved.trigger_values.y
	mbi.window = saved.window
	mbi.window_icon = saved.window_icon
	mbi.window_size = saved.window_size
	mbi.window_status = saved.window_status
	mbi.did_resize = saved.did_resize
	mbi.bottom_screen_layout = saved.layout
	sync.mutex_unlock(&mbi_lock)
	sync.mutex_unlock(&render_queue_lock)
}

// What init does for the clock, so poll_events' two clock steps can be run alone
@(private = "file")
start_test_clock :: proc() {
	frequency: win.LARGE_INTEGER
	win.QueryPerformanceFrequency(&frequency)
	start_clock(&mbi.clock, read_performance_counter(), u64(frequency))
}

// Runs `frames` of poll_events' wait and tick and gives back each frame's delta time, the first (always 0) left out
@(private = "file")
measure_frames :: proc(frames: int) -> []f32 {
	deltas := make([]f32, frames, context.temp_allocator)
	for &delta in deltas {
		wait_for_next_frame()
		tick_clock(&mbi.clock, read_performance_counter())
		delta = mbi.clock.delta_time
	}
	return deltas[1:]
}

@(test)
the_frame_rate_cap_holds_frames_to_their_time :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)
	start_test_clock()

	set_target_frame_rate(100)
	testing.expect(t, mbi.frame_pacing.timer != nil, "a waitable timer was made")
	// Five frames to settle: a frame late at the start is made up by a short one after it, which would skew the mean
	deltas := measure_frames(66)[5:]
	total: f32
	for delta in deltas do total += delta
	mean := total / f32(len(deltas))
	slice.sort(deltas)
	median := deltas[len(deltas) / 2]
	// Tolerant: other tests run beside this one. Alone it measures 10.000 ms a frame, every frame within a microsecond;
	// under load one frame preempted at the window's edge moves the mean by a sixtieth of a frame
	testing.expectf(t, mean > 0.0096 && mean < 0.0105, "mean frame %.3f ms, wanted 10", mean * 1000)
	testing.expectf(t, median > 0.0095 && median < 0.0105, "median frame %.3f ms, wanted 10", median * 1000)

	// 0 lifts the cap: frames are only as long as the loop
	set_target_frame_rate(0)
	uncapped := measure_frames(11)
	slice.sort(uncapped)
	testing.expectf(t, uncapped[len(uncapped) / 2] < 0.002, "uncapped median %.3f ms", uncapped[len(uncapped) / 2] * 1000)
}

@(test)
a_fixed_step_runs_what_the_frame_pays_for :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)

	step := create_fixed_step(60, max_updates = 4)
	run_frame :: proc(step: ^Fixed_Step, delta_time: f32) -> (updates: int) {
		mbi.clock.frame_count += 1
		mbi.clock.delta_time = delta_time
		for is_fixed_step_due(step) do updates += 1
		return
	}

	// 144 a second: mostly 0 updates a frame, sometimes 1, and 60 over a second
	total := 0
	for _ in 0 ..< 144 do total += run_frame(&step, 1.0 / 144)
	testing.expect(t, total == 59 || total == 60, "60 updates in a second at 144 frames")

	// 30 a second: two a frame, nothing left over
	step = create_fixed_step(60, max_updates = 4)
	testing.expect_value(t, run_frame(&step, 1.0 / 30 + 0.00001), 2)
	testing.expect(t, step.interpolation < 0.01)

	// Half an update left over is half way to the next
	step = create_fixed_step(60, max_updates = 4)
	testing.expect_value(t, run_frame(&step, 1.5 / 60), 1)
	testing.expect(t, abs(step.interpolation - 0.5) < 0.001)

	// Asked again on the same frame, the frame's time is not added twice
	testing.expect(t, is_fixed_step_due(&step) == false)

	// A two-second hitch runs max_updates, not 120, and drops the rest
	step = create_fixed_step(60, max_updates = 4)
	testing.expect_value(t, run_frame(&step, 2), 4)
	testing.expect_value(t, run_frame(&step, 1.0 / 60), 1)
}

@(test)
each_pad_has_its_own_sticks_triggers_and_buttons :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)
	mbi.left_trigger_as_button_value = 0.2
	mbi.right_trigger_as_button_value = 0.2

	state := gi.GamepadState{buttons = {.A}, leftTrigger = 0.5, rightTrigger = 0.1, leftThumbstickX = 1, rightThumbstickY = -0.05}
	update_gamepad_from_state(&mbi.gamepads[2], state)

	testing.expect(t, is_gamepad_pressed(.FACE_DOWN, 2))
	testing.expect(t, is_gamepad_pressed(.FACE_DOWN) == false, "pad 0 is not pad 2")
	testing.expect(t, is_gamepad_held(.LEFT_TRIGGER, 2), "half a pull is past 0.2")
	testing.expect(t, is_gamepad_held(.RIGHT_TRIGGER, 2) == false)
	testing.expect_value(t, get_trigger_value(.LEFT_TRIGGER, 2), 0.5)
	testing.expect_value(t, get_trigger_value(.LEFT_TRIGGER), 0)
	testing.expect_value(t, get_thumbstick_value(.LEFT_THUMBSTICK, 2), [2]f32{1, 0})
	testing.expect_value(t, get_thumbstick_value(.RIGHT_THUMBSTICK, 2), [2]f32{0, 0}) // inside the dead zone
	testing.expect_value(t, get_thumbstick_value(.LEFT_THUMBSTICK, MAX_GAMEPADS), [2]f32{0, 0}) // no such id
	testing.expect(t, is_gamepad_held(.FACE_DOWN, -1) == false)

	// Just past the dead zone is just above 0, not a jump to 0.15
	state = {leftThumbstickX = mbi.thumbstick_settings.dead_zone + 0.01}
	update_gamepad_from_state(&mbi.gamepads[2], state)
	testing.expect(t, is_gamepad_released(.FACE_DOWN, 2))
	testing.expect(t, get_thumbstick_value(.LEFT_THUMBSTICK, 2).x < 0.02)

	testing.expect(t, is_gamepad_connected(2) == false, "values alone are not a pad")
	testing.expect(t, is_gamepad_connected(9) == false)
}

@(test)
a_rumble_stops_by_itself_when_its_time_is_up :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)

	// No pad is plugged in under test, so the end time is set by hand where set_gamepad_rumble would set it
	set_gamepad_rumble(1, 1, 0.5, id = 1)
	testing.expect(t, mbi.gamepads[1].rumble_end_time == nil, "no pad, no rumble")
	mbi.gamepads[1].rumble_end_time = 10.5
	stop_finished_rumbles(10.4)
	testing.expect(t, mbi.gamepads[1].rumble_end_time != nil, "not yet")
	stop_finished_rumbles(10.5)
	testing.expect(t, mbi.gamepads[1].rumble_end_time == nil, "stopped at its time")
}

@(private = "file")
create_hidden_window :: proc() -> win.HWND {
	return win.CreateWindowExW(0, win.L("STATIC"), nil, win.WS_OVERLAPPEDWINDOW, 100, 120, 300, 200, nil, nil, nil, nil)
}

@(test)
the_window_takes_a_title_and_an_icon :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)
	mbi.window = create_hidden_window()
	defer win.DestroyWindow(mbi.window)

	set_window_title("Matchbox — 窓")
	buffer: [64]u16
	length := win.GetWindowTextW(mbi.window, &buffer[0], len(buffer))
	title, _ := win.utf16_to_utf8(buffer[:length], context.temp_allocator)
	testing.expect_value(t, title, "Matchbox — 窓")

	image := Image{width = 2, height = 2, pixels = {{255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}, {0, 0, 0, 0}}}
	set_window_icon(image)
	first := mbi.window_icon
	testing.expect(t, first != nil)
	big := win.HICON(uintptr(win.SendMessageW(mbi.window, win.WM_GETICON, 1, 0)))
	small := win.HICON(uintptr(win.SendMessageW(mbi.window, win.WM_GETICON, 0, 0)))
	testing.expect(t, big == first && small == first, "the window shows it, big and small")

	// The colours went in as Windows' BGRA: read the icon's colour bitmap back
	info := win.ICONINFOEXW{cbSize = size_of(win.ICONINFOEXW)}
	testing.expect(t, bool(win.GetIconInfoExW(first, &info)))
	defer win.DeleteObject(win.HGDIOBJ(info.hbmColor))
	defer win.DeleteObject(win.HGDIOBJ(info.hbmMask))
	header := win.BITMAPINFO{bmiHeader = {biSize = size_of(win.BITMAPINFOHEADER), biWidth = 2, biHeight = -2, biPlanes = 1, biBitCount = 32, biCompression = win.BI_RGB}}
	read_back: [4][4]u8
	screen := win.GetDC(nil)
	defer win.ReleaseDC(nil, screen)
	testing.expect_value(t, win.GetDIBits(screen, info.hbmColor, 0, 2, &read_back[0], &header, win.DIB_RGB_COLORS), 2)
	testing.expect_value(t, read_back[0], [4]u8{0, 0, 255, 255}) // red, as B G R A
	testing.expect_value(t, read_back[2], [4]u8{255, 0, 0, 255}) // blue

	set_window_icon(image) // the one before is destroyed, not leaked
	testing.expect(t, mbi.window_icon != first)
}

@(test)
focus_minimise_and_resize_are_each_frames_news :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)
	mbi.window_size = {640, 360}

	window_event_proc(nil, win.WM_SETFOCUS, 0, 0)
	testing.expect(t, is_window_focused())
	window_event_proc(nil, win.WM_KILLFOCUS, 0, 0)
	testing.expect(t, is_window_focused() == false)

	// Minimised, then restored at the size it had: neither is a resize
	window_event_proc(nil, win.WM_SIZE, win.SIZE_MINIMIZED, 0)
	testing.expect(t, is_window_minimized())
	window_event_proc(nil, win.WM_SIZE, win.SIZE_RESTORED, win.LPARAM(640 | 360 << 16))
	testing.expect(t, is_window_minimized() == false)
	update_window_status()
	testing.expect(t, is_window_resized() == false)

	// A new size is news for the one frame after it, whenever in the frame before it came
	window_event_proc(nil, win.WM_SIZE, win.SIZE_RESTORED, win.LPARAM(800 | 450 << 16))
	testing.expect(t, is_window_resized() == false, "not until the next poll")
	update_window_status()
	testing.expect(t, is_window_resized())
	testing.expect_value(t, get_window_size(), [2]i32{800, 450})
	update_window_status()
	testing.expect(t, is_window_resized() == false, "one frame only")
}

@(test)
the_bottom_screen_is_the_window_only_while_it_fills_it :: proc(t: ^testing.T) {
	saved := save_platform()
	defer restore_platform(saved)
	mbi.window_size = {1280, 720}

	mbi.bottom_screen_layout = .HIDDEN
	testing.expect_value(t, get_bottom_screen_size(), [2]i32{0, 0})
	mbi.bottom_screen_layout = .FULLSCREEN
	testing.expect_value(t, get_bottom_screen_size(), [2]i32{1280, 720})
}

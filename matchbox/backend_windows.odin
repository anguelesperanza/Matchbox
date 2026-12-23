#+build windows

package matchbox

/*
	Backend (PC): what only Windows has, embedded in Backend_State (backend_nri.odin) with `using`. The window and its
	messages, the cursors and icon Windows hands out, GameInput's pads, and the waitable timer frame pacing sleeps on
*/

import "core:time"
import win "core:sys/windows"

import gi "vendor:windows/GameInput"

@(private)
Platform_State :: struct {
	window:win.HWND,
	event_message:^win.MSG,
	windowed_area: win.RECT, // the drawing area in desktop pixels from before FULLSCREEN, put back when the window leaves it
	window_cloaked: bool, // init shows the window cloaked; the first present uncloaks it (show_window)
	window_icon: win.HICON, // set_window_icon's, destroyed when replaced and at shutdown; nil for Windows' own
	cursors:[Cursor_Shape]win.HCURSOR, // loaded at init; nil until then, and WM_SETCURSOR leaves the cursor alone while one is nil
	frame_pacing: Frame_Pacing, // set_target_frame_rate and the wait it makes poll_events do (frame_pacing_windows.odin)
	frame_pacing_settings: Frame_Pacing_Settings,
	present_wait: Present_Wait, // the wait for the monitor vsync makes poll_events do (present_wait_windows.odin)
	present_wait_settings: Present_Wait_Settings,
	audio_output: Audio_Output, // the thread that feeds the speakers (audio_windows.odin)
	audio_output_settings: Audio_Output_Settings,

	// GameInput
	input:^gi.IGameInput,
	gamepads:[MAX_GAMEPADS]Gamepad_State, // by id (gamepad_windows.odin)
}

/*Platform_State's initial values, part of BACKEND_DEFAULTS*/
PLATFORM_DEFAULTS :: Platform_State {
	// The high-resolution timer wakes within about half a millisecond; the rest is spun, which costs a core for that long
	frame_pacing_settings = {spin_seconds = 0.001},
	present_wait_settings = {timeout = 100 * time.Millisecond}, // several frames at any monitor rate, and still short of what feels like a freeze
	// 20 ms: two of the device's own periods, so one late wake is not a gap
	audio_output_settings = {buffer = 20 * time.Millisecond, device_check = time.Second, silent_step = 100 * time.Millisecond},
}

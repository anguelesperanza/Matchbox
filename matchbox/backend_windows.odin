#+build windows

package matchbox

/*
	Backend (PC): what only Windows has, embedded in Backend_State (backend_nri.odin) with `using`. The window and its
	messages, the cursors and icon Windows hands out, GameInput's pads, and the waitable timer frame pacing sleeps on
*/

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

	// GameInput
	input:^gi.IGameInput,
	gamepads:[MAX_GAMEPADS]Gamepad_State, // by id (gamepad_windows.odin)
}

/*Platform_State's initial values, part of BACKEND_DEFAULTS*/
PLATFORM_DEFAULTS :: Platform_State {
	// The high-resolution timer wakes within about half a millisecond; the rest is spun, which costs a core for that long
	frame_pacing_settings = {spin_seconds = 0.001},
}

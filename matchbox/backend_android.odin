#+build linux:android

package matchbox

/*
	Backend (Android): what only Android has, embedded in Backend_State (backend_nri.odin) with `using`. The app
	native_app_glue runs `main` in, the window Android lends it, and the input that arrives on the app's looper.
	Drawing is NRI's Vulkan backend through the same files as the PC (*_nri.odin)
*/

import "core:os"
import "core:sys/android"
import glue "core:sys/android/native_app_glue"
import "core:time"

@(private)
Platform_State :: struct {
	app:^glue.android_app, // native_app_glue's; init takes it
	// nil while Android has taken the window away: the app went to the background or the screen went off. Android can
	// take it at any moment (APP_CMD_TERM_WINDOW), so it is read here and never kept anywhere else
	window:^android.ANativeWindow,
	touch_pointer:Maybe(i32), // the id of the finger standing in for the mouse's LEFT; the first down until it lifts
	frame_pacing:Frame_Pacing, // set_target_frame_rate (frame_pacing_android.odin)
	gamepads:[MAX_GAMEPADS]Gamepad_State, // by id (gamepad_android.odin)
	warned_gaps:bit_set[Android_Gap], // warn_android_gap's, so each gap is logged once a run
	audio_output:Audio_Output, // the thread that feeds the speakers (audio_android.odin)
	audio_output_settings:Audio_Output_Settings,
	log_file:^os.File, // matchbox_log.txt in the app's external files folder: print's lines and the logger's (window_android.odin)
}

/*Platform_State's initial values, part of BACKEND_DEFAULTS*/
PLATFORM_DEFAULTS :: Platform_State {
	audio_output_settings = {
		buffer = 20 * time.Millisecond,
		step = 5 * time.Millisecond,
		stall = 500 * time.Millisecond,
		device_check = time.Second,
		silent_step = 100 * time.Millisecond,
		priority = -16,
	},
}

/*
	What a PC game may call that a phone has nothing for. Each is declared and does the nearest thing, logging one
	warning on first use, so a game written against the PC's API compiles and no gap is silent (the handhelds'
	Target_Gap does the same)
*/
@(private)
Android_Gap :: enum {
	WINDOW, // the window's mode, size, position, title and icon: an app is given the screen
	CURSOR, // no pointer to shape, hide, move or lock
	SHELL, // open_folder: a phone has no file browser
}

@(private)
warn_android_gap :: proc(gap:Android_Gap, message:string) {
	if gap in mbi.warned_gaps do return
	mbi.warned_gaps += {gap}
	log_message(.Warning, "%s", message)
}

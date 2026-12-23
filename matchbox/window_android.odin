#+build linux:android

package matchbox

/*
	Window (Android)
	================
	An app does not make a window: Android lends it one, a little after `main` starts, and takes it back whenever the app
	leaves the screen (another app, the home button, the screen turning off). Everything here follows from that:
	- init waits in the looper until the first window arrives, then starts the GPU on it
	- APP_CMD_TERM_WINDOW destroys the swapchain there and then, while the window is still valid; a swapchain outliving
	  its window is a lost surface at the next present
	- APP_CMD_INIT_WINDOW marks the swapchain for remaking, which render_start does as it would after a resize
	- while there is no window poll_events sleeps in the looper (events_android.odin), so a backgrounded game costs nothing
	The game's width and height are a request a phone cannot meet: the window is the screen, and get_window_size says how
	big it is
*/

import "base:runtime"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:sys/android"
import glue "core:sys/android/native_app_glue"
import java "vendor:android/java"

import nri "nri"

/*
	Android's save folder: the app's internal files folder, the activity's internalDataPath. Already the app's alone, so the
	title is not added; private to the app and kept until it is uninstalled, unlike the external one the log uses (save.odin)
*/
@(private = "file")
calculate_save_folder :: proc(title:string) -> string {
	if mbi.app == nil || mbi.app.activity == nil || mbi.app.activity.internalDataPath == nil do return ""
	return strings.concatenate({string(mbi.app.activity.internalDataPath), "/"})
}

/*Starts Matchbox on the window Android gives the app. `title`, `width` and `height` are for the PC's window and are not used*/
init :: proc(title:string, width:i32, height:i32) {
	mbi.app = glue.app()
	open_log_file()
	mbi.save_folder = calculate_save_folder(title) // the game's own folder for save_bytes (save.odin)
	use_or_create_logger()
	context.logger = mbi.logger

	mbi.is_running = true
	mbi.left_trigger_as_button_value = 0.2
	mbi.right_trigger_as_button_value = 0.2
	mbi.screen_height = mbi.screen_settings.default_height
	mbi.window_status.focused = true

	app := mbi.app
	app.onAppCmd = on_app_command
	app.onInputEvent = on_input_event
	hide_system_bars()
	for mbi.window == nil && app.destroyRequested == 0 do process_looper_events(wait = true)
	if mbi.window == nil {
		stop_running() // closed before it was ever shown
		return
	}
	mbi.window_size = get_android_window_size()

	create_gpu()
	create_built_in_meshes()
	start_clock(&mbi.clock, read_performance_counter(), PERFORMANCE_COUNTER_FREQUENCY)
}

/*Cleans up what Matchbox made. Returning from `main` after this finishes the activity (native_app_glue)*/
shutdown :: proc() {
	stop_audio_output() // first, while what its thread reads is all still there
	destroy_ui_fonts(&mbi.ui.fonts) // the UI's fonts are textures, so they go while there is still a GPU (ui.odin)
	delete(mbi.save_folder) // init's, from the title (save.odin)
	mbi.save_folder = ""
	stop_input_script()
	destroy_engine_state()
	mbi.window = nil
	// Still open when the game brought its own logger, so destroy_engine_logger never ran
	if mbi.log_file != nil {
		os.close(mbi.log_file)
		mbi.log_file = nil
	}
}

/*Takes the app's commands. Runs inside process_looper_events, so between frames: no frame is being recorded*/
@(private)
on_app_command :: proc(app:^glue.android_app, command:i32) {
	switch command {
	case glue.APP_CMD_INIT_WINDOW:
		mbi.window = app.window
		mbi.window_status.minimized = false
		log_message(.Info, "matchbox: Android gave the window, %v x %v", android.ANativeWindow_getWidth(app.window), android.ANativeWindow_getHeight(app.window))
		mbi.did_resize = true // render_start makes the swapchain on it
	case glue.APP_CMD_TERM_WINDOW:
		if mbi.gpu.device != nil {
			mbi.gpu.core.QueueWaitIdle(mbi.gpu.queue)
			destroy_gpu_swapchain()
		}
		mbi.window = nil
		mbi.window_status.minimized = true
		log_message(.Info, "matchbox: Android took the window back after %v frames", mbi.clock.frame_count)
	case glue.APP_CMD_GAINED_FOCUS:
		mbi.window_status.focused = true
		hide_system_bars() // Android can bring the bars back while another app is in front: a dialog, the recents screen
	case glue.APP_CMD_LOST_FOCUS:
		mbi.window_status.focused = false
		release_all_input() // a finger or key lifted while another app had focus never reaches this one
	case glue.APP_CMD_DESTROY:
		stop_running()
	}
}

/*
	Hides the status and navigation bars, so the game has the whole screen and nothing of Android's draws over it.
	Only the UI thread may change them, and `main` runs on the glue's own thread, so this posts the change to the UI
	thread and returns. IMMERSIVE_STICKY lets a swipe from the edge show the bars for a moment and hide them again,
	without the game losing that touch. setSystemUiVisibility is deprecated from API 30 for WindowInsetsController, but
	it still works on 36, and it is the one call that covers API 29 as well, so one path serves every phone Matchbox runs on
*/
@(private)
hide_system_bars :: proc() {
	run_on_ui_thread(hide_system_bars_now, nil, "hiding the system bars")
}

@(private = "file")
hide_system_bars_now :: proc(data:rawptr) {
	window, exception := java.Activity_getWindow(get_java_activity())
	decor:^java.View
	if exception == nil do decor, exception = java.Window_getDecorView(window)
	if exception == nil do exception = java.View_setSystemUiVisibility(decor, {.IMMERSIVE_STICKY, .FULLSCREEN, .HIDE_NAVIGATION, .LAYOUT_STABLE, .LAYOUT_FULLSCREEN, .LAYOUT_HIDE_NAVIGATION})
	if exception != nil do log_java_exception("hiding the system bars", exception)
}

/*
	Handles what is waiting on the app's looper: commands and input. With `wait`, sleeps until at least one thing arrives
	first; without, returns at once when there is nothing
*/
@(private)
process_looper_events :: proc(wait:bool) {
	timeout:i32 = -1 if wait else 0
	source:^glue.android_poll_source
	for android.ALooper_pollOnce(timeout, nil, nil, (^rawptr)(&source)) >= 0 {
		if source != nil do source.process(mbi.app, source)
		if mbi.app.destroyRequested != 0 do return
		timeout = 0 // drain the rest, but do not wait again
		source = nil
	}
}

/*The window's size in pixels, or 0, 0 while there is none*/
@(private)
get_android_window_size :: proc() -> [2]i32 {
	if mbi.window == nil do return {}
	return {android.ANativeWindow_getWidth(mbi.window), android.ANativeWindow_getHeight(mbi.window)}
}

/*The drawing area's size in pixels, which the swapchain and the frame target are made at; 0, 0 skips the frame*/
@(private)
get_client_size :: proc() -> [2]u32 {
	size := get_android_window_size()
	return {u32(max(size.x, 0)), u32(max(size.y, 0))}
}

/*What NRI makes the swapchain on (create_gpu_swapchain)*/
@(private)
get_swapchain_window :: proc() -> nri.Window {
	return {android = {nativeWindow = mbi.window}}
}

/*The PC uncloaks its window after the first frame; Android shows the window itself*/
@(private)
show_window :: proc() {}

// The window's mode, size, position, title and icon are the PC's: Android gives an app the whole screen and puts its name
// and icon in the launcher from the manifest. Each warns once and does nothing

set_window_mode :: proc(mode:Window_Mode) {
	warn_window_gap()
	mbi.window_mode = mode
}

set_window_size :: proc(width:i32, height:i32) {
	warn_window_gap()
}

set_window_position :: proc(position:[2]i32) {
	warn_window_gap()
}

/*Always 0, 0: the window is the screen*/
get_window_position :: proc() -> [2]i32 {
	return {}
}

/*The screen's size in pixels, which on a phone is the window's*/
get_monitor_size :: proc() -> [2]i32 {
	return get_android_window_size()
}

/*0, as the PC answers when Windows does not say: the display's rate needs AChoreographer or JNI, not read yet*/
get_monitor_refresh_rate :: proc() -> i32 {
	return 0
}

set_window_title :: proc(title:string) {
	warn_window_gap()
}

set_window_icon :: proc(image:Image) {
	warn_window_gap()
}

@(private = "file")
warn_window_gap :: proc() {
	warn_android_gap(.WINDOW, "set_window_mode, set_window_size, set_window_position, set_window_title and set_window_icon do nothing on Android")
}

/*
	Makes matchbox_log.txt in the app's external files folder, empty, for print and the logger. A file rather than logcat
	alone: some phones give adb nothing from logcat (the test phone reports every buffer as 0 bytes readable), and
	`adb shell cat /sdcard/Android/data/<package>/files/matchbox_log.txt` reads this one without root
*/
@(private = "file")
open_log_file :: proc() {
	if mbi.app == nil || mbi.app.activity == nil || mbi.app.activity.externalDataPath == nil do return
	folder := string(mbi.app.activity.externalDataPath)
	os.make_directory_all(folder) // Android makes the folder only when something asks for it through Java
	path := strings.concatenate({folder, "/matchbox_log.txt"}, context.temp_allocator)
	file, error := os.open(path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if error == nil do mbi.log_file = file
}

/*One print line in the log file; a no-op before init has opened it*/
@(private)
write_log_file_line :: proc(args:..any) {
	if mbi.log_file == nil do return
	fmt.fprintln(mbi.log_file, ..args)
}

/*The logger init makes when the game has none (use_or_create_logger): the log file, or the console (logcat) without one*/
@(private)
create_engine_logger :: proc(lowest:log.Level) -> log.Logger {
	if mbi.log_file != nil do return log.create_file_logger(mbi.log_file, lowest, allocator = runtime.heap_allocator())
	return log.create_console_logger(lowest, allocator = runtime.heap_allocator())
}

/*Lets go of the logger, and the log file with it: destroy_file_logger closes the file*/
@(private)
destroy_engine_logger :: proc(logger:log.Logger) {
	if mbi.log_file != nil {
		log.destroy_file_logger(logger, runtime.heap_allocator())
		mbi.log_file = nil
	} else {
		log.destroy_console_logger(logger, runtime.heap_allocator())
	}
}

#+build linux:android

package matchbox

/*
	The PC's shell (shell_windows.odin) opens folders and links. On Android a link is an Intent to whatever app views it, sent
	through Java (java_android.odin); a phone has no file browser to show a folder in, so open_folder answers false
*/

import java "vendor:android/java"

/*False on Android: a phone has no file browser for a game to open*/
open_folder :: proc(path:string) -> bool {
	warn_android_gap(.SHELL, "open_folder does nothing on Android: a phone has no file browser to show a folder in")
	return false
}

/*Opens `url` in the app that views it (a browser for https://). False when no app takes it*/
open_url :: proc(url:string) -> bool {
	if java.push_local_frame() != nil do return false
	defer java.pop_local_frame_all()
	exception := start_view_activity(url)
	if exception != nil do log_java_exception("opening a link", exception)
	return exception == nil
}

@(private = "file")
start_view_activity :: proc(url:string) -> (exception:^java.Throwable) {
	uri := java.Uri_parse(java.string_from(url) or_return) or_return
	action := java.string_from(java.Intent_ACTION_VIEW) or_return
	intent := java.Intent_new_String_Uri(action, uri) or_return
	return java.Activity_startActivity_Intent(get_java_activity(), intent)
}

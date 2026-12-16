#+build linux:android

package matchbox

/*
	The PC's shell (shell_windows.odin) opens folders and links. On Android a link is opened by an Intent sent through
	JNI, and a phone has no file browser to show a folder in: both answer false, and the first call warns
*/

/*False on Android: a phone has no file browser for a game to open*/
open_folder :: proc(path:string) -> bool {
	warn_android_gap(.SHELL, "open_folder and open_url do nothing on Android yet")
	return false
}

/*False on Android yet: an Intent needs JNI, which is not written*/
open_url :: proc(url:string) -> bool {
	warn_android_gap(.SHELL, "open_folder and open_url do nothing on Android yet")
	return false
}

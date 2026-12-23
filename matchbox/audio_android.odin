#+build linux:android

package matchbox

/*Android has no sound yet: nothing plays, and the first load or play says so (#149)*/
@(private)
start_audio_output :: proc() -> bool {
	warn_android_gap(.AUDIO, "Audio is silent on Android for now")
	return false
}

@(private)
stop_audio_output :: proc() {
}

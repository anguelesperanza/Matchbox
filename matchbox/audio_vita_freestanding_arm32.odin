#+build freestanding arm32

package matchbox

/*
	Audio (Vita)
	============
	Silent for now (#151). Every call is here with the PC's shape and does nothing, so a game keeps its audio calls and
	compiles; the first load or play logs one warning. No file is read, so a load always succeeds, with an empty Audio
*/

when VITA {

	load_audio :: proc(filename:string) -> (audio:Audio) {
		audio, _ = load_audio_checked(filename)
		return
	}

	load_audio_checked :: proc(filename:string) -> (audio:Audio, ok:bool) {
		warn_target_gap(.AUDIO, "Audio is silent on this target for now")
		return {}, true
	}

	create_audio :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) {
		return load_audio_checked("")
	}

	destroy_audio :: proc(audio:Audio) {
	}

	play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice {
		warn_target_gap(.AUDIO, "Audio is silent on this target for now")
		return {}
	}

	stop_audio :: proc(voice:Audio_Voice) {
	}

	is_audio_playing :: proc(voice:Audio_Voice) -> bool {
		return false
	}

	set_audio_looping :: proc(voice:Audio_Voice, looping:bool) {
	}

	set_audio_volume :: proc(voice:Audio_Voice, volume:f32) {
	}

	get_audio_volume :: proc(voice:Audio_Voice) -> f32 {
		return 0
	}

	set_audio_position :: proc {
		set_audio_position_3d,
		set_audio_position_2d,
	}

	set_audio_position_3d :: proc(voice:Audio_Voice, position:[3]f32) {
	}

	set_audio_position_2d :: proc(voice:Audio_Voice, position:[2]f32) {
	}

	set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation) {
	}

	set_audio_listener :: proc {
		set_audio_listener_3d,
		set_audio_listener_2d,
	}

	set_audio_listener_3d :: proc(position:[3]f32, forward := [3]f32{0, 0, -1}) {
	}

	set_audio_listener_2d :: proc(position:[2]f32) {
	}
}

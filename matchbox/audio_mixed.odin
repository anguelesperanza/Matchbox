#+build windows, linux:android, freestanding arm32

package matchbox

/*
	Audio (PC, Android and the Vita)
	================================
	The calls a game makes, on the targets where the mixer in audio.odin does the mixing. What they change is mbi.audio_mixer,
	which a thread feeding the speakers mixes from, so each holds the lock. The device is opened by the first load: a game with
	no sound never opens one, and one that loads its sounds at the start does not wait for it at the first shot.

	Each target's own file has start_audio_output and stop_audio_output (audio_windows.odin, audio_android.odin,
	audio_vita_freestanding_arm32.odin), and lock_audio, unlock_audio and get_audio_allocator (audio_nri.odin, and the Vita's).

	Inside a `when` for the 3DS, which is freestanding arm32 as the Vita is and has these calls in its own file: its sound chip
	mixes by itself (audio_3ds_freestanding_arm32.odin)
*/

when NRI_TARGET || VITA {

	/*Holds the lock until the end of the scope it is called in*/
	@(private, deferred_none = unlock_audio)
	guard_audio :: proc() {
		lock_audio()
	}

	/*
		The sound `filename` names in assets/audio, WAV or OGG, decoded whole into memory: a minute of 44.1 kHz stereo is 10 MB.
		The caller frees it with destroy_audio
	*/
	load_audio :: proc(filename:string) -> (audio:Audio) {
		ok:bool
		audio, ok = load_audio_checked(filename)
		ensure(ok, "Failed to load audio")
		return
	}

	/*The same as load_audio, but a file that is missing or cannot be read is `ok` = false, with the reason logged, and not a stop*/
	load_audio_checked :: proc(filename:string) -> (audio:Audio, ok:bool) {
		path, found := find_asset(filename, .AUDIO)
		if !found {
			log_message(.Warning, "No such audio file: %s", filename)
			return {}, false
		}
		defer delete(path)
		bytes, read := read_file_bytes(path)
		if !read {
			log_message(.Warning, "Could not read audio file: %s", path)
			return {}, false
		}
		defer delete(bytes)
		audio, ok = create_audio(bytes)
		if !ok do log_message(.Warning, "Not a WAV or OGG this can play: %s", path)
		return
	}

	/*
		A sound from a WAV or OGG file's bytes, for one built into the program with #load. `bytes` is not needed afterwards. False when
		it is neither
	*/
	create_audio :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) {
		allocator := get_audio_allocator()
		if len(bytes) >= 4 && string(bytes[:4]) == "OggS" {
			audio, ok = read_ogg(bytes, allocator)
		} else {
			audio, ok = read_wav(bytes, allocator)
		}
		if ok do start_audio_output()
		return
	}

	/*Frees the sound, ending every voice still playing it*/
	destroy_audio :: proc(audio:Audio) {
		{
			guard_audio()
			end_mixer_voices_of(&mbi.audio_mixer, audio)
		}
		delete(audio.samples, get_audio_allocator())
		close_ogg_stream(audio.stream, get_audio_allocator())
	}

	/*
		Starts `audio` from its beginning, over whatever else is playing, itself included. The voice is for changing or stopping this
		one playing of it, and can be ignored. When MAX_AUDIO_VOICES are playing, the oldest that does not loop makes way
	*/
	play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice {
		if !start_audio_output() do return {}
		guard_audio()
		return start_mixer_voice(&mbi.audio_mixer, audio, settings)
	}

	/*Ends the voice, fading it out over a few milliseconds so it does not click*/
	stop_audio :: proc(voice:Audio_Voice) {
		guard_audio()
		if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.stopping = true
	}

	/*Whether the voice is still playing: false once it reaches its end or is stopped*/
	is_audio_playing :: proc(voice:Audio_Voice) -> bool {
		guard_audio()
		return find_mixer_voice(&mbi.audio_mixer, voice) != nil
	}

	/*Whether the voice starts over at its end. Turned off, it plays to the end it is heading for and stops there*/
	set_audio_looping :: proc(voice:Audio_Voice, looping:bool) {
		guard_audio()
		if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.looping = looping
	}

	/*1 is as recorded, 0 silent (and still playing); above 1 is louder, and distorts where the sum passes what the speakers take*/
	set_audio_volume :: proc(voice:Audio_Voice, volume:f32) {
		guard_audio()
		if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.volume = max(volume, 0)
	}

	/*The volume the voice was given, before any distance; 0 for one that has ended*/
	get_audio_volume :: proc(voice:Audio_Voice) -> f32 {
		guard_audio()
		found := find_mixer_voice(&mbi.audio_mixer, voice)
		return found.volume if found != nil else 0
	}

	/*Where the voice is heard from. Call it each frame for a sound on something that moves*/
	set_audio_position :: proc {
		set_audio_position_3d,
		set_audio_position_2d,
	}

	set_audio_position_3d :: proc(voice:Audio_Voice, position:[3]f32) {
		guard_audio()
		if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.position = position
	}

	set_audio_position_2d :: proc(voice:Audio_Voice, position:[2]f32) {
		set_audio_position_3d(voice, {position.x, position.y, 0})
	}

	/*How the voice fades with distance. Only one with a position does*/
	set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation) {
		guard_audio()
		if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.attenuation = attenuation
	}

	/*
		Where positioned sounds are heard from, and in 3D which way the listener faces, which says what is left and right:

			mb.set_audio_listener(camera.position, mb.calculate_camera_forward(camera))
			mb.set_audio_listener(player.position.xy)   // 2D: left is left on screen
	*/
	set_audio_listener :: proc {
		set_audio_listener_3d,
		set_audio_listener_2d,
	}

	set_audio_listener_3d :: proc(position:[3]f32, forward := [3]f32{0, 0, -1}) {
		guard_audio()
		set_mixer_listener(&mbi.audio_mixer, position, forward)
	}

	set_audio_listener_2d :: proc(position:[2]f32) {
		set_audio_listener_3d({position.x, position.y, 0})
	}
}

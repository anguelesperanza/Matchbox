#+build windows, linux:android

package matchbox

/*
	Audio (PC and Android)
	======================
	The calls a game makes. What they change is mbi.audio_mixer (audio.odin), which the thread feeding the speakers mixes from,
	so each takes mbi.audio_lock. The device is opened by the first load: a game with no sound never opens one, and one that
	loads its sounds at the start does not wait for it at the first shot.

	audio_windows.odin and audio_android.odin have start_audio_output and stop_audio_output.
*/

import "base:runtime"
import "core:c"
import "core:sync"

import stb_vorbis "vendor:stb/vorbis"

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
	// The heap and not context.allocator: poll_events empties that one, and the audio thread reads these until destroy_audio
	allocator := runtime.heap_allocator()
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
		sync.guard(&mbi.audio_lock)
		end_mixer_voices_of(&mbi.audio_mixer, audio)
	}
	delete(audio.samples, runtime.heap_allocator())
}

/*
	Starts `audio` from its beginning, over whatever else is playing, itself included. The voice is for changing or stopping this
	one playing of it, and can be ignored. When MAX_AUDIO_VOICES are playing, the oldest that does not loop makes way
*/
play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice {
	if !start_audio_output() do return {}
	sync.guard(&mbi.audio_lock)
	return start_mixer_voice(&mbi.audio_mixer, audio, settings)
}

/*Ends the voice, fading it out over a few milliseconds so it does not click*/
stop_audio :: proc(voice:Audio_Voice) {
	sync.guard(&mbi.audio_lock)
	if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.stopping = true
}

/*Whether the voice is still playing: false once it reaches its end or is stopped*/
is_audio_playing :: proc(voice:Audio_Voice) -> bool {
	sync.guard(&mbi.audio_lock)
	return find_mixer_voice(&mbi.audio_mixer, voice) != nil
}

/*Whether the voice starts over at its end. Turned off, it plays to the end it is heading for and stops there*/
set_audio_looping :: proc(voice:Audio_Voice, looping:bool) {
	sync.guard(&mbi.audio_lock)
	if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.looping = looping
}

/*1 is as recorded, 0 silent (and still playing); above 1 is louder, and distorts where the sum passes what the speakers take*/
set_audio_volume :: proc(voice:Audio_Voice, volume:f32) {
	sync.guard(&mbi.audio_lock)
	if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.volume = max(volume, 0)
}

/*The volume the voice was given, before any distance; 0 for one that has ended*/
get_audio_volume :: proc(voice:Audio_Voice) -> f32 {
	sync.guard(&mbi.audio_lock)
	found := find_mixer_voice(&mbi.audio_mixer, voice)
	return found.volume if found != nil else 0
}

/*Where the voice is heard from. Call it each frame for a sound on something that moves*/
set_audio_position :: proc {
	set_audio_position_3d,
	set_audio_position_2d,
}

set_audio_position_3d :: proc(voice:Audio_Voice, position:[3]f32) {
	sync.guard(&mbi.audio_lock)
	if found := find_mixer_voice(&mbi.audio_mixer, voice); found != nil do found.position = position
}

set_audio_position_2d :: proc(voice:Audio_Voice, position:[2]f32) {
	set_audio_position_3d(voice, {position.x, position.y, 0})
}

/*How the voice fades with distance. Only one with a position does*/
set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation) {
	sync.guard(&mbi.audio_lock)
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
	sync.guard(&mbi.audio_lock)
	set_mixer_listener(&mbi.audio_mixer, position, forward)
}

set_audio_listener_2d :: proc(position:[2]f32) {
	set_audio_listener_3d({position.x, position.y, 0})
}

/*An OGG Vorbis file's sound, past two channels mixed down to two*/
@(private)
read_ogg :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	error:stb_vorbis.Error
	file := stb_vorbis.open_memory(raw_data(bytes), c.int(len(bytes)), &error, nil)
	if file == nil do return {}, false
	defer stb_vorbis.close(file)

	information := stb_vorbis.get_info(file)
	channels := min(int(information.channels), 2)
	length := int(stb_vorbis.stream_length_in_samples(file))
	if channels == 0 || length == 0 do return {}, false

	samples := make([]i16, length * channels, allocator)
	filled := 0
	for filled < len(samples) {
		frames := stb_vorbis.get_samples_short_interleaved(file, c.int(channels), raw_data(samples[filled:]), c.int(len(samples) - filled))
		if frames == 0 do break // a file cut short: the rest stays silent
		filled += int(frames) * channels
	}
	return {samples, channels, int(information.sample_rate)}, true
}

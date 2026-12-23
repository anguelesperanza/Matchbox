package matchbox

/*
	OGG Vorbis, read with stb_vorbis. Not in audio.odin, whose mixer and WAV reader need no library: stb's comes with Odin for
	the PC, and is built for Android by build_stb_android.bat and for the handhelds by 3ds_build.bat and vita_build.bat.

	Read whole, a minute of stereo is 10 MB. A stream keeps the file as it is, about 1 MB a minute, and decodes it a piece at a
	time while it plays. On PC, Android and the Vita the mixer does that on the sound thread, so a game that stops to load does
	not stop its music. The 3DS has a thread for it (audio_3ds_freestanding_arm32.odin).
*/

import "core:c"

import stb_vorbis "vendor:stb/vorbis"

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

	samples, failed := make([]i16, length * channels, allocator)
	if failed != nil do return {}, false // whole songs are big, and a console's memory is not
	filled := 0
	for filled < len(samples) {
		frames := stb_vorbis.get_samples_short_interleaved(file, c.int(channels), raw_data(samples[filled:]), c.int(len(samples) - filled))
		if frames == 0 do break // a file cut short: the rest stays silent
		filled += int(frames) * channels
	}
	return {samples = samples, channels = channels, sample_rate = int(information.sample_rate)}, true
}

// The frames of a piece the mixer decodes at a time: 23 ms at 44.1 kHz. A constant because it sizes an array
@(private)
OGG_STREAM_FRAMES :: 1024

/*A file being decoded as it plays, from one place. Only the thread that decodes touches it while a voice plays it*/
@(private)
Ogg_Stream :: struct {
	file:^stb_vorbis.vorbis,
	bytes:[]u8, // the file; what stb_vorbis reads from until it is closed
	owns_bytes:bool, // read by load_audio_stream, and so freed with the stream
	channels:int,
	at_end:bool, // nothing is left to decode, unless it is to loop
	piece:[(OGG_STREAM_FRAMES + 1) * 2]i16, // the mixer's: the last frame of the piece before, then this one. The 3DS leaves it
	piece_frames:int,
}

/*
	The song `filename` names in assets/audio, an OGG, decoded as it plays: for music, where load_audio would take 10 MB a
	minute. It is an Audio like any other, for play_audio and every call on its voice, and the caller frees it with
	destroy_audio. The one difference is that it plays once at a time: playing it again starts it over
*/
load_audio_stream :: proc(filename:string) -> (audio:Audio) {
	ok:bool
	audio, ok = load_audio_stream_checked(filename)
	ensure(ok, "Failed to load audio stream")
	return
}

/*The same as load_audio_stream, but a file that is missing or cannot be read is `ok` = false, with the reason logged, and not a stop*/
load_audio_stream_checked :: proc(filename:string) -> (audio:Audio, ok:bool) {
	path, found := find_asset(filename, .AUDIO)
	if !found {
		log_message(.Warning, "No such audio file: %s", filename)
		return {}, false
	}
	defer delete(path)
	bytes, read := read_file_bytes(path, get_audio_allocator())
	if !read {
		log_message(.Warning, "Could not read audio file: %s", path)
		return {}, false
	}
	audio, ok = create_audio_stream(bytes)
	if !ok {
		delete(bytes, get_audio_allocator())
		log_message(.Warning, "Not an OGG this can stream: %s", path)
		return
	}
	audio.stream.owns_bytes = true
	return
}

/*A stream from an OGG file's bytes, for one built into the program with #load. `bytes` must stay until destroy_audio. False when it is not one*/
create_audio_stream :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) {
	audio = open_ogg_stream(bytes, get_audio_allocator()) or_return
	start_audio_output()
	return audio, true
}

@(private)
open_ogg_stream :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	error:stb_vorbis.Error
	file := stb_vorbis.open_memory(raw_data(bytes), c.int(len(bytes)), &error, nil)
	if file == nil do return {}, false
	information := stb_vorbis.get_info(file)
	stream, failed := new(Ogg_Stream, allocator)
	if information.channels == 0 || failed != nil {
		stb_vorbis.close(file)
		free(stream, allocator)
		return {}, false
	}
	stream.file = file
	stream.bytes = bytes
	stream.channels = min(int(information.channels), 2)
	return {stream = stream, channels = stream.channels, sample_rate = int(information.sample_rate)}, true
}

/*Once nothing plays it*/
@(private)
close_ogg_stream :: proc(stream:^Ogg_Stream, allocator := context.allocator) {
	if stream == nil do return
	stb_vorbis.close(stream.file)
	if stream.owns_bytes do delete(stream.bytes, allocator)
	free(stream, allocator)
}

@(private)
rewind_ogg_stream :: proc(stream:^Ogg_Stream) {
	stb_vorbis.seek_start(stream.file)
	stream.at_end = false
	stream.piece_frames = 0
}

/*
	Fills `output` with the next frames and says how many there were: fewer at the end of the file, and then 0, unless it is to
	loop, when they are the first ones again. Never both in one call, so a loop can be turned off right up to its end
*/
@(private)
decode_ogg_stream :: proc(stream:^Ogg_Stream, output:[]i16, looping:bool) -> (frames:int, started_over:bool) {
	frames = int(stb_vorbis.get_samples_short_interleaved(stream.file, c.int(stream.channels), raw_data(output), c.int(len(output))))
	if frames == 0 && looping {
		stb_vorbis.seek_start(stream.file)
		frames = int(stb_vorbis.get_samples_short_interleaved(stream.file, c.int(stream.channels), raw_data(output), c.int(len(output))))
		started_over = true
	}
	stream.at_end = frames == 0
	return
}

/*What the mixer reads from now*/
@(private)
get_ogg_stream_piece :: proc(stream:^Ogg_Stream) -> []i16 {
	return stream.piece[:stream.piece_frames * stream.channels]
}

/*Decodes the next piece, behind the last frame of this one. `moved` is how many frames along that frame was; `more` is false at the end*/
@(private)
advance_ogg_stream :: proc(stream:^Ogg_Stream, looping:bool) -> (moved:int, more:bool) {
	kept := min(stream.piece_frames, 1)
	moved = stream.piece_frames - kept
	copy(stream.piece[:kept * stream.channels], stream.piece[moved * stream.channels:])
	frames, _ := decode_ogg_stream(stream, stream.piece[kept * stream.channels:][:OGG_STREAM_FRAMES * stream.channels], looping)
	stream.piece_frames = kept + frames
	return moved, frames > 0
}

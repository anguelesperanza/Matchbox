package matchbox

/*
	OGG Vorbis, read with stb_vorbis, and MP3, read with dr_mp3 (mp3/mp3.c). Not in audio.odin, whose mixer and WAV reader need no
	library: stb's comes with Odin for the PC, and is built for Android by build_stb_android.bat. 3ds_build.bat and vita_build.bat
	compile both for the handhelds.

	Read whole, a minute of stereo is 10 MB. A stream keeps the file as it is, about 1 MB a minute, and decodes it a piece at a
	time while it plays. On PC, Android and the Vita the mixer does that on the sound thread, so a game that stops to load does
	not stop its music. The 3DS has a thread for it (audio_3ds_freestanding_arm32.odin).
*/

import "core:c"

import "mp3"
import stb_vorbis "vendor:stb/vorbis"

/*Any sound file this reads, whole. By what is in the file and not its name, as a file built in with #load has none*/
@(private)
read_audio :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	if is_ogg(bytes) do return read_ogg(bytes, allocator)
	if is_mp3(bytes) do return read_mp3(bytes, allocator)
	return read_wav(bytes, allocator)
}

@(private)
is_ogg :: proc(bytes:[]u8) -> bool {
	return len(bytes) >= 4 && string(bytes[:4]) == "OggS"
}

/*Asked before dr_mp3 is, which looks through a whole file for anything like a frame and can find one in what is no MP3*/
@(private)
is_mp3 :: proc(bytes:[]u8) -> bool {
	if len(bytes) < 4 do return false
	if string(bytes[:3]) == "ID3" do return true // the title and cover picture, ahead of the sound
	// Or a frame's header at once: eleven set bits, then a version, a layer, a bitrate and a rate, each with one value that means nothing
	return bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0 && bytes[1] & 0x18 != 0x08 && bytes[1] & 0x06 != 0 && bytes[2] & 0xF0 != 0xF0 && bytes[2] & 0x0C != 0x0C
}

/*An MP3 file's sound, without the silence its encoder put at both ends when the file says how much*/
@(private)
read_mp3 :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	channels, sample_rate:c.int
	file := mp3.open(raw_data(bytes), len(bytes), &channels, &sample_rate)
	if file == nil do return {}, false
	defer mp3.close(file)

	length := int(mp3.get_length(file, len(bytes)))
	if length == 0 do return {}, false
	samples, failed := make([]i16, length * int(channels), allocator)
	if failed != nil do return {}, false
	mp3.read(file, raw_data(samples), c.int(length)) // a file cut short: the rest stays silent
	return {samples = samples, channels = int(channels), sample_rate = int(sample_rate)}, true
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
AUDIO_STREAM_FRAMES :: 1024

/*A file being decoded as it plays, from one place. Only the thread that decodes touches it while a voice plays it*/
@(private)
Audio_Stream :: struct {
	// One of these two is open and the other nil
	ogg:^stb_vorbis.vorbis,
	mp3:^mp3.Decoder,
	bytes:[]u8, // the file, which the decoder reads from until it is closed
	owns_bytes:bool, // read by load_audio_stream, and so freed with the stream
	channels:int,
	at_end:bool, // nothing is left to decode, unless it is to loop
	piece:[(AUDIO_STREAM_FRAMES + 1) * 2]i16, // the mixer's: the last frame of the piece before, then this one. The 3DS leaves it
	piece_frames:int,
}

/*
	The song `filename` names in assets/audio, an OGG or MP3, decoded as it plays: for music, where load_audio would take 10 MB a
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
		log_message(.Warning, "Not an OGG or MP3 this can stream: %s", path)
		return
	}
	audio.stream.owns_bytes = true
	return
}

/*A stream from an OGG or MP3 file's bytes, for one built into the program with #load. `bytes` must stay until destroy_audio. False when it is not one*/
create_audio_stream :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) {
	audio = open_audio_stream(bytes, get_audio_allocator()) or_return
	start_audio_output()
	return audio, true
}

@(private)
open_audio_stream :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	stream, failed := new(Audio_Stream, allocator)
	if failed != nil do return {}, false
	stream.bytes = bytes

	channels, sample_rate:c.int
	if is_ogg(bytes) {
		error:stb_vorbis.Error
		stream.ogg = stb_vorbis.open_memory(raw_data(bytes), c.int(len(bytes)), &error, nil)
		if stream.ogg != nil {
			information := stb_vorbis.get_info(stream.ogg)
			channels, sample_rate = information.channels, c.int(information.sample_rate)
		}
	} else if is_mp3(bytes) {
		stream.mp3 = mp3.open(raw_data(bytes), len(bytes), &channels, &sample_rate)
	}
	if channels == 0 {
		close_audio_stream(stream, allocator)
		return {}, false
	}
	stream.channels = min(int(channels), 2)
	return {stream = stream, channels = stream.channels, sample_rate = int(sample_rate)}, true
}

/*Once nothing plays it*/
@(private)
close_audio_stream :: proc(stream:^Audio_Stream, allocator := context.allocator) {
	if stream == nil do return
	if stream.ogg != nil do stb_vorbis.close(stream.ogg)
	if stream.mp3 != nil do mp3.close(stream.mp3)
	if stream.owns_bytes do delete(stream.bytes, allocator)
	free(stream, allocator)
}

@(private)
rewind_audio_stream :: proc(stream:^Audio_Stream) {
	seek_audio_stream_start(stream)
	stream.at_end = false
	stream.piece_frames = 0
}

@(private = "file")
seek_audio_stream_start :: proc(stream:^Audio_Stream) {
	if stream.mp3 != nil do mp3.rewind(stream.mp3)
	else do stb_vorbis.seek_start(stream.ogg)
}

@(private = "file")
read_audio_stream :: proc(stream:^Audio_Stream, output:[]i16) -> (frames:int) {
	if stream.mp3 != nil do return int(mp3.read(stream.mp3, raw_data(output), c.int(len(output) / stream.channels)))
	return int(stb_vorbis.get_samples_short_interleaved(stream.ogg, c.int(stream.channels), raw_data(output), c.int(len(output))))
}

/*
	Fills `output` with the next frames and says how many there were: fewer at the end of the file, and then 0, unless it is to
	loop, when they are the first ones again. Never both in one call, so a loop can be turned off right up to its end
*/
@(private)
decode_audio_stream :: proc(stream:^Audio_Stream, output:[]i16, looping:bool) -> (frames:int, started_over:bool) {
	frames = read_audio_stream(stream, output)
	if frames == 0 && looping {
		seek_audio_stream_start(stream)
		frames = read_audio_stream(stream, output)
		started_over = true
	}
	stream.at_end = frames == 0
	return
}

/*What the mixer reads from now*/
@(private)
get_audio_stream_piece :: proc(stream:^Audio_Stream) -> []i16 {
	return stream.piece[:stream.piece_frames * stream.channels]
}

/*Decodes the next piece, behind the last frame of this one. `moved` is how many frames along that frame was; `more` is false at the end*/
@(private)
advance_audio_stream :: proc(stream:^Audio_Stream, looping:bool) -> (moved:int, more:bool) {
	kept := min(stream.piece_frames, 1)
	moved = stream.piece_frames - kept
	copy(stream.piece[:kept * stream.channels], stream.piece[moved * stream.channels:])
	frames, _ := decode_audio_stream(stream, stream.piece[kept * stream.channels:][:AUDIO_STREAM_FRAMES * stream.channels], looping)
	stream.piece_frames = kept + frames
	return moved, frames > 0
}

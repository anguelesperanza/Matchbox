package matchbox

/*
	Audio
	=====
	Sounds loaded from assets/audio, and any number of them playing at once:

		jump := mb.load_audio("jump.wav")
		music := mb.load_audio("theme.ogg")

		mb.play_audio(jump)                                              // and again before it ends: both are heard
		song := mb.play_audio(music, {looping = true, volume = 0.5})
		mb.set_audio_volume(song, 0.2)
		mb.stop_audio(song)

	A long song is better streamed (load_audio_stream, audio_compressed.odin): decoded as it plays, so only the file is in memory.

	An Audio is the sound itself. Each play_audio starts a voice, one playing of it, and answers with an Audio_Voice to change
	or stop that one by; a game that only wants the noise ignores it. A voice that has ended is not an error to hold on to:
	every call on it does nothing, and is_audio_playing answers false.

	A voice given a position is heard from there: quieter with distance (Audio_Attenuation), and to the left or right of the
	listener, which a game moves with its camera or player (set_audio_listener). One without is heard as recorded.

	It reads WAV, OGG and MP3. For music, prefer an OGG: at the same size it sounds better.

	Each target's output is in its own file: audio_windows.odin, audio_android.odin, audio_vita_freestanding_arm32.odin, and
	audio_3ds_freestanding_arm32.odin, where the 3DS's sound chip does the mixing.

	This file is what no target owns: the types, the WAV reader, and the mixer, which adds the voices into one stereo stream
	and never touches a device. So a test can mix into a slice and read the numbers, and a target's own audio only has to
	hand it a buffer to fill.
*/

import "core:math"
import "core:math/linalg"

// How many voices can play at once: the size of the mixer's array of them. Past it play_audio takes the oldest that does not loop.
// On the 3DS each is one of its sound chip's channels, and it has 24
MAX_AUDIO_VOICES :: 24 when ODIN_OS == .Freestanding && !VITA else 64

/*A sound, whole and decoded, as 16-bit samples: one a frame for mono, left then right for stereo. Or a stream, which has none here. The zero value plays nothing*/
Audio :: struct {
	samples:[]i16,
	stream:^Audio_Stream, // from load_audio_stream; nil for a sound that is whole
	channels:int, // 1 or 2
	sample_rate:int, // frames a second
}

/*One playing of an Audio, from play_audio. The zero value is no voice*/
Audio_Voice :: struct {
	slot:int,
	generation:u32, // which use of the slot this is, so an old voice never changes the one that took its place
}

/*How a positioned sound fades with distance*/
Audio_Attenuation_Model :: enum {
	INVERSE, // as sound does: half as loud at twice the distance (at a rolloff of 1), and never quite silent
	LINEAR, // evenly down to silence at `maximum_distance`; without one it does not fade
	EXPONENTIAL, // the distance to the power of -rolloff: INVERSE at a rolloff of 1, much steeper above it
	NONE, // as loud from anywhere, though still to one side
}

/*Zero in a field means its default*/
Audio_Attenuation :: struct {
	model:Audio_Attenuation_Model,
	minimum_distance:f32, // at full volume up to here, world units; 1
	maximum_distance:f32, // fades no further past here: silent for LINEAR, as quiet as it gets for the others; no limit
	rolloff:f32, // how fast it fades; 1
}

/*What a voice starts with. Zero in a field means its default*/
Audio_Settings :: struct {
	looping:bool,
	volume:f32, // 1; 0 is read as 1, or `{looping = true}` would be a silent loop. set_audio_volume can set a real 0
	position:Maybe([3]f32), // where it is heard from, world space; nil for no place at all. A 2D game leaves z at 0
	attenuation:Audio_Attenuation,
}

@(private)
Audio_Mixer_Voice :: struct {
	audio:Audio,
	playing:bool,
	stopping:bool, // fades out over the next mix, then ends: cut short mid-wave, a sound ends in a click
	mixed:bool, // mixed at least once, so `gains` is where the last mix left off
	cursor:f64, // the frame of `audio` heard next; a fraction when the sample rates differ
	gains:[2]f32, // left and right as the last mix ended
	looping:bool,
	volume:f32,
	position:Maybe([3]f32),
	attenuation:Audio_Attenuation,
	generation:u32,
	order:u64, // counts up with every play, to find the oldest
}

/*Every voice and the listener. The caller keeps two threads out of it at once (audio_mixed.odin's lock)*/
@(private)
Audio_Mixer :: struct {
	voices:[MAX_AUDIO_VOICES]Audio_Mixer_Voice,
	listener_position:[3]f32,
	listener_right:[3]f32, // zero until a listener is set, and read as +X: the way a 2D camera's right is
	plays:u64,
}

/*Puts `audio` in a free slot, or that of a voice fading out, or of the oldest that does not loop. The zero voice when every one loops, or there is nothing to play*/
@(private)
start_mixer_voice :: proc(mixer:^Audio_Mixer, audio:Audio, settings:Audio_Settings) -> Audio_Voice {
	if len(audio.samples) == 0 && audio.stream == nil do return {}
	// A stream is read from one place at a time, so a second play of it starts it over
	if audio.stream != nil {
		for &voice in mixer.voices do if voice.playing && voice.audio.stream == audio.stream do voice.stopping = true
	}

	chosen := -1
	stopping := false
	for &voice, slot in mixer.voices {
		if !voice.playing {
			chosen = slot
			break
		}
		if voice.stopping && !stopping {
			chosen, stopping = slot, true // the game is done with it, so it goes before any the game still wants, loop or not
		}
		if !stopping && !voice.looping && (chosen < 0 || voice.order < mixer.voices[chosen].order) do chosen = slot
	}
	if chosen < 0 do return {}

	mixer.plays += 1
	voice := &mixer.voices[chosen]
	voice^ = {
		audio = audio,
		playing = true,
		looping = settings.looping,
		volume = settings.volume if settings.volume != 0 else 1,
		position = settings.position,
		attenuation = settings.attenuation,
		generation = voice.generation + 1,
		order = mixer.plays,
	}
	return {chosen, voice.generation}
}

/*The voice `handle` names while it still plays, else nil*/
@(private)
find_mixer_voice :: proc(mixer:^Audio_Mixer, handle:Audio_Voice) -> ^Audio_Mixer_Voice {
	if handle.generation == 0 || handle.slot < 0 || handle.slot >= MAX_AUDIO_VOICES do return nil
	voice := &mixer.voices[handle.slot]
	if !voice.playing || voice.stopping || voice.generation != handle.generation do return nil
	return voice
}

/*Ends every voice playing `audio` at once, with no fade, since its samples are about to go*/
@(private)
end_mixer_voices_of :: proc(mixer:^Audio_Mixer, audio:Audio) {
	for &voice in mixer.voices {
		if voice.playing && is_same_audio(voice.audio, audio) do voice.playing = false
	}
}

@(private)
is_same_audio :: proc(a, b:Audio) -> bool {
	return a.stream == b.stream && raw_data(a.samples) == raw_data(b.samples)
}

/*Whether an earlier voice has yet to fade out of the stream `voice` is waiting to start over*/
@(private = "file")
is_stream_taken :: proc(mixer:^Audio_Mixer, voice:^Audio_Mixer_Voice) -> bool {
	for &other in mixer.voices {
		if other.playing && other.audio.stream == voice.audio.stream && other.order < voice.order do return true
	}
	return false
}

@(private)
set_mixer_listener :: proc(mixer:^Audio_Mixer, position, forward:[3]f32) {
	mixer.listener_position = position
	right := linalg.cross(forward, [3]f32{0, 1, 0})
	// Looking straight up or down has no right of its own: keep the last one rather than jump
	if linalg.length(right) > 0.0001 do mixer.listener_right = linalg.normalize(right)
}

/*How loud a sound `distance` away is, 0..1*/
@(private)
calculate_audio_attenuation :: proc(attenuation:Audio_Attenuation, distance:f32) -> f32 {
	nearest := attenuation.minimum_distance if attenuation.minimum_distance > 0 else 1
	rolloff := attenuation.rolloff if attenuation.rolloff > 0 else 1
	limited := attenuation.maximum_distance > nearest
	away := max(distance, nearest)
	if limited do away = min(away, attenuation.maximum_distance)

	switch attenuation.model {
	case .INVERSE: return nearest / (nearest + rolloff * (away - nearest))
	case .LINEAR:
		if !limited do return 1
		return clamp(1 - rolloff * (away - nearest) / (attenuation.maximum_distance - nearest), 0, 1)
	case .EXPONENTIAL: return math.pow(away / nearest, -rolloff)
	case .NONE: return 1
	}
	return 1
}

/*What a voice's left and right are multiplied by*/
@(private)
calculate_voice_gains :: proc(mixer:Audio_Mixer, voice:Audio_Mixer_Voice) -> [2]f32 {
	position, placed := voice.position.?
	if !placed do return {voice.volume, voice.volume}

	offset := position - mixer.listener_position
	distance := linalg.length(offset)
	right := mixer.listener_right if mixer.listener_right != {} else [3]f32{1, 0, 0}

	side:f32 // -1 is hard left, 1 hard right
	if distance > 0 {
		side = linalg.dot(offset, right) / distance
		// Eased in over the nearest distance, or a sound passing through the listener would jump from ear to ear
		nearest := voice.attenuation.minimum_distance if voice.attenuation.minimum_distance > 0 else 1
		side *= min(distance / nearest, 1)
	}

	level := voice.volume * calculate_audio_attenuation(voice.attenuation, distance)
	// The near ear stays as it is and the far one drops, to a fifth and not to nothing: a sound in one ear alone is unnatural on headphones
	return {level * (1 - 0.8 * max(side, 0)), level * (1 - 0.8 * max(-side, 0))}
}

/*
	Fills `output`, stereo (left then right), with the next of every voice at `sample_rate`, and moves them on. Volumes glide
	from where the last call left them to where they are now, since a jump between two samples is heard as a click. The sum
	is kept to -1..1
*/
@(private)
mix_audio :: proc(mixer:^Audio_Mixer, output:[]f32, sample_rate:int) {
	for &sample in output do sample = 0
	frame_count := len(output) / 2
	if frame_count == 0 || sample_rate <= 0 do return

	for &voice in mixer.voices {
		if !voice.playing do continue
		stream := voice.audio.stream
		if stream != nil && !voice.mixed {
			if is_stream_taken(mixer, &voice) do continue
			rewind_audio_stream(stream)
		}

		target := [2]f32{} if voice.stopping else calculate_voice_gains(mixer^, voice)
		gains := voice.gains if voice.mixed else target // a new voice starts at its volume: its first sample is usually near zero
		glide := (target - gains) / f32(frame_count)

		_, placed := voice.position.?
		samples := voice.audio.samples if stream == nil else get_audio_stream_piece(stream)
		channels := voice.audio.channels
		length := len(samples) / channels
		step := f64(voice.audio.sample_rate) / f64(sample_rate)

		for frame in 0 ..< frame_count {
			// From a stream's last frame on, what it is blended with is in the next piece
			for stream != nil && voice.cursor >= f64(length - 1) {
				moved, more := advance_audio_stream(stream, voice.looping)
				voice.cursor -= f64(moved)
				samples = get_audio_stream_piece(stream)
				length = len(samples) / channels
				if !more do break
			}
			if voice.cursor >= f64(length) {
				if !voice.looping || stream != nil {
					voice.playing = false
					break
				}
				voice.cursor = math.mod(voice.cursor, f64(length))
			}
			current := int(voice.cursor)
			next := current + 1
			if next >= length do next = 0 if voice.looping && stream == nil else current
			blend := f32(voice.cursor - f64(current))

			// The straight line between the two samples either side, which is what plays a 44.1 kHz file at 48
			left := math.lerp(f32(samples[current * channels]), f32(samples[next * channels]), blend) / 32768
			right := left
			if channels == 2 {
				right = math.lerp(f32(samples[current * 2 + 1]), f32(samples[next * 2 + 1]), blend) / 32768
				// A thing in the world is one place: its own left and right would fight the listener's
				if placed {
					left = (left + right) * 0.5
					right = left
				}
			}

			gains += glide
			output[frame * 2] += left * gains.x
			output[frame * 2 + 1] += right * gains.y
			voice.cursor += step
		}

		voice.gains = target
		voice.mixed = true
		if voice.stopping do voice.playing = false
	}

	for &sample in output do sample = clamp(sample, -1, 1)
}

/*
	A WAV file's sound: 8, 16, 24 or 32-bit PCM or 32-bit float, at any rate. Past two channels the first two are kept, which are
	the front left and right. False when it is not one of those
*/
@(private)
read_wav :: proc(bytes:[]u8, allocator := context.allocator) -> (audio:Audio, ok:bool) {
	read_u16 :: proc(bytes:[]u8) -> u16 {
		return u16(bytes[0]) | u16(bytes[1]) << 8
	}
	read_u32 :: proc(bytes:[]u8) -> u32 {
		return u32(read_u16(bytes)) | u32(read_u16(bytes[2:])) << 16
	}

	if len(bytes) < 12 || string(bytes[:4]) != "RIFF" || string(bytes[8:12]) != "WAVE" do return {}, false

	format, channels, bits:u16
	sample_rate:u32
	data:[]u8
	rest := bytes[12:]
	for len(rest) >= 8 {
		name := string(rest[:4])
		// A recorder that was stopped short leaves a size longer than the file: take what is there
		size := int(min(u64(read_u32(rest[4:])), u64(len(rest) - 8)))
		chunk := rest[8:][:size]
		switch name {
		case "fmt ":
			if size < 16 do return {}, false
			format = read_u16(chunk)
			channels = read_u16(chunk[2:])
			sample_rate = read_u32(chunk[4:])
			bits = read_u16(chunk[14:])
			if format == 0xFFFE && size >= 26 do format = read_u16(chunk[24:]) // WAVE_FORMAT_EXTENSIBLE: the real one is further on
		case "data":
			data = chunk
		}
		rest = rest[min(8 + size + size % 2, len(rest)):] // chunks start on even bytes
	}

	PCM :: 1
	FLOAT :: 3
	if channels == 0 || sample_rate == 0 do return {}, false
	switch {
	case format == PCM && (bits == 8 || bits == 16 || bits == 24 || bits == 32):
	case format == FLOAT && bits == 32:
	case: return {}, false
	}

	sample_size := int(bits) / 8
	frame_size := sample_size * int(channels)
	frame_count := len(data) / frame_size
	if frame_count == 0 do return {}, false

	kept := min(int(channels), 2)
	samples, failed := make([]i16, frame_count * kept, allocator)
	if failed != nil do return {}, false
	for frame in 0 ..< frame_count {
		for channel in 0 ..< kept {
			at := data[frame * frame_size + channel * sample_size:]
			sample:i16
			switch {
			case format == FLOAT: sample = i16(clamp(transmute(f32)read_u32(at), -1, 1) * 32767)
			case bits == 8: sample = i16((int(at[0]) - 128) * 256) // the one size WAV stores unsigned
			case: sample = i16(read_u16(at[sample_size - 2:])) // the top 16 bits
			}
			samples[frame * kept + channel] = sample
		}
	}
	return {samples = samples, channels = kept, sample_rate = int(sample_rate)}, true
}

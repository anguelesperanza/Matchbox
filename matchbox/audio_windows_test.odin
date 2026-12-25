#+build windows

package matchbox

/*
	The mixer and the file readers, by their numbers: each test has a mixer of its own, and none opens a device.
	examples/audio-check is the one that makes a noise
*/

import "core:math"
import "core:slice"
import "core:testing"

/*A mono sound that is `value` throughout, at 48 kHz*/
@(private = "file")
make_steady_audio :: proc(value:i16, frames:int) -> Audio {
	samples := make([]i16, frames, context.temp_allocator)
	for &sample in samples do sample = value
	return {samples = samples, channels = 1, sample_rate = 48000}
}

@(private = "file")
expect_near :: proc(t:^testing.T, got, wanted:f32, what:string, tolerance:f32 = 0.0005, location := #caller_location) {
	testing.expectf(t, abs(got - wanted) <= tolerance, "%s: got %v, wanted %v", what, got, wanted, loc = location)
}

@(test)
two_plays_of_one_sound_are_both_heard :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	audio := make_steady_audio(8192, 1000) // a quarter of full
	first := start_mixer_voice(&mixer, audio, {})
	second := start_mixer_voice(&mixer, audio, {volume = 0.5})
	testing.expect(t, first != second, "two plays share a voice")

	output:[64]f32
	mix_audio(&mixer, output[:], 48000)
	for sample in output do expect_near(t, sample, 0.375, "the sum")
}

@(test)
a_sum_past_full_is_clamped :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	audio := make_steady_audio(-30000, 1000)
	for _ in 0 ..< 3 do start_mixer_voice(&mixer, audio, {})
	output:[64]f32
	mix_audio(&mixer, output[:], 48000)
	for sample in output do testing.expect_value(t, sample, -1)
}

@(test)
a_sound_ends_after_its_length_and_its_voice_goes_stale :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	audio := make_steady_audio(16384, 10)
	voice := start_mixer_voice(&mixer, audio, {})
	output:[32]f32 // 16 frames
	mix_audio(&mixer, output[:], 48000)
	expect_near(t, output[9 * 2], 0.5, "the last frame")
	testing.expect_value(t, output[10 * 2], 0)
	testing.expect(t, find_mixer_voice(&mixer, voice) == nil, "it still plays")

	// The next sound takes the same slot, and the old voice must not name it
	next := start_mixer_voice(&mixer, audio, {})
	testing.expect_value(t, next.slot, voice.slot)
	testing.expect(t, find_mixer_voice(&mixer, voice) == nil, "the old voice names the new sound")
	testing.expect(t, find_mixer_voice(&mixer, next) != nil, "the new voice does not")
}

@(test)
a_loop_carries_on_from_its_start :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	samples := [3]i16{0, 8192, 16384}
	voice := start_mixer_voice(&mixer, {samples = samples[:], channels = 1, sample_rate = 48000}, {looping = true})
	output:[14]f32
	mix_audio(&mixer, output[:], 48000)
	for wanted, frame in ([7]f32{0, 0.25, 0.5, 0, 0.25, 0.5, 0}) do expect_near(t, output[frame * 2], wanted, "a looped frame")

	// Turned off, it plays to its end and stops
	find_mixer_voice(&mixer, voice).looping = false
	mix_audio(&mixer, output[:], 48000)
	expect_near(t, output[1 * 2], 0.5, "the rest of the last time round")
	testing.expect_value(t, output[2 * 2], 0)
	testing.expect(t, find_mixer_voice(&mixer, voice) == nil, "it still plays")
}

@(test)
a_sound_at_half_the_rate_plays_at_its_own_speed :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	samples := [4]i16{0, 8192, 16384, 24576}
	start_mixer_voice(&mixer, {samples = samples[:], channels = 1, sample_rate = 24000}, {})
	output:[20]f32
	mix_audio(&mixer, output[:], 48000)
	for wanted, frame in ([10]f32{0, 0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.75, 0, 0}) do expect_near(t, output[frame * 2], wanted, "a resampled frame")
}

@(test)
stereo_keeps_its_sides_and_a_placed_one_does_not :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	samples := [8]i16{16384, 0, 16384, 0, 16384, 0, 16384, 0} // left only
	output:[4]f32
	voice := start_mixer_voice(&mixer, {samples = samples[:], channels = 2, sample_rate = 48000}, {looping = true})
	mix_audio(&mixer, output[:], 48000)
	expect_near(t, output[0], 0.5, "left")
	expect_near(t, output[1], 0, "right")

	find_mixer_voice(&mixer, voice).position = [3]f32{0, 0, 0}
	mix_audio(&mixer, output[:], 48000)
	expect_near(t, output[2], 0.25, "left, placed at the listener")
	expect_near(t, output[3], 0.25, "right, placed at the listener")
}

@(test)
a_placed_sound_fades_with_distance_and_leans_to_its_side :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	voice := Audio_Mixer_Voice{volume = 1, position = [3]f32{10, 0, 0}}
	gains := calculate_voice_gains(mixer, voice)
	expect_near(t, gains.y, 0.1, "right, ten units off")
	expect_near(t, gains.x, 0.02, "left, a fifth of it")

	// Facing -X, what is at -Z is on the right
	set_mixer_listener(&mixer, {0, 0, 0}, {-1, 0, 0})
	voice.position = [3]f32{0, 0, -4}
	gains = calculate_voice_gains(mixer, voice)
	expect_near(t, gains.y, 0.25, "right, after the turn")
	expect_near(t, gains.x, 0.05, "left, after the turn")

	// Straight up keeps the last sides
	set_mixer_listener(&mixer, {0, 0, 0}, {0, 1, 0})
	testing.expect_value(t, calculate_voice_gains(mixer, voice), gains)

	voice.position = nil
	testing.expect_value(t, calculate_voice_gains(mixer, voice), [2]f32{1, 1})
}

@(test)
each_attenuation_model_follows_its_curve :: proc(t:^testing.T) {
	expect_near(t, calculate_audio_attenuation({}, 0.5), 1, "nearer than the nearest")
	expect_near(t, calculate_audio_attenuation({}, 2), 0.5, "INVERSE at 2")
	expect_near(t, calculate_audio_attenuation({minimum_distance = 2, rolloff = 2}, 4), 1.0 / 3, "INVERSE, rolloff 2")
	expect_near(t, calculate_audio_attenuation({maximum_distance = 4}, 100), 0.25, "INVERSE past its limit")
	linear := Audio_Attenuation{model = .LINEAR, maximum_distance = 21}
	expect_near(t, calculate_audio_attenuation(linear, 11), 0.5, "LINEAR half way")
	expect_near(t, calculate_audio_attenuation(linear, 30), 0, "LINEAR past its limit")
	expect_near(t, calculate_audio_attenuation({model = .LINEAR}, 30), 1, "LINEAR with no limit")
	expect_near(t, calculate_audio_attenuation({model = .EXPONENTIAL, rolloff = 2}, 3), 1.0 / 9, "EXPONENTIAL")
	expect_near(t, calculate_audio_attenuation({model = .NONE}, 1000), 1, "NONE")
}

@(test)
a_volume_change_and_a_stop_glide :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	handle := start_mixer_voice(&mixer, make_steady_audio(16384, 4800), {})
	output:[200]f32
	mix_audio(&mixer, output[:], 48000)

	largest_step :: proc(output:[]f32, before:f32) -> (step:f32) {
		last := before
		for frame in 0 ..< len(output) / 2 {
			step = max(step, abs(output[frame * 2] - last))
			last = output[frame * 2]
		}
		return
	}
	find_mixer_voice(&mixer, handle).volume = 0.2
	mix_audio(&mixer, output[:], 48000)
	testing.expect(t, largest_step(output[:], 0.5) < 0.0045, "the volume jumped")
	expect_near(t, output[198], 0.1, "the new volume")

	find_mixer_voice(&mixer, handle).stopping = true
	testing.expect(t, find_mixer_voice(&mixer, handle) == nil, "a stopped voice still answers")
	mix_audio(&mixer, output[:], 48000)
	testing.expect(t, largest_step(output[:], 0.1) < 0.0015, "the stop jumped")
	expect_near(t, output[198], 0, "the end of the stop")
	mix_audio(&mixer, output[:], 48000)
	testing.expect_value(t, output[0], 0)
}

@(test)
a_full_mixer_gives_up_its_oldest_one_shot :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	audio := make_steady_audio(100, 1000)
	loop := start_mixer_voice(&mixer, audio, {looping = true})
	oldest := start_mixer_voice(&mixer, audio, {})
	for _ in 2 ..< MAX_AUDIO_VOICES do start_mixer_voice(&mixer, audio, {})
	extra := start_mixer_voice(&mixer, audio, {})
	testing.expect_value(t, extra.slot, oldest.slot)
	testing.expect(t, find_mixer_voice(&mixer, loop) != nil, "the loop was taken")
	testing.expect(t, find_mixer_voice(&mixer, oldest) == nil, "the oldest still plays")

	for &voice in mixer.voices do voice.looping = true
	testing.expect_value(t, start_mixer_voice(&mixer, audio, {}), Audio_Voice{})
}

@(test)
destroying_a_sound_ends_only_its_voices :: proc(t:^testing.T) {
	mixer:Audio_Mixer
	gone, kept := make_steady_audio(100, 100), make_steady_audio(100, 100)
	first := start_mixer_voice(&mixer, gone, {looping = true})
	second := start_mixer_voice(&mixer, kept, {looping = true})
	end_mixer_voices_of(&mixer, gone)
	testing.expect(t, find_mixer_voice(&mixer, first) == nil, "a freed sound still plays")
	testing.expect(t, find_mixer_voice(&mixer, second) != nil, "another sound was ended with it")
	testing.expect_value(t, start_mixer_voice(&mixer, {}, {}), Audio_Voice{})
}

/*A WAV with an odd-sized chunk before its data, which is where a reader that forgets the padding goes wrong*/
@(private = "file")
make_wav :: proc(format, channels, bits:u16, data:[]u8, extensible := false, claimed_size := -1) -> []u8 {
	bytes := make([dynamic]u8, context.temp_allocator)
	put :: proc(bytes:^[dynamic]u8, value:u32, size:int) {
		for i in 0 ..< size do append(bytes, u8(value >> uint(i * 8)))
	}
	append(&bytes, "RIFF")
	put(&bytes, 0, 4)
	append(&bytes, "WAVELIST")
	put(&bytes, 3, 4)
	append(&bytes, "abc\x00fmt ")
	put(&bytes, 40 if extensible else 16, 4)
	put(&bytes, 0xFFFE if extensible else u32(format), 2)
	put(&bytes, u32(channels), 2)
	put(&bytes, 22050, 4)
	put(&bytes, 22050 * u32(channels) * u32(bits) / 8, 4)
	put(&bytes, u32(channels * bits / 8), 2)
	put(&bytes, u32(bits), 2)
	if extensible {
		put(&bytes, 22, 2)
		put(&bytes, u32(bits), 2)
		put(&bytes, 3, 4)
		put(&bytes, u32(format), 2)
		for _ in 0 ..< 14 do append(&bytes, 0)
	}
	append(&bytes, "data")
	put(&bytes, u32(claimed_size) if claimed_size >= 0 else u32(len(data)), 4)
	append(&bytes, ..data)
	return bytes[:]
}

@(test)
every_wav_sample_size_reads_the_same :: proc(t:^testing.T) {
	expect_samples :: proc(t:^testing.T, bytes:[]u8, channels:int, wanted:[]i16, what:string) {
		audio, ok := read_wav(bytes, context.temp_allocator)
		testing.expectf(t, ok, "%s was refused", what)
		testing.expect_value(t, audio.channels, channels)
		testing.expect_value(t, audio.sample_rate, 22050)
		testing.expectf(t, len(audio.samples) == len(wanted), "%s: %v samples, wanted %v", what, len(audio.samples), len(wanted))
		for sample, i in audio.samples do testing.expectf(t, abs(int(sample) - int(wanted[i])) <= 1, "%s: sample %v is %v, wanted %v", what, i, sample, wanted[i])
	}
	expect_samples(t, make_wav(1, 1, 8, {128, 192, 0}), 1, {0, 16384, -32768}, "8-bit")
	expect_samples(t, make_wav(1, 2, 16, {0, 0x40, 0, 0xC0}), 2, {16384, -16384}, "16-bit stereo")
	expect_samples(t, make_wav(1, 1, 24, {9, 0, 0x40, 9, 0, 0xC0}), 1, {16384, -16384}, "24-bit")
	expect_samples(t, make_wav(1, 1, 32, {9, 9, 0, 0x40}), 1, {16384}, "32-bit")
	halves := transmute([8]u8)[2]f32{0.5, -0.5}
	expect_samples(t, make_wav(3, 1, 32, halves[:]), 1, {16384, -16384}, "float")
	expect_samples(t, make_wav(3, 1, 32, halves[:], extensible = true), 1, {16384, -16384}, "extensible float")
	expect_samples(t, make_wav(1, 3, 16, {1, 0, 2, 0, 3, 0, 4, 0, 5, 0, 6, 0}), 2, {1, 2, 4, 5}, "three channels")
	expect_samples(t, make_wav(1, 1, 16, {1, 0, 2, 0}, claimed_size = 5000), 1, {1, 2}, "a file cut short")
}

@(test)
what_is_not_a_sound_is_refused :: proc(t:^testing.T) {
	refused :: proc(t:^testing.T, bytes:[]u8, what:string) {
		_, ok := create_audio(bytes)
		testing.expectf(t, !ok, "%s was read", what)
	}
	refused(t, {}, "nothing")
	refused(t, transmute([]u8)string("RIFF"), "four letters")
	refused(t, transmute([]u8)string("ID3 an mp3 file's first bytes"), "an MP3")
	refused(t, transmute([]u8)string("OggS and then no sound"), "a broken OGG")
	refused(t, make_wav(2, 1, 4, {1, 2, 3, 4}), "ADPCM")
	refused(t, make_wav(1, 0, 16, {1, 2, 3, 4}), "no channels")
	refused(t, make_wav(1, 1, 16, {}), "no samples")
	whole := make_wav(1, 1, 16, {1, 0, 2, 0})
	for length in 0 ..< len(whole) - 4 do refused(t, whole[:length], "part of a file") // and none reads past its end
}

@(test)
a_stereo_mix_goes_to_the_devices_channels :: proc(t:^testing.T) {
	mix := [4]f32{0.5, 0.25, -0.5, 0}
	mono:[2]f32
	spread_stereo(mix[:], mono[:], 1)
	testing.expect_value(t, mono, [2]f32{0.375, -0.25})
	surround := [12]f32{9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9}
	spread_stereo(mix[:], surround[:], 6)
	testing.expect_value(t, surround, [12]f32{0.5, 0.25, 0, 0, 0, 0, -0.5, 0, 0, 0, 0, 0})
}

/*A 440 Hz sine at 44.1 kHz has to come out of the mixer at 48 kHz as a 440 Hz sine, checked against the sine itself*/
@(test)
a_44100_sound_keeps_its_pitch_at_48000 :: proc(t:^testing.T) {
	samples := make([]i16, 44100, context.temp_allocator)
	for &sample, i in samples do sample = i16(16384 * math.sin(math.TAU * 440 * f64(i) / 44100))
	mixer:Audio_Mixer
	start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 44100}, {})
	output := make([]f32, 960, context.temp_allocator)
	worst:f64
	for block in 0 ..< 90 {
		mix_audio(&mixer, output, 48000)
		for i in 0 ..< 480 do worst = max(worst, abs(f64(output[i * 2]) - 0.5 * math.sin(math.TAU * 440 * f64(block * 480 + i) / 48000)))
	}
	testing.expectf(t, worst < 0.001, "off by up to %v", worst)
}

/*Stopped a moment ago and still fading, a loop held its slot, and the oldest sound still wanted was cut off in its place*/
@(test)
a_fading_voice_makes_way_before_a_playing_one :: proc(t:^testing.T) {
	samples := make([]i16, 48000, context.temp_allocator)
	mixer:Audio_Mixer
	oldest := start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 48000}, {})
	loop := start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 48000}, {looping = true})
	for _ in 2 ..< MAX_AUDIO_VOICES do start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 48000}, {})
	find_mixer_voice(&mixer, loop).stopping = true

	newest := start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 48000}, {})
	testing.expect_value(t, newest.slot, loop.slot)
	testing.expect(t, find_mixer_voice(&mixer, oldest) != nil)
	start_mixer_voice(&mixer, {samples = samples, channels = 1, sample_rate = 48000}, {})
	testing.expect(t, find_mixer_voice(&mixer, oldest) == nil)
}

// A third of a second of two rising tones, stereo at 44.1 kHz, so no two places in it are alike and its length is no whole number of pieces
@(private = "file")
SWEEP_OGG :: #load("testdata/audio/sweep.ogg")

// The same sound from ffmpeg's LAME, at one bitrate throughout and at one that varies. Both say how much silence the encoder added
@(private = "file")
SWEEP_MP3 :: #load("testdata/audio/sweep.mp3")

@(private = "file")
SWEEP_VBR_MP3 :: #load("testdata/audio/sweep_vbr.mp3")

@(private = "file")
SWEEPS := [?][]u8{SWEEP_OGG, SWEEP_MP3, SWEEP_VBR_MP3}

/*Against the whole file read at once, over three times round, at a rate that lands between samples and in pieces that line up with nothing*/
@(test)
a_stream_mixes_as_the_whole_sound_does :: proc(t:^testing.T) {
	for bytes in SWEEPS do expect_stream_mixes_as_whole(t, bytes)
}

@(private = "file")
expect_stream_mixes_as_whole :: proc(t:^testing.T, bytes:[]u8) {
	whole, whole_ok := read_audio(bytes)
	stream, stream_ok := open_audio_stream(bytes)
	defer delete(whole.samples)
	defer close_audio_stream(stream.stream)
	testing.expect(t, whole_ok && stream_ok)
	testing.expect_value(t, stream.channels, 2)
	testing.expect_value(t, stream.sample_rate, 44100)

	for sample_rate in ([?]int{48000, 44100, 11025}) {
		wanted, got:Audio_Mixer
		start_mixer_voice(&wanted, whole, {looping = true})
		start_mixer_voice(&got, stream, {looping = true})
		worst, loudest:f32
		for _ in 0 ..< sample_rate / 300 {
			a, b:[331 * 2]f32
			mix_audio(&wanted, a[:], sample_rate)
			mix_audio(&got, b[:], sample_rate)
			for sample, i in a {
				worst = max(worst, abs(sample - b[i]))
				loudest = max(loudest, abs(sample))
			}
		}
		testing.expect(t, loudest > 0.2, "there was nothing to compare")
		testing.expectf(t, worst < 0.0002, "at %v the stream is off by up to %v", sample_rate, worst)
	}
}

/*It ends with the file, and a loop turned off part way through its second time round ends with that*/
@(test)
a_stream_ends_where_its_file_does :: proc(t:^testing.T) {
	for bytes in SWEEPS do expect_stream_ends_with_file(t, bytes)
}

@(private = "file")
expect_stream_ends_with_file :: proc(t:^testing.T, bytes:[]u8) {
	whole, _ := read_audio(bytes)
	defer delete(whole.samples)
	length := len(whole.samples) / 2
	stream, _ := open_audio_stream(bytes)
	defer close_audio_stream(stream.stream)

	for loops in 0 ..= 1 {
		mixer:Audio_Mixer
		voice := start_mixer_voice(&mixer, stream, {looping = loops == 1})
		frames := 0
		for find_mixer_voice(&mixer, voice) != nil && frames < length * 4 {
			output:[2]f32
			mix_audio(&mixer, output[:], 44100)
			frames += 1
			if frames == length + length / 2 do find_mixer_voice(&mixer, voice).looping = false
		}
		testing.expect_value(t, frames, length * (loops + 1) + 1) // one more, which finds nothing left
	}
}

/*The first playing fades out, and only then does the second start, from the beginning*/
@(test)
a_stream_played_again_starts_over :: proc(t:^testing.T) {
	for bytes in SWEEPS do expect_stream_starts_over(t, bytes)
}

@(private = "file")
expect_stream_starts_over :: proc(t:^testing.T, bytes:[]u8) {
	stream, _ := open_audio_stream(bytes)
	defer close_audio_stream(stream.stream)
	mixer:Audio_Mixer
	beginning, output:[256]f32
	first := start_mixer_voice(&mixer, stream, {})
	mix_audio(&mixer, beginning[:], 44100)
	for _ in 0 ..< 40 do mix_audio(&mixer, output[:], 44100)

	second := start_mixer_voice(&mixer, stream, {})
	testing.expect(t, find_mixer_voice(&mixer, first) == nil, "the first still plays")
	mix_audio(&mixer, output[:], 44100)
	mix_audio(&mixer, output[:], 44100)
	testing.expect(t, find_mixer_voice(&mixer, second) != nil, "the second does not play")
	// Its slot is after the first's, so it began in the mix that ended the first, and this is its second
	mixer = {}
	start_mixer_voice(&mixer, stream, {})
	again:[256]f32
	mix_audio(&mixer, again[:], 44100)
	testing.expect_value(t, again, beginning)
	mix_audio(&mixer, again[:], 44100)
	testing.expect_value(t, output, again)
}

@(test)
a_stream_needs_an_ogg_or_mp3 :: proc(t:^testing.T) {
	_, ok := open_audio_stream(transmute([]u8)string("RIFF, which is a WAV"))
	testing.expect(t, !ok)
}

/*As long as the OGG it was made from, so with the encoder's silence gone, and the same sound at the same place in it*/
@(test)
an_mp3_is_the_sound_it_was_made_from :: proc(t:^testing.T) {
	original, _ := read_ogg(SWEEP_OGG)
	defer delete(original.samples)
	for bytes in ([?][]u8{SWEEP_MP3, SWEEP_VBR_MP3}) {
		sound, ok := read_audio(bytes)
		defer delete(sound.samples)
		testing.expect(t, ok)
		testing.expect_value(t, sound.channels, original.channels)
		testing.expect_value(t, sound.sample_rate, original.sample_rate)
		if !testing.expect_value(t, len(sound.samples), len(original.samples)) do continue

		error, power:f64
		for sample, i in original.samples {
			error += math.pow(f64(sample) - f64(sound.samples[i]), 2)
			power += math.pow(f64(sample), 2)
		}
		testing.expectf(t, error < power * 0.01, "it differs by %v of the sound", error / power)
	}
}

/*A title in front is stepped over; one cut short plays what there is; and what only looks like an MP3 is refused*/
@(test)
a_tagged_or_broken_mp3 :: proc(t:^testing.T) {
	whole, _ := read_audio(SWEEP_MP3)
	defer delete(whole.samples)

	header := [10]u8{'I', 'D', '3', 3, 0, 0, 0, 0, 1, 0} // 128 bytes of tag follow: seven bits a byte
	tagged := make([dynamic]u8)
	defer delete(tagged)
	append(&tagged, ..header[:])
	for _ in 0 ..< 128 do append(&tagged, 0)
	append(&tagged, ..SWEEP_MP3)
	sound, ok := read_audio(tagged[:])
	defer delete(sound.samples)
	testing.expect(t, ok)
	testing.expect(t, slice.equal(sound.samples, whole.samples))

	file := SWEEP_MP3
	half, half_ok := read_audio(file[:len(file) / 2])
	defer delete(half.samples)
	testing.expect(t, half_ok)
	testing.expect_value(t, len(half.samples), len(whole.samples))
	testing.expect(t, slice.equal(half.samples[:8000], whole.samples[:8000]))

	junk:[4096]u8
	copy(junk[:], []u8{0xFF, 0xFB, 0x90, 0x00})
	_, junk_ok := read_audio(junk[:])
	testing.expect(t, !junk_ok)
	_, junk_stream_ok := open_audio_stream(junk[:])
	testing.expect(t, !junk_stream_ok)
}

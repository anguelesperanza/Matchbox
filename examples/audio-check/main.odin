package audio_check

/*
	Audio check
	===========
	audio.odin through the speakers. It makes its own sound and has the OGG and the MP3 built in, so it needs no assets, and plays through these a second or so each,
	saying on screen what should be heard:

		a tone in the middle, on the left, on the right, moving off to the right, two at once, one stopped short, then a
		rising sweep three times over, streamed from an OGG, and again from an MP3

	It also measures what a program can: a one-second sound must last a second, which it only does when the device is taking the
	mix at the right rate, and one that was stopped must say so.

		check: audio-check, failures 0

	With no sound to be had (a 3DS without its dspfirm.cdc, say) it says so instead. ESCAPE, START or SELECT quits; SPACE, A or a tap plays the tone again,
	which is how to hear that the sound follows headphones being connected or taken away.
*/

import "core:fmt"
import "core:math"

import mb "../../matchbox"

RATE :: 44100 // not the 48000 most devices run at, so the resampling is heard too

/*One second of a 440 Hz sine as a mono 16-bit WAV file, quiet, faded at both ends*/
make_tone :: proc() -> []u8 {
	bytes := make([]u8, 44 + RATE * 2)
	put :: proc(bytes:[]u8, value:u32) {
		for &b, i in bytes do b = u8(value >> uint(i * 8))
	}
	copy(bytes, "RIFF")
	put(bytes[4:8], u32(len(bytes) - 8))
	copy(bytes[8:], "WAVEfmt ")
	put(bytes[16:20], 16)
	put(bytes[20:22], 1)
	put(bytes[22:24], 1)
	put(bytes[24:28], RATE)
	put(bytes[28:32], RATE * 2)
	put(bytes[32:34], 2)
	put(bytes[34:36], 16)
	copy(bytes[36:], "data")
	put(bytes[40:44], RATE * 2)
	for i in 0 ..< RATE {
		edge := min(f32(min(i, RATE - i)) / 400, 1)
		sample := i16(3000 * edge * math.sin(math.TAU * 440 * f32(i) / RATE))
		put(bytes[44 + i * 2:][:2], u32(u16(sample)))
	}
	return bytes
}

STEPS := [?]string {
	"in the middle",
	"on the left",
	"on the right",
	"moving off to the right",
	"two at once, twice as loud",
	"stopped half way",
	"a sweep, three times, from an OGG",
	"the same from an MP3",
	"done",
}

main :: proc() {
	mb.init("Matchbox audio check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	scale := f32(window[1]) / 240
	mb.set_screen_height(f32(window[1]))
	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 10 * scale, 1)
	defer mb.destroy(font)

	bytes := make_tone()
	tone, ok := mb.create_audio(bytes)
	delete(bytes)
	defer mb.destroy(tone)
	sweep, sweep_ok := mb.create_audio_stream(#load("../../matchbox/testdata/audio/sweep.ogg"))
	defer mb.destroy(sweep)
	sweep_mp3, sweep_mp3_ok := mb.create_audio_stream(#load("../../matchbox/testdata/audio/sweep.mp3"))
	defer mb.destroy(sweep_mp3)
	whole_mp3, whole_mp3_ok := mb.create_audio(#load("../../matchbox/testdata/audio/sweep.mp3"))
	defer mb.destroy(whole_mp3)

	failures := 0
	report :: proc(failures:^int, passed:bool, line:string) {
		mb.print("audio-check:", "ok  " if passed else "FAIL", line)
		if !passed do failures^ += 1
	}
	report(&failures, ok, "the tone was read")
	report(&failures, sweep_ok, "the stream was opened")
	report(&failures, sweep_mp3_ok && whole_mp3_ok, "the MP3 was read, and opened as a stream")

	step := -1
	step_time, lasted:f32
	voice:mb.Audio_Voice
	silent := false
	for mb.is_running() {
		mb.poll_events()
		if mb.is_key_pressed(.ESCAPE) || mb.is_gamepad_pressed(.START) || mb.is_gamepad_pressed(.SELECT) do mb.stop_running()
		if mb.is_key_pressed(.SPACE) || mb.is_gamepad_pressed(.FACE_DOWN) || mb.is_mouse_pressed(.LEFT) do mb.play_audio(tone)

		step_time += mb.get_delta_time()
		if step >= 0 && step < len(STEPS) - 1 && mb.is_audio_playing(voice) do lasted = step_time
		if step == 3 do mb.set_audio_position(voice, [2]f32{step_time * 10, 0})
		if step == 5 && step_time > 0.5 do mb.stop_audio(voice)
		if (step == 6 || step == 7) && step_time > 0.85 do mb.set_audio_looping(voice, false) // in its third time round, of 0.35 s each

		// The first waits a second: Bluetooth headphones take a third of one to wake, and play the sound that woke them late
		if (step < 0 && step_time > 1) || (step >= 0 && step < len(STEPS) - 1 && step_time > 1.3) {
			if step >= 0 && !silent {
				wanted:f32 = 0.5 if step == 5 else 1.05 if step >= 6 else 1
				report(&failures, abs(lasted - wanted) < 0.08, fmt.tprintf("%s: lasted %.3f s, wanted %.2f", STEPS[step], lasted, wanted))
			}
			step += 1
			step_time, lasted = 0, 0
			switch step {
			case 0: voice = mb.play_audio(tone); silent = voice == {}
			case 1: voice = mb.play_audio(tone, {position = [3]f32{-1, 0, 0}})
			case 2: voice = mb.play_audio(tone, {position = [3]f32{1, 0, 0}})
			case 3: voice = mb.play_audio(tone, {position = [3]f32{0, 0, 0}})
			case 4: voice = mb.play_audio(tone); mb.play_audio(tone)
			case 5: voice = mb.play_audio(tone)
			case 6: voice = mb.play_audio(sweep, {looping = true, volume = 0.25})
			case 7: voice = mb.play_audio(sweep_mp3, {looping = true, volume = 0.25})
			case 8: mb.print("check: audio-check, no sound here" if silent else fmt.tprintf("check: audio-check, failures %v", failures))
			}
		}

		mb.render_start()
		mb.clear_background({0.08, 0.08, 0.1, 1})
		mb.screen_start()
		corner := mb.calculate_anchor_position(.TOP_LEFT, {8 * scale, -20 * scale})
		mb.render_text(font, "no sound here" if silent else STEPS[max(step, 0)], corner)
		if step == len(STEPS) - 1 do mb.render_text(font, fmt.tprintf("failures %v", failures), corner - {0, 16 * scale, 0})
		mb.screen_end()
		mb.render_end()
	}
}

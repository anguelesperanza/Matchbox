#+build linux:android

package matchbox

/*
	Audio output (Android)
	======================
	AAudio, in shared mode, so other apps are still heard. A thread of its own has the mixer (audio.odin) fill a few
	milliseconds at a time and writes them, and the write waits until the phone has room. It mixes stereo at the phone's own
	rate; AAudio puts that on whatever speakers there are.

	AAudio can instead call a procedure of ours from a thread it owns. That one must never wait, and the mixer's lock is a
	wait; it also cannot close the stream it is called from, which is what losing a device needs.

	Plugging in headphones ends the stream rather than moving it: the write says so, and the thread opens another on the new
	device. With no device at all the voices still move on, unheard, so a game waiting for a sound to end is not stuck.

	When Android takes the window away poll_events stops the game, and pauses the sound with it: music would otherwise play on
	behind the home screen. The stream is closed meanwhile, so a game nobody is looking at does not keep the phone's audio awake.
*/

import "base:runtime"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import "core:time"

import "vendor:android/aaudio"

/*Lives in mbi.audio_output*/
@(private)
Audio_Output :: struct {
	thread:^thread.Thread, // made by the first sound; nil until then
	wake:sync.Sema, // posted after either of the next two changes, for a thread that is waiting
	quit:bool, // the thread is to end. Atomic, as is paused
	paused:bool, // the game is behind another app
	failed:bool, // the thread could not be made, so nothing tries again
}

@(private)
Audio_Output_Settings :: struct {
	buffer:time.Duration, // how much sound the stream holds, which is about how late a sound is heard
	step:time.Duration, // how much is mixed at a time, at least
	stall:time.Duration, // how long the stream may take nothing before it counts as gone
	device_check:time.Duration, // how often to try again while no device opens
	silent_step:time.Duration, // how much the voices move on by at a time while there is no device
	priority:i32, // the thread's nice value; -16 is Android's own for audio (THREAD_PRIORITY_AUDIO)
}

@(private = "file")
Audio_Stream :: struct {
	handle:^aaudio.AAudioStream,
	sample_rate:int,
	mix:[]f32, // stereo
}

/*Starts the thread the first time; false when there can be no sound*/
@(private)
start_audio_output :: proc() -> bool {
	output := &mbi.audio_output
	if output.thread != nil do return true
	if output.failed do return false
	context.allocator = runtime.heap_allocator() // the thread's own record outlives the frame, and poll_events empties the game's
	output.thread = thread.create(run_audio_thread)
	if output.thread == nil {
		output.failed = true
		log_message(.Warning, "matchbox: the audio thread could not start, so there is no sound")
		return false
	}
	thread.start(output.thread)
	return true
}

/*Called by shutdown. The sounds themselves are the game's to free, before or after*/
@(private)
stop_audio_output :: proc() {
	output := &mbi.audio_output
	if output.thread != nil {
		sync.atomic_store(&output.quit, true)
		sync.sema_post(&output.wake)
		thread.destroy(output.thread) // waits for it to end
	}
	output^ = {} // Android keeps the process after main returns, and a second run starts from here
}

/*Stops the sound where it is, or carries on from there. Called by poll_events around the time the game has no window*/
@(private)
set_audio_output_paused :: proc(paused:bool) {
	output := &mbi.audio_output
	sync.atomic_store(&output.paused, paused)
	if output.thread != nil do sync.sema_post(&output.wake)
}

@(private = "file")
run_audio_thread :: proc(_:^thread.Thread) {
	// Late here is a gap in the sound, and the work is short, so it goes ahead of the game's own threads
	linux.setpriority(.PROCESS, i32(linux.gettid()), mbi.audio_output_settings.priority)

	output := &mbi.audio_output
	warned := false
	for !sync.atomic_load(&output.quit) {
		if sync.atomic_load(&output.paused) {
			sync.sema_wait(&output.wake)
			continue
		}
		stream, opened := open_audio_stream()
		if opened {
			warned = false
			play_audio_stream(&stream)
		} else {
			if !warned do log_message(.Warning, "matchbox: no audio device could be opened, so there is no sound until there is one")
			warned = true
			play_to_nothing()
		}
		close_audio_stream(&stream)
	}
}

/*Whether the thread should let go of the stream: the game is leaving, or has been put behind another app*/
@(private = "file")
is_audio_output_interrupted :: proc() -> bool {
	return sync.atomic_load(&mbi.audio_output.quit) || sync.atomic_load(&mbi.audio_output.paused)
}

/*Opens the phone's current device. `stream` holds what was made even on a false, for close_audio_stream*/
@(private = "file")
open_audio_stream :: proc() -> (stream:Audio_Stream, ok:bool) {
	builder:^aaudio.AAudioStreamBuilder
	if aaudio.AAudio_createStreamBuilder(&builder) != .OK do return
	defer aaudio.AAudioStreamBuilder_delete(builder)
	// No rate asked for: the one it gives is the phone's own, and asking for another can cost the low latency
	aaudio.AAudioStreamBuilder_setFormat(builder, .PCM_FLOAT)
	aaudio.AAudioStreamBuilder_setChannelCount(builder, 2)
	aaudio.AAudioStreamBuilder_setSharingMode(builder, .SHARED)
	aaudio.AAudioStreamBuilder_setPerformanceMode(builder, .LOW_LATENCY)
	aaudio.AAudioStreamBuilder_setUsage(builder, .USAGE_GAME)
	if aaudio.AAudioStreamBuilder_openStream(builder, &stream.handle) != .OK do return

	settings := mbi.audio_output_settings
	stream.sample_rate = int(aaudio.AAudioStream_getSampleRate(stream.handle))
	burst := max(aaudio.AAudioStream_getFramesPerBurst(stream.handle), 1) // what the phone takes at a time
	// Two bursts at least: with one, the phone empties the stream just as the next is being written
	buffer := max(i32(time.duration_seconds(settings.buffer) * f64(stream.sample_rate)), burst * 2)
	aaudio.AAudioStream_setBufferSizeInFrames(stream.handle, buffer) // held to the stream's capacity by AAudio
	step := i32(time.duration_seconds(settings.step) * f64(stream.sample_rate))
	stream.mix = make([]f32, int((step + burst - 1) / burst * burst) * 2) // whole bursts
	return stream, aaudio.AAudioStream_requestStart(stream.handle) == .OK
}

@(private = "file")
close_audio_stream :: proc(stream:^Audio_Stream) {
	if stream.handle != nil {
		aaudio.AAudioStream_requestStop(stream.handle)
		aaudio.AAudioStream_close(stream.handle)
	}
	delete(stream.mix)
	stream^ = {}
}

/*Keeps the stream fed until it goes, which is also how a new device arrives, or the thread is wanted elsewhere*/
@(private = "file")
play_audio_stream :: proc(stream:^Audio_Stream) {
	stall := i64(mbi.audio_output_settings.stall)
	for !is_audio_output_interrupted() {
		{
			sync.guard(&mbi.audio_lock)
			mix_audio(&mbi.audio_mixer, stream.mix, stream.sample_rate)
		}
		left := stream.mix
		for len(left) > 0 {
			// Frames written, or an error below 0. 0 is a stream that stopped taking any without saying why
			written := i32(aaudio.AAudioStream_write(stream.handle, raw_data(left), i32(len(left) / 2), stall))
			if written <= 0 do return
			left = left[int(written) * 2:]
		}
	}
}

/*Moves the voices on at the speed they would play, until it is time to look for a device again*/
@(private = "file")
play_to_nothing :: proc() {
	SAMPLE_RATE :: 48000
	settings := mbi.audio_output_settings
	unheard := make([]f32, int(time.duration_seconds(settings.silent_step) * SAMPLE_RATE) * 2)
	defer delete(unheard)
	started := time.tick_now()
	for time.tick_since(started) < settings.device_check {
		sync.sema_wait_with_timeout(&mbi.audio_output.wake, settings.silent_step)
		if is_audio_output_interrupted() do return
		sync.guard(&mbi.audio_lock)
		mix_audio(&mbi.audio_mixer, unheard, SAMPLE_RATE)
	}
}

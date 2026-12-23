#+build freestanding arm32

package matchbox

/*
	Audio output (Vita)
	===================
	One stereo port at 48 kHz, the only rate the Vita's main port takes. A thread of its own has the mixer (audio.odin) fill a
	buffer and hands it over, and the handing over waits until the one before has been played. The mixer works in floats, which
	the Vita's processor does itself: only passing them between Odin and C is done in software (vito/libm).

	The PS button stops every thread of the game, this one too, so nothing plays on behind the home screen.

	The calls a game makes are in audio_mixed.odin. Inside `when VITA` for the reason in backend_vita_freestanding_arm32.odin
*/

import "base:intrinsics"
import "base:runtime"

import "vito/sce"
import "vito/vito"

when VITA {

	// The frames handed over at a time, a multiple of 64: 10.7 ms, and a sound is heard at most two of them late. A constant because it sizes arrays
	@(private)
	AUDIO_BUFFER_FRAMES :: 512

	/*Lives in mbi.audio_output*/
	@(private)
	Audio_Output :: struct {
		started:bool,
		failed:bool, // there was no port or no thread, so nothing tries again
		quit:bool, // the thread is to end. Volatile: it is read there and set here
		port:i32,
		thread:sce.UID,
		lock:sce.KernelLwMutexWork, // around every use of audio_mixer: the game changes it and the thread mixes from it
		mix:[AUDIO_BUFFER_FRAMES * 2]f32,
		buffers:[2][AUDIO_BUFFER_FRAMES * 2]i16, // in turn: the port still reads the last one while the next is filled
	}

	/*Opens the port and starts the thread the first time; false when there can be no sound*/
	@(private)
	start_audio_output :: proc() -> bool {
		output := &mbi.audio_output
		if output.started do return true
		if output.failed do return false
		output.failed = true // until all of it is there

		if result := sce.sceKernelCreateLwMutex(&output.lock, "matchbox_audio", 0, 0, nil); result < 0 {
			log_message(.Warning, "matchbox: no sound, as its lock could not be made (%x)", u32(result))
			return false
		}
		output.port = sce.sceAudioOutOpenPort(.MAIN, AUDIO_BUFFER_FRAMES, 48000, .STEREO)
		if output.port < 0 {
			log_message(.Warning, "matchbox: no sound, as the audio port would not open (%x)", u32(output.port))
			sce.sceKernelDeleteLwMutex(&output.lock)
			return false
		}
		// Twice the usual stack, as stb_vorbis decodes on it. Ahead of the game's own thread (lower goes first): late here is a gap in the sound, and the work is short
		output.thread = sce.sceKernelCreateThread("matchbox_audio", run_audio_thread, sce.THREAD_DEFAULT_PRIORITY_USER - 32, 2 * sce.THREAD_DEFAULT_STACK_SIZE, 0, 0, nil)
		if output.thread < 0 || sce.sceKernelStartThread(output.thread, 0, nil) < 0 {
			log_message(.Warning, "matchbox: no sound, as the audio thread could not start (%x)", u32(output.thread))
			if output.thread >= 0 do sce.sceKernelDeleteThread(output.thread)
			sce.sceAudioOutReleasePort(output.port)
			sce.sceKernelDeleteLwMutex(&output.lock)
			return false
		}
		output.started, output.failed = true, false
		return true
	}

	/*Called by shutdown. The sounds themselves are the game's to free, before or after*/
	@(private)
	stop_audio_output :: proc() {
		output := &mbi.audio_output
		if !output.started do return
		intrinsics.volatile_store(&output.quit, true)
		sce.sceKernelWaitThreadEnd(output.thread, nil, nil)
		sce.sceKernelDeleteThread(output.thread)
		sce.sceAudioOutOutput(output.port, nil) // waits for the last buffer to be played
		sce.sceAudioOutReleasePort(output.port)
		sce.sceKernelDeleteLwMutex(&output.lock)
		output^ = {}
	}

	@(private = "file")
	run_audio_thread :: proc "c" (_:sce.Size, _:rawptr) -> i32 {
		context = runtime.default_context()
		output := &mbi.audio_output
		current := 0
		for !intrinsics.volatile_load(&output.quit) {
			sce.sceKernelLockLwMutex(&output.lock, 1, nil)
			mix_audio(&mbi.audio_mixer, output.mix[:], 48000)
			sce.sceKernelUnlockLwMutex(&output.lock, 1)

			buffer := &output.buffers[current]
			for sample, i in output.mix do buffer[i] = i16(sample * 32767)
			sce.sceAudioOutOutput(output.port, buffer) // waits here
			current = 1 - current
		}
		return 0
	}

	/*Before the first sound there is no lock, nor a thread to keep out*/
	@(private)
	lock_audio :: proc() {
		if mbi.audio_output.started do sce.sceKernelLockLwMutex(&mbi.audio_output.lock, 1, nil)
	}

	@(private)
	unlock_audio :: proc() {
		if mbi.audio_output.started do sce.sceKernelUnlockLwMutex(&mbi.audio_output.lock, 1)
	}

	/*Where samples are kept: the heap, as nothing but the processor reads them*/
	@(private)
	get_audio_allocator :: proc() -> runtime.Allocator {
		return vito.heap_allocator()
	}
}

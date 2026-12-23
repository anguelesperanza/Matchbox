#+build freestanding arm32

package matchbox

/*
	Audio (3DS)
	===========
	The 3DS has a chip for sound, which mixes 24 channels by itself, resamples them and loops them. So the mixer in audio.odin
	does not run here: at one voice after another in floats it would take a good part of the frame. What is kept of it is its
	record of the voices, where a voice's slot is its channel on the chip; play_audio hands the channel its samples, and
	poll_events turns the channels up and down as the voices and the listener move.

	The chip reads the samples itself, from linear memory, so that is where they are loaded.

	It runs Nintendo's own program, which homebrew may not ship. Each console's owner copies theirs to the SD card once, as
	/3ds/dspfirm.cdc (the DSP1 app does it). Without it everything is silent, and a warning says why.

	A stereo sound given a position keeps its two sides, where the PC makes one of them: the chip has no such mode. A sound for
	a thing in the world is best made mono, which is also half the memory.

	A stream (load_audio_stream) is decoded by a thread of its own into a few small buffers, which the chip plays one after the
	other: some 190 ms of sound in hand, so a slow frame or a load does not break the music.

	Inside `when !VITA` for the reason in backend_3ds_freestanding_arm32.odin
*/

import "base:intrinsics"
import "base:runtime"

import "o3dx/ctru"

when !VITA {

	// A stream's buffers, and the frames in each: 23 ms at 44.1 kHz. Small ones, since each is decoded in one go and takes that from the frame. Constants because they size arrays
	@(private)
	STREAM_BUFFERS :: 8
	@(private)
	STREAM_BUFFER_FRAMES :: 1024

	/*A stream's place on the chip. Its samples are in linear memory and the rest is here, as for Audio_Channel*/
	@(private)
	Audio_Channel_Stream :: struct {
		samples:[]i16, // every buffer's, end to end
		buffers:[STREAM_BUFFERS]ctru.ndspWaveBuf,
		starts_over:[STREAM_BUFFERS]bool, // the buffer is the song's first, reached by looping
		next:int, // the buffer to fill next, round and round
	}

	/*
		What a channel has been given to play: the sound once, over and over, or once and then over and over, when a loop is turned
		on part way. The chip takes a buffer's loop with the buffer and cannot be told otherwise later. Clearing the queue
		(ndspChnWaveBufClear) to fill it anew is no way round that: what has started plays to its end first, in Azahar at least. So a loop turned off is stopped
		by hand at its end (update_audio_channels)
	*/
	@(private)
	Audio_Channel :: struct {
		once:ctru.ndspWaveBuf,
		loop:ctru.ndspWaveBuf,
		loop_queued:bool,
		position:u32, // the frame it had reached at the last poll_events, to see it start over
		gains:[2]f32, // what the chip was last told, to tell it only what changed
		stream:Audio_Channel_Stream,
	}

	/*Lives in mbi.audio_output*/
	@(private)
	Audio_Output :: struct {
		started:bool,
		failed:bool, // the chip would not start, so nothing tries again
		lock:ctru.LightLock, // around the voices and channels: the game changes them and the stream thread fills them
		stream_thread:ctru.Thread, // made by the first stream; nil until then
		quit:bool, // the stream thread is to end. Volatile: it is read there and set here
		channels:[MAX_AUDIO_VOICES]Audio_Channel, // here and not on a stack: the chip's driver keeps pointers to the buffers
	}

	/*Starts the sound chip the first time; false when there can be no sound*/
	@(private)
	start_audio_output :: proc() -> bool {
		output := &mbi.audio_output
		if output.started do return true
		if output.failed do return false
		result := ctru.ndspInit()
		if result < 0 {
			output.failed = true
			log_message(.Warning, "matchbox: no sound, as the sound chip would not start (%x). It needs sdmc:/3ds/dspfirm.cdc, which the DSP1 app makes", u32(result))
			return false
		}
		ctru.ndspSetOutputMode(.STEREO)
		ctru.LightLock_Init(&output.lock)
		output.started = true
		return true
	}

	/*Called by shutdown. The sounds themselves are the game's to free, before or after*/
	@(private)
	stop_audio_output :: proc() {
		output := &mbi.audio_output
		if output.stream_thread != nil {
			intrinsics.volatile_store(&output.quit, true)
			ctru.threadJoin(output.stream_thread, max(u64))
			ctru.threadFree(output.stream_thread)
		}
		if output.started do ctru.ndspExit()
		for &channel in output.channels do delete(channel.stream.samples, get_audio_allocator()) // once the chip has let go of them
		mbi.audio_output = {}
		mbi.audio_mixer = {}
	}

	/*Before the first sound there is no lock, nor a thread to keep out*/
	@(private = "file", deferred_none = unlock_audio)
	guard_audio :: proc() {
		if mbi.audio_output.started do ctru.LightLock_Lock(&mbi.audio_output.lock)
	}

	@(private = "file")
	unlock_audio :: proc() {
		if mbi.audio_output.started do ctru.LightLock_Unlock(&mbi.audio_output.lock)
	}

	/*Linear memory as an Odin allocator, for the WAV and OGG readers to write their samples straight into*/
	@(private)
	get_audio_allocator :: proc() -> runtime.Allocator {
		allocate :: proc(_:rawptr, mode:runtime.Allocator_Mode, size, alignment:int, old_memory:rawptr, old_size:int, location := #caller_location) -> ([]byte, runtime.Allocator_Error) {
			#partial switch mode {
			case .Alloc, .Alloc_Non_Zeroed:
				memory := ctru.linearAlloc(uint(size)) // aligned to 128 bytes, past anything asked for here
				if memory == nil do return nil, .Out_Of_Memory
				if mode == .Alloc do intrinsics.mem_zero(memory, size)
				return (cast([^]byte)memory)[:size], nil
			case .Free:
				ctru.linearFree(old_memory)
				return nil, nil
			}
			return nil, .Mode_Not_Implemented
		}
		return {allocate, nil}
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
		if !ok do log_message(.Warning, "Not a WAV or OGG this can play, or too big for the memory left: %s", path)
		return
	}

	/*A sound from a WAV or OGG file's bytes, for one built into the program with #load. `bytes` is not needed afterwards. False when it is neither*/
	create_audio :: proc(bytes:[]u8) -> (audio:Audio, ok:bool) {
		if len(bytes) >= 4 && string(bytes[:4]) == "OggS" {
			audio, ok = read_ogg(bytes, get_audio_allocator())
		} else {
			audio, ok = read_wav(bytes, get_audio_allocator())
		}
		if !ok do return
		if start_audio_output() {
			// The chip reads memory, not the processor's cache, where the last of the samples may still be
			ctru.DSP_FlushDataCache(raw_data(audio.samples), u32(len(audio.samples) * size_of(i16)))
		}
		return
	}

	/*Frees the sound, ending every voice still playing it*/
	destroy_audio :: proc(audio:Audio) {
		if len(audio.samples) == 0 && audio.stream == nil do return
		playing := end_channels_of(audio)
		// The chip hears of it a few milliseconds from now, and until then reads on: what is loaded next must not be there yet
		if playing do ctru.svcSleepThread(15_000_000)
		delete(audio.samples, get_audio_allocator())
		close_ogg_stream(audio.stream, get_audio_allocator())
	}

	/*Takes the sound off the chip and ends its voices; false when it was not playing*/
	@(private = "file")
	end_channels_of :: proc(audio:Audio) -> (playing:bool) {
		guard_audio()
		for &voice, slot in mbi.audio_mixer.voices {
			if !voice.playing || !is_same_audio(voice.audio, audio) do continue
			ctru.ndspChnReset(i32(slot))
			playing = true
		}
		end_mixer_voices_of(&mbi.audio_mixer, audio)
		return
	}

	/*
		Starts `audio` from its beginning, over whatever else is playing, itself included. The voice is for changing or stopping this
		one playing of it, and can be ignored. When MAX_AUDIO_VOICES are playing, the oldest that does not loop makes way
	*/
	play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice {
		if !start_audio_output() do return {}
		if audio.stream != nil && !start_stream_thread() do return {}
		if audio.stream != nil do end_channels_of(audio) // a stream is read from one place at a time, so this starts it over
		guard_audio()
		end_finished_voices()
		handle := start_mixer_voice(&mbi.audio_mixer, audio, settings)
		if handle == {} do return {}

		id := i32(handle.slot)
		channel := &mbi.audio_output.channels[handle.slot]
		ctru.ndspChnReset(id) // also lets go of the voice this one may have taken the place of
		ctru.ndspChnSetInterp(id, .LINEAR)
		ctru.ndspChnSetRate(id, f32(audio.sample_rate))
		ctru.ndspChnSetFormat(id, ctru.NDSP_FORMAT_STEREO_PCM16 if audio.channels == 2 else ctru.NDSP_FORMAT_MONO_PCM16)
		samples := channel.stream.samples // kept for the next stream here: the chip may be reading them for a moment yet
		next := channel.stream.next
		channel^ = {gains = -1, stream = {samples = samples, next = next}} // no volume there is, so the first is always told: a reset channel is at full
		set_channel_gains(handle.slot, calculate_voice_gains(mbi.audio_mixer, mbi.audio_mixer.voices[handle.slot]))
		if audio.stream == nil {
			queue_audio(handle.slot, looping = settings.looping)
			return handle
		}
		if samples == nil {
			failed:runtime.Allocator_Error
			channel.stream.samples, failed = make([]i16, STREAM_BUFFERS * STREAM_BUFFER_FRAMES * 2, get_audio_allocator())
			if failed != nil {
				log_message(.Warning, "matchbox: no memory left to play an audio stream")
				mbi.audio_mixer.voices[handle.slot].playing = false
				return {}
			}
		}
		rewind_ogg_stream(audio.stream)
		// Two now, so the second is there before the first ends; the thread fills the rest
		for _ in 0 ..< 2 do fill_channel_stream(handle.slot)
		return handle
	}

	/*Ends the voice*/
	stop_audio :: proc(voice:Audio_Voice) {
		guard_audio()
		found := find_audio_voice(voice)
		if found == nil do return
		// Silent now, and let go of at the next poll_events: cut off in one step, a sound ends in a click
		found.stopping = true
		set_channel_gains(voice.slot, {})
	}

	/*Whether the voice is still playing: false once it reaches its end or is stopped*/
	is_audio_playing :: proc(voice:Audio_Voice) -> bool {
		guard_audio()
		return find_audio_voice(voice) != nil
	}

	/*Whether the voice starts over at its end. Turned off, it plays to the end it is heading for and stops there*/
	set_audio_looping :: proc(voice:Audio_Voice, looping:bool) {
		guard_audio()
		found := find_audio_voice(voice)
		if found == nil || found.looping == looping do return
		found.looping = looping
		if found.audio.stream != nil do return // the stream thread goes by it
		mbi.audio_output.channels[voice.slot].position = ctru.ndspChnGetSamplePos(i32(voice.slot))
		if looping && !mbi.audio_output.channels[voice.slot].loop_queued do queue_audio(voice.slot, looping = true)
	}

	/*1 is as recorded, 0 silent (and still playing); above 1 is louder, and distorts where the sum passes what the speakers take*/
	set_audio_volume :: proc(voice:Audio_Voice, volume:f32) {
		guard_audio()
		if found := find_audio_voice(voice); found != nil do found.volume = max(volume, 0)
	}

	/*The volume the voice was given, before any distance; 0 for one that has ended*/
	get_audio_volume :: proc(voice:Audio_Voice) -> f32 {
		guard_audio()
		found := find_audio_voice(voice)
		return found.volume if found != nil else 0
	}

	/*Where the voice is heard from. Call it each frame for a sound on something that moves*/
	set_audio_position :: proc {
		set_audio_position_3d,
		set_audio_position_2d,
	}

	set_audio_position_3d :: proc(voice:Audio_Voice, position:[3]f32) {
		guard_audio()
		if found := find_audio_voice(voice); found != nil do found.position = position
	}

	set_audio_position_2d :: proc(voice:Audio_Voice, position:[2]f32) {
		set_audio_position_3d(voice, {position.x, position.y, 0})
	}

	/*How the voice fades with distance. Only one with a position does*/
	set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation) {
		guard_audio()
		if found := find_audio_voice(voice); found != nil do found.attenuation = attenuation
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

	/*Called by poll_events: ends what has finished, and gives the chip each other voice's volume where it changed*/
	@(private)
	update_audio_channels :: proc() {
		if !mbi.audio_output.started do return
		guard_audio()
		end_finished_voices()
		for &voice, slot in mbi.audio_mixer.voices {
			if !voice.playing do continue
			if !voice.looping && mbi.audio_output.channels[slot].loop_queued && is_loop_ending(slot) do voice.stopping = true
			set_channel_gains(slot, {} if voice.stopping else calculate_voice_gains(mbi.audio_mixer, voice))
		}
	}

	/*The voice `handle` names while it still plays, else nil*/
	@(private = "file")
	find_audio_voice :: proc(handle:Audio_Voice) -> ^Audio_Mixer_Voice {
		found := find_mixer_voice(&mbi.audio_mixer, handle)
		if found == nil do return nil
		if is_channel_finished(handle.slot) do found.playing = false // since the last poll_events
		return found if found.playing else nil
	}

	@(private = "file")
	end_finished_voices :: proc() {
		for &voice, slot in mbi.audio_mixer.voices {
			if !voice.playing do continue
			if voice.stopping do ctru.ndspChnReset(i32(slot))
			if voice.stopping || is_channel_finished(slot) do voice.playing = false
		}
	}

	/*
		Whether this time round is over, or will be before the next poll_events. Ending it a few milliseconds early loses the last
		of a sound, which is mostly silence; late, the start of it would be heard again
	*/
	@(private = "file")
	is_loop_ending :: proc(slot:int) -> bool {
		channel := &mbi.audio_output.channels[slot]
		audio := mbi.audio_mixer.voices[slot].audio
		before := channel.position
		channel.position = ctru.ndspChnGetSamplePos(i32(slot))
		if channel.position < before do return true
		left := len(audio.samples) / audio.channels - int(channel.position)
		return left < audio.sample_rate / 60
	}

	/*A loop never is: its buffer has no end. The driver's own thread writes the status, so it is read afresh each time*/
	@(private = "file")
	is_channel_finished :: proc(slot:int) -> bool {
		channel := &mbi.audio_output.channels[slot]
		voice := mbi.audio_mixer.voices[slot]
		if voice.audio.stream != nil {
			// All played with more to decode is a thread that fell behind, and not the end
			if !voice.audio.stream.at_end || voice.looping do return false
			for &buffer in channel.stream.buffers do if is_buffer_waiting(&buffer) do return false
			return true
		}
		return !channel.loop_queued && intrinsics.volatile_load(&channel.once.status) == ctru.NDSP_WBUF_DONE
	}

	/*Gives the slot's channel its voice's sound, after anything it still has to play*/
	@(private = "file")
	queue_audio :: proc(slot:int, looping:bool) {
		audio := mbi.audio_mixer.voices[slot].audio
		channel := &mbi.audio_output.channels[slot]
		buffer := &channel.loop if looping else &channel.once
		// The chip counts frames, a left and a right together
		buffer^ = {data_vaddr = raw_data(audio.samples), nsamples = u32(len(audio.samples) / audio.channels), looping = looping}
		if looping do channel.loop_queued = true
		ctru.ndspChnWaveBufAdd(i32(slot), buffer)
	}

	@(private = "file")
	set_channel_gains :: proc(slot:int, gains:[2]f32) {
		channel := &mbi.audio_output.channels[slot]
		if channel.gains == gains do return
		channel.gains = gains
		mix:[12]f32 // the front left and right, then the back's and the two effect sends', left silent
		mix[0], mix[1] = gains.x, gains.y
		ctru.ndspChnSetMix(i32(slot), &mix)
	}
	/*Whether the chip has yet to finish with it*/
	@(private = "file")
	is_buffer_waiting :: proc(buffer:^ctru.ndspWaveBuf) -> bool {
		status := intrinsics.volatile_load(&buffer.status)
		return status == ctru.NDSP_WBUF_QUEUED || status == ctru.NDSP_WBUF_PLAYING
	}

	@(private = "file")
	start_stream_thread :: proc() -> bool {
		output := &mbi.audio_output
		if output.stream_thread != nil do return true
		// Just ahead of the game's own (lower goes first), or a long load would starve it. stb_vorbis decodes on the stack
		priority:i32 = 0x30
		ctru.svcGetThreadPriority(&priority, ctru.CUR_THREAD_HANDLE)
		output.stream_thread = ctru.threadCreate(run_stream_thread, nil, 64 * 1024, priority - 1, -2, false)
		if output.stream_thread == nil do log_message(.Warning, "matchbox: the audio stream thread could not start, so streams are silent")
		return output.stream_thread != nil
	}

	@(private = "file")
	run_stream_thread :: proc "c" (_:rawptr) {
		context = runtime.default_context()
		output := &mbi.audio_output
		for !intrinsics.volatile_load(&output.quit) {
			update_streams()
			ctru.svcSleepThread(10_000_000)
		}
	}

	/*One buffer each at the most: they are played at half the pace this comes round, so the queue still fills*/
	@(private = "file")
	update_streams :: proc() {
		guard_audio()
		for &voice, slot in mbi.audio_mixer.voices {
			if !voice.playing || voice.stopping || voice.audio.stream == nil do continue
			if !voice.looping && is_stream_starting_over(slot) {
				voice.stopping = true // its loop was turned off after the start of the next time round was queued
				set_channel_gains(slot, {})
				continue
			}
			fill_channel_stream(slot)
		}
	}

	/*Decodes the slot's next buffer and queues it, if the chip is done with it and there is more*/
	@(private = "file")
	fill_channel_stream :: proc(slot:int) {
		voice := &mbi.audio_mixer.voices[slot]
		stream := &mbi.audio_output.channels[slot].stream
		buffer := &stream.buffers[stream.next]
		if is_buffer_waiting(buffer) do return

		size := STREAM_BUFFER_FRAMES * voice.audio.channels
		samples := stream.samples[stream.next * STREAM_BUFFER_FRAMES * 2:][:size]
		frames, started_over := decode_ogg_stream(voice.audio.stream, samples, voice.looping)
		if frames == 0 do return
		ctru.DSP_FlushDataCache(raw_data(samples), u32(size * size_of(i16)))
		buffer^ = {data_vaddr = raw_data(samples), nsamples = u32(frames)}
		stream.starts_over[stream.next] = started_over
		ctru.ndspChnWaveBufAdd(i32(slot), buffer)
		stream.next = (stream.next + 1) % STREAM_BUFFERS
	}

	/*Whether the song's first buffer is playing again, or will be before the stream thread next looks. A few milliseconds early for the reason in is_loop_ending*/
	@(private = "file")
	is_stream_starting_over :: proc(slot:int) -> bool {
		stream := &mbi.audio_output.channels[slot].stream
		for &buffer, i in stream.buffers {
			if intrinsics.volatile_load(&buffer.status) != ctru.NDSP_WBUF_PLAYING do continue
			if stream.starts_over[i] do return true
			next := (i + 1) % STREAM_BUFFERS
			if !stream.starts_over[next] || !is_buffer_waiting(&stream.buffers[next]) do return false
			left := int(buffer.nsamples) - int(ctru.ndspChnGetSamplePos(i32(slot)))
			return left < mbi.audio_mixer.voices[slot].audio.sample_rate / 100
		}
		return false
	}
}

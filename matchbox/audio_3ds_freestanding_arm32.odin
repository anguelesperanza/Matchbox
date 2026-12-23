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

	Inside `when !VITA` for the reason in backend_3ds_freestanding_arm32.odin
*/

import "base:intrinsics"
import "base:runtime"

import "o3dx/ctru"

when !VITA {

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
	}

	/*Lives in mbi.audio_output*/
	@(private)
	Audio_Output :: struct {
		started:bool,
		failed:bool, // the chip would not start, so nothing tries again
		channels:[MAX_AUDIO_VOICES]Audio_Channel, // here and not on a stack: the chip's driver keeps pointers to the buffers
	}

	/*Starts the sound chip the first time; false when there can be no sound*/
	@(private = "file")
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
		output.started = true
		return true
	}

	/*Called by shutdown. The sounds themselves are the game's to free, before or after*/
	@(private)
	stop_audio_output :: proc() {
		if mbi.audio_output.started do ctru.ndspExit()
		mbi.audio_output = {}
		mbi.audio_mixer = {}
	}

	/*Linear memory as an Odin allocator, for the WAV and OGG readers to write their samples straight into*/
	@(private = "file")
	get_linear_allocator :: proc() -> runtime.Allocator {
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
			audio, ok = read_ogg(bytes, get_linear_allocator())
		} else {
			audio, ok = read_wav(bytes, get_linear_allocator())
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
		if len(audio.samples) == 0 do return
		playing := false
		for &voice, slot in mbi.audio_mixer.voices {
			if !voice.playing || raw_data(voice.audio.samples) != raw_data(audio.samples) do continue
			ctru.ndspChnReset(i32(slot))
			playing = true
		}
		end_mixer_voices_of(&mbi.audio_mixer, audio)
		// The chip hears of it a few milliseconds from now, and until then reads on: what is loaded next must not be there yet
		if playing do ctru.svcSleepThread(15_000_000)
		delete(audio.samples, get_linear_allocator())
	}

	/*
		Starts `audio` from its beginning, over whatever else is playing, itself included. The voice is for changing or stopping this
		one playing of it, and can be ignored. When MAX_AUDIO_VOICES are playing, the oldest that does not loop makes way
	*/
	play_audio :: proc(audio:Audio, settings := Audio_Settings{}) -> Audio_Voice {
		if !start_audio_output() do return {}
		end_finished_voices()
		handle := start_mixer_voice(&mbi.audio_mixer, audio, settings)
		if handle == {} do return {}

		id := i32(handle.slot)
		channel := &mbi.audio_output.channels[handle.slot]
		ctru.ndspChnReset(id) // also lets go of the voice this one may have taken the place of
		ctru.ndspChnSetInterp(id, .LINEAR)
		ctru.ndspChnSetRate(id, f32(audio.sample_rate))
		ctru.ndspChnSetFormat(id, ctru.NDSP_FORMAT_STEREO_PCM16 if audio.channels == 2 else ctru.NDSP_FORMAT_MONO_PCM16)
		channel^ = {gains = -1} // no volume there is, so the first is always told: a reset channel is at full
		set_channel_gains(handle.slot, calculate_voice_gains(mbi.audio_mixer, mbi.audio_mixer.voices[handle.slot]))
		queue_audio(handle.slot, looping = settings.looping)
		return handle
	}

	/*Ends the voice*/
	stop_audio :: proc(voice:Audio_Voice) {
		found := find_audio_voice(voice)
		if found == nil do return
		// Silent now, and let go of at the next poll_events: cut off in one step, a sound ends in a click
		found.stopping = true
		set_channel_gains(voice.slot, {})
	}

	/*Whether the voice is still playing: false once it reaches its end or is stopped*/
	is_audio_playing :: proc(voice:Audio_Voice) -> bool {
		return find_audio_voice(voice) != nil
	}

	/*Whether the voice starts over at its end. Turned off, it plays to the end it is heading for and stops there*/
	set_audio_looping :: proc(voice:Audio_Voice, looping:bool) {
		found := find_audio_voice(voice)
		if found == nil || found.looping == looping do return
		found.looping = looping
		mbi.audio_output.channels[voice.slot].position = ctru.ndspChnGetSamplePos(i32(voice.slot))
		if looping && !mbi.audio_output.channels[voice.slot].loop_queued do queue_audio(voice.slot, looping = true)
	}

	/*1 is as recorded, 0 silent (and still playing); above 1 is louder, and distorts where the sum passes what the speakers take*/
	set_audio_volume :: proc(voice:Audio_Voice, volume:f32) {
		if found := find_audio_voice(voice); found != nil do found.volume = max(volume, 0)
	}

	/*The volume the voice was given, before any distance; 0 for one that has ended*/
	get_audio_volume :: proc(voice:Audio_Voice) -> f32 {
		found := find_audio_voice(voice)
		return found.volume if found != nil else 0
	}

	/*Where the voice is heard from. Call it each frame for a sound on something that moves*/
	set_audio_position :: proc {
		set_audio_position_3d,
		set_audio_position_2d,
	}

	set_audio_position_3d :: proc(voice:Audio_Voice, position:[3]f32) {
		if found := find_audio_voice(voice); found != nil do found.position = position
	}

	set_audio_position_2d :: proc(voice:Audio_Voice, position:[2]f32) {
		set_audio_position_3d(voice, {position.x, position.y, 0})
	}

	/*How the voice fades with distance. Only one with a position does*/
	set_audio_attenuation :: proc(voice:Audio_Voice, attenuation:Audio_Attenuation) {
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
		set_mixer_listener(&mbi.audio_mixer, position, forward)
	}

	set_audio_listener_2d :: proc(position:[2]f32) {
		set_audio_listener_3d({position.x, position.y, 0})
	}

	/*Called by poll_events: ends what has finished, and gives the chip each other voice's volume where it changed*/
	@(private)
	update_audio_channels :: proc() {
		if !mbi.audio_output.started do return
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
}

#+build windows

package matchbox

/*
	Audio output (PC)
	=================
	WASAPI, in shared mode: Windows mixes the game with everything else that is playing. A thread of its own waits for the
	device to ask for more, about every 10 ms, and has the mixer (audio.odin) fill it.

	It mixes at the device's own rate and channel count rather than ask Windows to convert: the mixer resamples each voice as
	it is, so converting the sum again would only cost quality, and it leaves one thing less for Wine to do as Windows does.

	WASAPI does not follow the user to another device. A stream stays with the one it was opened on, so plugging in headphones
	would leave the game playing through the speakers, and unplugging them would end it. Once a second the thread asks which
	device is the default and moves to it. With none at all the voices still move on, unheard, so a game waiting for a sound to
	end is not stuck.
*/

import "base:runtime"
import "core:sync"
import "core:time"
import win "core:sys/windows"

import "vendor:windows/wasapi"

/*Lives in mbi.audio_output*/
@(private)
Audio_Output :: struct {
	thread:win.HANDLE, // made by the first sound; nil until then
	quit:win.HANDLE, // an event: the thread is to end
	failed:bool, // the thread could not be made, so nothing tries again
}

@(private)
Audio_Output_Settings :: struct {
	buffer:time.Duration, // how much sound the device holds, which is how late a sound is heard at most
	device_check:time.Duration, // how often to ask which device is the default
	silent_step:time.Duration, // how much the voices move on by at a time while there is no device
}

/*One device, open and playing*/
@(private = "file")
Audio_Stream :: struct {
	client:^wasapi.IAudioClient,
	renderer:^wasapi.IAudioRenderClient,
	ready:win.HANDLE, // an event: the device wants more
	device_id:win.LPWSTR,
	capacity:u32, // frames the device holds
	sample_rate:int,
	channels:int,
	mix:[]f32, // stereo, room for `capacity` frames
}

/*Starts the thread the first time; false when there can be no sound*/
@(private)
start_audio_output :: proc() -> bool {
	output := &mbi.audio_output
	if output.thread != nil do return true
	if output.failed do return false
	output.quit = win.CreateEventW(nil, true, false, nil)
	if output.quit != nil do output.thread = win.CreateThread(nil, 0, run_audio_thread, nil, 0, nil)
	if output.thread != nil do return true
	stop_audio_output()
	output.failed = true
	log_message(.Warning, "matchbox: the audio thread could not start, so there is no sound")
	return false
}

/*Called by shutdown. The sounds themselves are the game's to free, before or after*/
@(private)
stop_audio_output :: proc() {
	output := &mbi.audio_output
	if output.thread != nil {
		win.SetEvent(output.quit)
		win.WaitForSingleObject(output.thread, win.INFINITE)
		win.CloseHandle(output.thread)
	}
	if output.quit != nil do win.CloseHandle(output.quit)
	output^ = {}
}

@(private = "file")
run_audio_thread :: proc "system" (_:rawptr) -> win.DWORD {
	context = runtime.default_context()
	quit := mbi.audio_output.quit

	// Late here is a gap in the sound, and the work is short, so it goes ahead of the game's own threads
	win.SetThreadPriority(win.GetCurrentThread(), win.THREAD_PRIORITY_HIGHEST)
	win.CoInitializeEx(nil, .MULTITHREADED)
	defer win.CoUninitialize()

	devices:^wasapi.IMMDeviceEnumerator
	if win.FAILED(win.CoCreateInstance(wasapi.CLSID_MMDeviceEnumerator, nil, win.CLSCTX_ALL, wasapi.IID_IMMDeviceEnumerator, cast(^win.LPVOID)&devices)) {
		devices = nil
	}
	defer if devices != nil do devices->Release()

	warned := false
	for {
		stream, opened := open_audio_stream(devices)
		quitting:bool
		if opened {
			warned = false
			quitting = play_audio_stream(devices, &stream, quit)
		} else {
			if !warned do log_message(.Warning, "matchbox: no audio device could be opened, so there is no sound until there is one")
			warned = true
			quitting = play_to_nothing(quit)
		}
		close_audio_stream(&stream)
		if quitting do return 0
	}
}

/*Opens the default device. `stream` holds what was made even on a false, for close_audio_stream*/
@(private = "file")
open_audio_stream :: proc(devices:^wasapi.IMMDeviceEnumerator) -> (stream:Audio_Stream, ok:bool) {
	if devices == nil do return
	device:^wasapi.IMMDevice
	if win.FAILED(devices->GetDefaultAudioEndpoint(.Render, .Console, &device)) do return
	defer device->Release()
	if win.FAILED(device->GetId(&stream.device_id)) do return
	if win.FAILED(device->Activate(wasapi.IID_IAudioClient, win.CLSCTX_ALL, nil, cast([^]rawptr)&stream.client)) do return

	device_format:^wasapi.WAVEFORMATEX
	if win.FAILED(stream.client->GetMixFormat(&device_format)) do return
	defer win.CoTaskMemFree(device_format)

	format := device_format
	flags := win.DWORD(wasapi.AUDCLNT_FLAG.STREAM_EVENTCALLBACK)
	// Shared mode is f32 on every Windows there is. Should a driver say otherwise, this is the one case Windows converts for us
	own_format := wasapi.WAVEFORMATEX {
		wFormatTag = .IEEE_FLOAT,
		nChannels = 2,
		nSamplesPerSec = 48000,
		nAvgBytesPerSec = 48000 * 8,
		nBlockAlign = 8,
		wBitsPerSample = 32,
	}
	if !is_float_format(device_format) {
		format = &own_format
		flags |= win.DWORD(wasapi.AUDCLNT_FLAG.STREAM_AUTOCONVERTPCM) | win.DWORD(wasapi.AUDCLNT_FLAG.STREAM_SRC_DEFAULT_QUALITY)
	}
	stream.sample_rate = int(format.nSamplesPerSec)
	stream.channels = int(format.nChannels)

	buffer := wasapi.REFERENCE_TIME(mbi.audio_output_settings.buffer / 100) // in units of 100 ns
	if win.FAILED(stream.client->Initialize(.SHARED, flags, buffer, 0, format, nil)) do return
	stream.ready = win.CreateEventW(nil, false, false, nil)
	if stream.ready == nil do return
	if win.FAILED(stream.client->SetEventHandle(stream.ready)) do return
	if win.FAILED(stream.client->GetBufferSize(&stream.capacity)) do return
	if win.FAILED(stream.client->GetService(wasapi.IID_IAudioRenderClient, cast(^rawptr)&stream.renderer)) do return
	stream.mix = make([]f32, int(stream.capacity) * 2)

	// Filled before it starts, so the first thing heard is not a gap
	if !fill_audio_stream(&stream) do return
	return stream, win.SUCCEEDED(stream.client->Start())
}

@(private = "file")
close_audio_stream :: proc(stream:^Audio_Stream) {
	if stream.client != nil do stream.client->Stop()
	if stream.renderer != nil do stream.renderer->Release()
	if stream.client != nil do stream.client->Release()
	if stream.ready != nil do win.CloseHandle(stream.ready)
	if stream.device_id != nil do win.CoTaskMemFree(rawptr(stream.device_id))
	delete(stream.mix)
	stream^ = {}
}

/*Keeps the device fed until it goes, another becomes the default (false for both: open again), or the game quits (true)*/
@(private = "file")
play_audio_stream :: proc(devices:^wasapi.IMMDeviceEnumerator, stream:^Audio_Stream, quit:win.HANDLE) -> (quitting:bool) {
	settings := mbi.audio_output_settings
	events := [2]win.HANDLE{quit, stream.ready}
	checked := time.tick_now()
	for {
		// The timeout is for a device that stops asking without a word: filling it then finds the error
		if win.WaitForMultipleObjects(2, &events[0], false, 200) == win.WAIT_OBJECT_0 do return true
		if !fill_audio_stream(stream) do return false
		if time.tick_since(checked) >= settings.device_check {
			checked = time.tick_now()
			if !is_default_device(devices, stream.device_id) do return false
		}
	}
}

/*Mixes as much as the device has room for; false when it is gone*/
@(private = "file")
fill_audio_stream :: proc(stream:^Audio_Stream) -> bool {
	waiting:u32
	if win.FAILED(stream.client->GetCurrentPadding(&waiting)) do return false
	frames := stream.capacity - min(waiting, stream.capacity)
	if frames == 0 do return true
	buffer:[^]byte
	if win.FAILED(stream.renderer->GetBuffer(frames, &buffer)) do return false

	mix := stream.mix[:int(frames) * 2]
	{
		sync.guard(&mbi.audio_lock)
		mix_audio(&mbi.audio_mixer, mix, stream.sample_rate)
	}
	spread_stereo(mix, (cast([^]f32)buffer)[:int(frames) * stream.channels], stream.channels)
	return win.SUCCEEDED(stream.renderer->ReleaseBuffer(frames, 0))
}

/*Moves the voices on at the speed they would play, until it is time to look for a device again (false) or the game quits (true)*/
@(private = "file")
play_to_nothing :: proc(quit:win.HANDLE) -> (quitting:bool) {
	SAMPLE_RATE :: 48000
	settings := mbi.audio_output_settings
	unheard := make([]f32, int(time.duration_seconds(settings.silent_step) * SAMPLE_RATE) * 2)
	defer delete(unheard)
	started := time.tick_now()
	for time.tick_since(started) < settings.device_check {
		if win.WaitForSingleObject(quit, win.DWORD(time.duration_milliseconds(settings.silent_step))) == win.WAIT_OBJECT_0 do return true
		sync.guard(&mbi.audio_lock)
		mix_audio(&mbi.audio_mixer, unheard, SAMPLE_RATE)
	}
	return false
}

/*A stereo mix onto the device's channels: the average on one, the front left and right of more, with the others silent*/
@(private)
spread_stereo :: proc(mix, output:[]f32, channels:int) {
	for frame in 0 ..< len(mix) / 2 {
		left, right := mix[frame * 2], mix[frame * 2 + 1]
		speakers := output[frame * channels:][:channels]
		if channels == 1 {
			speakers[0] = (left + right) * 0.5
			continue
		}
		for &speaker in speakers do speaker = 0
		speakers[0] = left
		speakers[1] = right
	}
}

@(private = "file")
is_float_format :: proc(format:^wasapi.WAVEFORMATEX) -> bool {
	if format.wBitsPerSample != 32 do return false
	if format.wFormatTag == .IEEE_FLOAT do return true
	if format.wFormatTag != .EXTENSIBLE do return false
	// By hand: WAVEFORMATEXTENSIBLE is packed in Windows' header and not in Odin's, which puts SubFormat two bytes late
	sub_format := (cast(^win.GUID)(uintptr(format) + 24))^
	return sub_format == wasapi.KSDATAFORMAT_SUBTYPE_IEEE_FLOAT
}

@(private = "file")
is_default_device :: proc(devices:^wasapi.IMMDeviceEnumerator, id:win.LPWSTR) -> bool {
	device:^wasapi.IMMDevice
	if win.FAILED(devices->GetDefaultAudioEndpoint(.Render, .Console, &device)) do return false
	defer device->Release()
	current:win.LPWSTR
	if win.FAILED(device->GetId(&current)) do return false
	defer win.CoTaskMemFree(rawptr(current))
	return string16(cstring16(current)) == string16(cstring16(id))
}

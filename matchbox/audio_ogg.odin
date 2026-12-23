package matchbox

/*
	OGG Vorbis, read with stb_vorbis. Not in audio.odin, whose mixer and WAV reader need no library: stb's comes with Odin for
	the PC, and is built for Android by build_stb_android.bat and for the handhelds by
	3ds_build.bat and vita_build.bat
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
	return {samples, channels, int(information.sample_rate)}, true
}

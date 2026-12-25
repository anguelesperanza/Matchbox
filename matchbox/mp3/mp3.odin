package mp3

/*MP3 decoding, for matchbox's audio_compressed.odin. What it is and why it is C is in mp3.c*/

import "core:c"

when ODIN_OS == .Windows {
	foreign import lib "lib/windows/mp3.lib"
} else when ODIN_OS == .Linux {
	foreign import lib "lib/android/libmp3.a" // Android, the one Linux Matchbox runs on
} else {
	foreign import lib "mp3.o" // a console's build script compiles mp3.c and links it: this name is only there to have one
}

/*A file being decoded. C's own, so only pointers to it are used*/
Decoder :: struct {}

@(default_calling_convention = "c", link_prefix = "matchbox_mp3_")
foreign lib {
	/*nil when `bytes` is not an MP3. They are read from until close*/
	open :: proc(bytes:rawptr, size:c.size_t, channels, sample_rate:^c.int) -> ^Decoder ---
	close :: proc(decoder:^Decoder) ---
	/*In frames, for the file of `size` bytes it was opened from; 0 for a length such a file cannot have*/
	get_length :: proc(decoder:^Decoder, size:c.size_t) -> c.int ---
	/*Fills `output` with up to `frames` frames, left then right for stereo, and answers how many: 0 at the end*/
	read :: proc(decoder:^Decoder, output:[^]i16, frames:c.int) -> c.int ---
	/*Back to the first frame*/
	rewind :: proc(decoder:^Decoder) ---
}

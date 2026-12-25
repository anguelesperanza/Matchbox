/*
	MP3, read with dr_mp3, out of the copy of miniaudio that Odin ships (vendor/miniaudio/src): public domain or MIT-0.

	Not through vendor:miniaudio: its bindings do not compile for the 3DS and the Vita, and bring the whole engine into a PC game
	(docs/api_audit_deferred.md has the comparison). This is the decoder alone, about 25 KB, and the same on every target.

	Everything of miniaudio's is static here, so a game can use vendor:miniaudio itself with no name defined twice, and what
	is not called is left out. 3ds_build.bat and vita_build.bat compile this file; for the PC and Android it is in lib/, from
	development/build_mp3.ps1.

	Only integers and pointers go in and out: Odin and the consoles' C pass floats differently (vito/libm).
*/
#define NDEBUG /* a broken file is to be refused or cut short, not to stop the game */
#define MA_API static
#define MA_NO_DEVICE_IO
#define MA_NO_THREADING
#define MA_NO_RUNTIME_LINKING
#define MA_NO_ENCODING
#define MA_NO_WAV
#define MA_NO_FLAC
#define MA_NO_VORBIS
#define MA_NO_GENERATION
#define MA_NO_RESOURCE_MANAGER
#define MA_NO_NODE_GRAPH
#define MA_NO_ENGINE
#define MINIAUDIO_IMPLEMENTATION
#include "miniaudio.h"

#include <stdlib.h>

/* NULL when it is not an MP3. `bytes` is read from until matchbox_mp3_close */
ma_dr_mp3 *matchbox_mp3_open(const void *bytes, size_t size, int *channels, int *sample_rate) {
	ma_dr_mp3 *mp3 = malloc(sizeof(ma_dr_mp3)); /* some 25 KB: too much for a console thread's stack */
	if (mp3 == NULL) return NULL;
	if (!ma_dr_mp3_init_memory(mp3, bytes, size, NULL)) {
		free(mp3);
		return NULL;
	}
	*channels = (int)mp3->channels;
	*sample_rate = (int)mp3->sampleRate;
	return mp3;
}

void matchbox_mp3_close(ma_dr_mp3 *mp3) {
	if (mp3 == NULL) return;
	ma_dr_mp3_uninit(mp3);
	free(mp3);
}

/* The whole length in frames, less the silence the encoder put at both ends. 0 for one no file of `size` bytes can have */
int matchbox_mp3_get_length(ma_dr_mp3 *mp3, size_t size) {
	ma_uint64 length = ma_dr_mp3_get_pcm_frame_count(mp3);
	/* The file states it itself, so a broken one could ask for gigabytes. An MP3 frame is 24 bytes or more, and 1152 frames of sound at most */
	ma_uint64 most = ((ma_uint64)size / 24 + 1) * 1152;
	return length <= most && length <= 0x3FFFFFFF ? (int)length : 0;
}

/* How many frames it wrote: fewer at the end of the file, then 0 */
int matchbox_mp3_read(ma_dr_mp3 *mp3, short *output, int frames) {
	return (int)ma_dr_mp3_read_pcm_frames_s16(mp3, (ma_uint64)frames, output);
}

void matchbox_mp3_rewind(ma_dr_mp3 *mp3) {
	ma_dr_mp3_seek_to_pcm_frame(mp3, 0);
}

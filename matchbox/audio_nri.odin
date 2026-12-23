#+build windows, linux:android

package matchbox

/*What audio_mixed.odin needs from the PC and Android, where Odin's own lock and heap serve*/

import "base:runtime"
import "core:sync"

@(private)
lock_audio :: proc() {
	sync.lock(&mbi.audio_lock)
}

@(private)
unlock_audio :: proc() {
	sync.unlock(&mbi.audio_lock)
}

/*Where samples are kept. Not context.allocator: poll_events empties that one, and the audio thread reads them until destroy_audio*/
@(private)
get_audio_allocator :: proc() -> runtime.Allocator {
	return runtime.heap_allocator()
}

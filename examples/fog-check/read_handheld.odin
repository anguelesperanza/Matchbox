#+build freestanding

package fog_check

import mb "../../matchbox"

CAN_READ_SCREEN :: false // Vita3K hands the game a black display buffer, so the Vita is measured from a window capture

read_screen :: proc() -> (Pixel_Grid, []u8) {
	return {}, nil
}

// The Vita's go to its log
report :: proc(line:string) {
	mb.print(line)
}

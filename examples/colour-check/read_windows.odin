#+build windows

package colour_check

import "core:fmt"
import mb "../../matchbox"

CAN_READ_SCREEN :: true
READ_BEFORE_PRESENT :: true // the swapchain drops the picture when it presents

// The window's pixels, and the slice to delete after
read_screen :: proc() -> (Pixel_Grid, []u8) {
	pixels, size := mb.read_window_pixels()
	return {raw_data(pixels), int(size.x), .RGBA_ROWS}, pixels
}

report :: proc(line:string) {
	fmt.println(line)
}

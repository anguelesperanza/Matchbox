#+build windows

package clip_check

import "core:fmt"
import mb "../../matchbox"

HAS_BOTTOM_SCREEN :: false
BOTTOM_SCREEN_SIZE :: [2]int{0, 0}
READ_BEFORE_PRESENT :: true // the swapchain drops the picture when it presents

// The window's pixels, and the slice to delete after
read_screen :: proc() -> (Pixel_Grid, []u8) {
	pixels, size := mb.read_window_pixels()
	return {raw_data(pixels), int(size.x), .RGBA_ROWS}, pixels
}

read_bottom_screen :: proc() -> Pixel_Grid {
	return {}
}

report :: proc(line: string) {
	fmt.println(line)
}

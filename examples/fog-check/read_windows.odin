#+build windows

package fog_check

import "core:fmt"
import mb "../../matchbox"

CAN_READ_SCREEN :: true

// The window's pixels, and the slice to delete after; read before render_end, as the swapchain drops the picture when it presents
read_screen :: proc() -> (Pixel_Grid, []u8) {
	pixels, size := mb.read_window_pixels()
	return {raw_data(pixels), int(size.x)}, pixels
}

report :: proc(line:string) {
	fmt.println(line)
}

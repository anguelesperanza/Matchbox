#+build freestanding

package line_check

import "core:strings"
import mb "../../matchbox"
import "../../matchbox/o3dx/ctru"

CAN_READ_SCREEN :: !mb.VITA // Vita3K hands the game a black display buffer, so the Vita is measured from a window capture
READ_BEFORE_PRESENT :: false // the 3DS reads what the display was last given

// The top screen as last presented; nothing to delete
read_screen :: proc() -> (Pixel_Grid, []u8) {
	when mb.VITA {
		return {}, nil
	} else {
		width, height: u16
		pixels := ([^]u8)(ctru.gfxGetFramebuffer(.TOP, .LEFT, &width, &height))
		return {pixels, int(width), .PANEL_BGR}, nil
	}
}

// The Vita's all go to its log; the 3DS shows only failures, as every glyph of the bottom screen's log is a draw and ten lines overflow its command buffer
report :: proc(line:string) {
	when !mb.VITA do if !strings.contains(line, "FAIL") do return
	mb.print(line)
}

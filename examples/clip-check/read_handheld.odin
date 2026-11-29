#+build freestanding

package clip_check

import mb "../../matchbox"
import "../../matchbox/o3dx/ctru"
import "../../matchbox/vito/sce"

HAS_BOTTOM_SCREEN :: !mb.VITA
BOTTOM_SCREEN_SIZE :: [2]int{320, 240}
READ_BEFORE_PRESENT :: false // both read what the display was last given

// The screen as last presented; nothing to delete
read_screen :: proc() -> (Pixel_Grid, []u8) {
	when mb.VITA {
		buffer := sce.DisplayFrameBuf{size = size_of(sce.DisplayFrameBuf)}
		sce.sceDisplayGetFrameBuf(&buffer, .IMMEDIATE)
		return {([^]u8)(buffer.base), int(buffer.pitch), .VITA_DISPLAY}, nil
	} else {
		width, height: u16
		pixels := ([^]u8)(ctru.gfxGetFramebuffer(.TOP, .LEFT, &width, &height))
		return {pixels, int(width), .PANEL_BGR}, nil
	}
}

read_bottom_screen :: proc() -> Pixel_Grid {
	when mb.VITA {
		return {}
	} else {
		width, height: u16
		pixels := ([^]u8)(ctru.gfxGetFramebuffer(.BOTTOM, .LEFT, &width, &height))
		return {pixels, int(width), .PANEL_BGR}
	}
}

// The Vita's go to its log; the 3DS's would cover the bottom screen being measured, so they show only on the top screen
report :: proc(line: string) {
	when mb.VITA do mb.print(line)
}

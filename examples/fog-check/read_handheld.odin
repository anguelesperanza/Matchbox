#+build freestanding

package fog_check

import "core:log"
import mb "../../matchbox"
import "../../matchbox/o3dx/ctru"

CAN_READ_SCREEN :: !mb.VITA // Vita3K hands the game a black display buffer, so the Vita is measured from a window capture
READ_AFTER_PRESENT :: true // the 3DS's framebuffer holds the frame once render_end has handed it over, as render-check reads it

// The 3DS's top screen as a top-down RGBA picture: its framebuffer is 240 wide and 400 tall, B, G, R, scanned up from the player's bottom left
read_screen :: proc() -> (Pixel_Grid, []u8) {
	when mb.VITA {
		return {}, nil
	} else {
		width, height:u16
		source := ([^]u8)(ctru.gfxGetFramebuffer(.TOP, .LEFT, &width, &height))
		columns, rows := int(height), int(width)
		pixels := make([]u8, columns * rows * 4)
		for y in 0 ..< rows do for x in 0 ..< columns {
			from := (x * rows + (rows - 1 - y)) * 3
			to := (y * columns + x) * 4
			pixels[to], pixels[to + 1], pixels[to + 2], pixels[to + 3] = source[from + 2], source[from + 1], source[from], 255
		}
		return {raw_data(pixels), columns}, pixels
	}
}

// The Vita's go to its log; the 3DS's to its bottom screen and to sdmc:/fog_check.txt, since its few lines scroll away before a capture can read them all
report :: proc(line:string) {
	mb.print(line)
	report_to_file(line)
}

report_to_file :: proc(line:string) {
	when !mb.VITA {
		file := ctru.fopen("sdmc:/fog_check.txt", "a")
		if file == nil do return
		ctru.fwrite(raw_data(line), 1, uint(len(line)), file)
		newline := u8('\n')
		ctru.fwrite(&newline, 1, 1, file)
		ctru.fclose(file)
	}
}

// Passes the log on and keeps a copy in the report file on the 3DS, so its one-time warnings can be counted after the run
wrap_logger :: proc(next: log.Logger) -> log.Logger {
	when mb.VITA {
		return next
	} else {
		kept := new(log.Logger)
		kept^ = next
		forward :: proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
			next := (^log.Logger)(data)^
			report_to_file(text)
			if next.procedure != nil do next.procedure(next.data, level, text, options, location)
		}
		return log.Logger{procedure = forward, data = kept, lowest_level = next.lowest_level, options = next.options}
	}
}

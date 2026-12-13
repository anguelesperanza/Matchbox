package text_check

/*
	The check for batched text and sprites on the handhelds: a lot of text and a few hundred sprites, drawn every frame
	without the 3DS's command buffer running out. Before the fix every glyph and sprite was its own draw, and about ten
	lines of text on the 3DS's bottom screen crashed it in GPUCMD_AddInternal.

	The top screen has 24 lines of text on the left and 300 8x8 sprites on the right: 240 cut-outs of one texture, then
	60 blended ones alternating between two textures, so a run must break at every one of them and keep its order. The
	3DS's bottom screen has 20 lines of the game's own, and over them the print log, filled at start and added to every
	60 frames. The second line shows the draws the last frame took (mbi.draw_count) and the frames run.

	-define:TEXT_CHECK_FEW=true draws a small part of the same scene, at the same places: few enough draws to run on the
	3DS before the fix, so a capture of it can be compared with the full scene after. -define:TEXT_CHECK_STRESS=true adds
	4000 sprites that alternate textures, which no batch can join: the 3DS must drop what overflows, warn once and run on.
	PC: `odin build examples/text-check -out:build/text_check.exe`. 3DS and Vita: the build scripts, named
	text_check.3dsx / text_check.vpk, titled "text-check"
*/

import "core:fmt"
import mb "../../matchbox"

FEW :: #config(TEXT_CHECK_FEW, false)
STRESS :: #config(TEXT_CHECK_STRESS, false)
STRESS_SPRITES :: 4000

TOP_LINES :: 6 when FEW else 24
BOTTOM_LINES :: 0 when FEW else 20
LOG_LINES :: 3 when FEW else 30
SPRITE_COLUMNS :: 12
SPRITE_ROWS :: 25
BLENDED_FROM_ROW :: 20 // rows from here on are blended and alternate between the two textures

// Which sprite rows the small scene draws: the first two of the cut-outs and the first blended one
is_row_drawn :: proc(row:int) -> bool {
	when FEW do return row < 2 || row == BLENDED_FROM_ROW
	return true
}

main :: proc() {
	mb.init("text-check", 960, 544)
	defer mb.shutdown()

	window := mb.get_window_size()
	scale := f32(window[1]) / 240 // the layout is in 3DS top-screen pixels, scaled to the window's height
	mb.set_screen_height(f32(window[1]))

	font := mb.create_font(mb.DEFAULT_FONT_BYTES, 8 * scale, 1)
	defer mb.destroy(font)

	// A: yellow on the left half, cyan on the right, solid. B: magenta at half alpha
	pixels_a: [8 * 8][4]u8
	pixels_b: [8 * 8][4]u8
	for index in 0 ..< 64 {
		pixels_a[index] = {255, 255, 0, 255} if index % 8 < 4 else {0, 255, 255, 255}
		pixels_b[index] = {255, 0, 255, 128}
	}
	texture_a := mb.create_texture_from_pixels(&pixels_a, 8, 8, .POINT)
	texture_b := mb.create_texture_from_pixels(&pixels_b, 8, 8, .POINT)
	defer mb.destroy_texture(texture_a)
	defer mb.destroy_texture(texture_b)

	for index in 0 ..< LOG_LINES do mb.print(fmt.tprintf("log %02d: printed at start, one of %d", index, LOG_LINES))

	frames := 0
	last_frame_draws := 0
	previous_count := mb.mbi.draw_count
	for mb.is_running() {
		mb.poll_events()
		// Everything since the last frame's render_start, its print log included
		last_frame_draws = mb.mbi.draw_count - previous_count
		previous_count = mb.mbi.draw_count
		if !FEW && frames > 0 && frames % 60 == 0 do mb.print(fmt.tprintf("frame %d: %d draws", frames, last_frame_draws))

		mb.render_start()
		mb.clear_background({0, 0, 0, 1})

		mb.screen_start()
		low, high := mb.calculate_visible_rectangle()
		line_height := mb.calculate_line_height(font)
		for line in 0 ..< TOP_LINES {
			text: string
			switch line {
			case 0: text = "text-check"
			case 1: text = fmt.tprintf("draws %d  frame %d", last_frame_draws, frames)
			case:   text = fmt.tprintf("%02d The quick brown fox jumps over", line)
			}
			mb.render_text(font, text, {low.x + 4 * scale, high.y - line_height * f32(line + 1), 0})
		}

		// The sprite field's top left, in 3DS pixels from the screen's top left: x 284, y 4
		origin := [2]f32{low.x + 284 * scale, high.y - 4 * scale}
		for row in 0 ..< SPRITE_ROWS {
			if !is_row_drawn(row) do continue
			for column in 0 ..< SPRITE_COLUMNS {
				blended := row >= BLENDED_FROM_ROW
				texture := texture_b if blended && column % 2 == 1 else texture_a
				sprite := mb.create_sprite(texture, {origin.x + f32(column) * 9 * scale, origin.y - f32(row) * 9 * scale, 0}, 1 / scale)
				sprite.pivot = {0, 1} // the top left sits at the position
				mb.render_sprite(sprite, .BLENDED if blended else .CUTOUT)
			}
		}
		// Drawn last, over the field, so what the 3DS drops is these and not the text
		when STRESS {
			for index in 0 ..< STRESS_SPRITES {
				texture := texture_b if index % 2 == 1 else texture_a
				sprite := mb.create_sprite(texture, {origin.x + f32(index % SPRITE_COLUMNS) * 9 * scale, origin.y - f32(index / SPRITE_COLUMNS % SPRITE_ROWS) * 9 * scale, 0}, 1 / scale)
				sprite.pivot = {0, 1}
				mb.render_sprite(sprite, .BLENDED)
			}
		}
		mb.screen_end()

		mb.bottom_screen_start()
		bottom_low, bottom_high := mb.calculate_bottom_screen_visible_rectangle()
		for line := 0; line < BOTTOM_LINES; line += 1 { // a C-style loop: Odin rejects the empty range 0 ..< 0 of the small scene

			mb.render_text(font, fmt.tprintf("bottom %02d: the game's own text under the log", line), {bottom_low.x + 4, bottom_high.y - line_height * f32(line + 1), 0}, {0.6, 0.9, 0.6, 1})
		}
		mb.bottom_screen_end()

		mb.render_end()
		frames += 1
	}
}

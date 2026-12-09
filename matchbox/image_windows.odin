#+build windows

package matchbox

/*
	Images drawn on the CPU: text and PNG files (PC)
	================================================
	stb_truetype draws each glyph's coverage and stb's PNG writer saves the file. The handhelds link no stb yet
	(image_handheld_freestanding_arm32.odin)
*/

import "core:c"
import "core:math"
import "core:strings"

import stbi "vendor:stb/image"
import stbtt "vendor:stb/truetype"

Backend_Image_Font :: struct {
	info:stbtt.fontinfo,
}

/*A font for render_image_text from a .ttf's bytes, which are copied. Not ok when stb cannot read them*/
create_image_font :: proc(bytes:[]u8) -> (font:Image_Font, ok:bool) {
	if len(bytes) == 0 do return {}, false
	font.bytes = make([]u8, len(bytes))
	copy(font.bytes, bytes)
	if !stbtt.InitFont(&font.info, raw_data(font.bytes), stbtt.GetFontOffsetForIndex(raw_data(font.bytes), 0)) {
		delete(font.bytes)
		return {}, false
	}
	return font, true
}

destroy_image_font :: proc(font:^Image_Font) {
	delete(font.bytes)
	font^ = {}
}

/*The text's width and height in pixels at `size`, the line's height in pixels. One line: a newline is not a break*/
calculate_image_text_size :: proc(font:Image_Font, text:string, size:f32) -> [2]f32 {
	if len(font.bytes) == 0 do return {}
	info := font.info
	scale := stbtt.ScaleForPixelHeight(&info, size)
	width:f32
	previous:rune = -1
	for character in text {
		advance, bearing:i32
		stbtt.GetCodepointHMetrics(&info, character, &advance, &bearing)
		if previous >= 0 do width += f32(stbtt.GetCodepointKernAdvance(&info, previous, character)) * scale
		width += f32(advance) * scale
		previous = character
	}
	return {width, size}
}

/*
	`text` with its top left at `position`, `size` pixels from the top of the line to the bottom. Each glyph's edge is
	blended by how much of the pixel it covers, unlike the shapes. Placed on whole pixels, so text is as sharp as the font
*/
render_image_text :: proc(image:^Image, font:Image_Font, text:string, position:[2]f32, size:f32, color:[4]f32) {
	if len(font.bytes) == 0 || size <= 0 do return
	info := font.info
	scale := stbtt.ScaleForPixelHeight(&info, size)
	ascent, descent, gap:i32
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &gap)
	baseline := position.y + f32(ascent) * scale
	bytes := calculate_image_color(color)
	x := position.x
	previous:rune = -1
	for character in text {
		if previous >= 0 do x += f32(stbtt.GetCodepointKernAdvance(&info, previous, character)) * scale
		x0, y0, x1, y1:i32
		stbtt.GetCodepointBitmapBox(&info, character, scale, scale, &x0, &y0, &x1, &y1)
		width, height := x1 - x0, y1 - y0
		if width > 0 && height > 0 {
			coverage := make([]u8, int(width) * int(height), context.temp_allocator)
			stbtt.MakeCodepointBitmap(&info, raw_data(coverage), width, height, width, scale, scale, character)
			left := i32(math.round(x)) + x0
			top := i32(math.round(baseline)) + y0
			for row in 0 ..< height {
				for column in 0 ..< width {
					covered := coverage[int(row) * int(width) + int(column)]
					if covered == 0 do continue
					blend_image_pixel(image, left + column, top + row, {bytes.r, bytes.g, bytes.b, u8(u32(covered) * u32(bytes.a) / 255)})
				}
			}
		}
		advance, bearing:i32
		stbtt.GetCodepointHMetrics(&info, character, &advance, &bearing)
		x += f32(advance) * scale
		previous = character
	}
}

/*Saves the image as a PNG at `path`, with its alpha. False when the file could not be written*/
write_image_png :: proc(image:Image, path:string) -> bool {
	if image.width <= 0 || image.height <= 0 do return false
	path_c := strings.clone_to_cstring(path, context.temp_allocator)
	return stbi.write_png(path_c, image.width, image.height, 4, raw_data(image.pixels), c.ptrdiff_t(image.width * 4)) != 0
}

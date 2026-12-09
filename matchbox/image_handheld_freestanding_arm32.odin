#+build freestanding arm32

package matchbox

/*
	Images drawn on the CPU: text and PNG files (3DS and Vita)
	==========================================================
	The shapes in image.odin work here; text and PNG files need stb, which the handhelds do not link yet. Declared so a
	game written for PC builds, and the first call says why it stops (as skybox_handheld_freestanding_arm32.odin does)
*/

@(private)
Backend_Image_Font :: struct {}

create_image_font :: proc(bytes:[]u8) -> (font:Image_Font, ok:bool) {
	panic("Text in an image is PC only for now")
}

destroy_image_font :: proc(font:^Image_Font) {
	delete(font.bytes)
	font^ = {}
}

calculate_image_text_size :: proc(font:Image_Font, text:string, size:f32) -> [2]f32 {
	panic("Text in an image is PC only for now")
}

render_image_text :: proc(image:^Image, font:Image_Font, text:string, position:[2]f32, size:f32, color:[4]f32) {
	panic("Text in an image is PC only for now")
}

write_image_png :: proc(image:Image, path:string) -> bool {
	panic("Writing a PNG is PC only for now")
}

load_image :: proc(filename:string, allocator := context.allocator) -> (image:Image) {
	panic("load_image is PC only for now")
}

load_image_checked :: proc(filename:string, allocator := context.allocator) -> (image:Image, ok:bool) {
	panic("load_image_checked is PC only for now")
}

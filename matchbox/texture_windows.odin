#+build windows

package matchbox

/*
	Texture
	=======
	Creates / Loads images onto the GPU from the assets folder

	uses core:image for image decoding
*/

import "core:os"
import "core:strings"
import "core:image"
import _ "core:image/png" // registers the PNG decoder


load_texture :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false) -> (texture:Texture) {
	ok:bool
	texture, ok = load_texture_checked(filename, filter, mipmaps)
	ensure(ok, "Failed to load texture") // Might change to a checkered pattern if no image is loaded
	return
}

/*
	The same as load_texture, but a file that is missing, will not decode, is not 8 bits a channel or does not divide into its
	columns and rows is `ok` = false (with the reason printed) and not a stop. For a tool that opens whatever it is pointed at.
	Nothing is allocated when `ok` is false
*/
load_texture_checked :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false) -> (texture:Texture, ok:bool) {
	path, found := find_asset(filename, .IMAGE)
	if found == false {
		print("No such image file:", filename)
		return {}, false
	}
	defer delete(path)

	meta, meta_found := load_texture_meta(path)

	loaded_image, err := image.load_from_file(path, options = {.alpha_add_if_missing})
	if err != nil {
		print("Could not read image", path)
		return {}, false
	}
	defer image.destroy(loaded_image)

	if loaded_image.depth != 8 || loaded_image.channels != 4 {
		print("Textures must be 8 bits per channel:", path)
		return {}, false
	}
	if i32(loaded_image.width) % meta.columns != 0 || i32(loaded_image.height) % meta.rows != 0 {
		print("Texture size must divide evenly into its columns and rows:", path)
		return {}, false
	}

	texture = create_texture_from_pixels(raw_data(loaded_image.pixels), i32(loaded_image.width), i32(loaded_image.height), filter, mipmaps)

	texture.pixels_per_unit = meta.pixels_per_unit
	texture.source_pixels_per_unit = meta.source_pixels_per_unit
	texture.columns = meta.columns
	texture.rows = meta.rows
	texture.frame_count = meta.frame_count
	if meta_found == false {
		texture.guessed_meta = calculate_guessed_texture_meta(loaded_image.pixels[:], texture.width, texture.height)
	}
	return texture, true
}

/*
	Puts RGBA pixels (8 bits per channel, `width * 4` bytes a row) on the GPU.

	For pictures made at run time, like a font atlas. There is no file, so no .meta:
	one frame, one pixel per unit. The caller owns `pixels` and can free them afterwards.
	`mipmaps` makes its smaller sizes too (texture_mipmap.odin), for a texture seen small or from far off.
*/
create_texture_from_pixels :: proc(pixels:rawptr, width, height:i32, filter:Filter_Mode = .LINEAR, mipmaps := false) -> (texture:Texture) {
	texture = create_gpu_texture(pixels, width, height, filter, mipmaps)
	set_default_texture_meta(&texture)
	return
}

/*A picture with no .meta: one frame, one pixel per unit*/
@(private = "file")
set_default_texture_meta :: proc(texture:^Texture) {
	meta := default_texture_meta()
	texture.pixels_per_unit = meta.pixels_per_unit
	texture.source_pixels_per_unit = meta.source_pixels_per_unit
	texture.columns = meta.columns
	texture.rows = meta.rows
	texture.frame_count = meta.frame_count
}

/*Reads `name.meta` from next to the image. No file means the defaults (ppu 1, one frame) and `found` false*/
@(private)
load_texture_meta :: proc(image_path:string) -> (meta:Texture_Meta, found:bool) {
	extension_start := strings.last_index_byte(image_path, '.')
	if extension_start < 0 {
		return default_texture_meta(), false
	}

	meta_path := strings.concatenate({image_path[:extension_start], ".meta"})
	defer delete(meta_path)

	if os.is_file(meta_path) == false {
		return default_texture_meta(), false
	}

	bytes, read_err := os.read_entire_file(meta_path, context.allocator)
	ensure(read_err == nil, "Could not read the .meta file")
	defer delete(bytes)

	error:string
	line:int
	meta, error, line = parse_texture_meta(string(bytes))
	if error != "" {
		print(meta_path, "line", line, ":", error)
		panic("Bad .meta file")
	}
	return meta, true
}


/*Whether two Textures are the same picture on the GPU, rather than equal copies of the values around it*/
@(private)
is_same_texture :: proc(first, second:Texture) -> bool {
	return first.gpu_texture == second.gpu_texture
}

destroy_texture :: proc(texture:Texture) {
	destroy_gpu_texture(texture)
}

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


/*
	The image `filename` names in the assets folder. `linear` is for a picture that holds numbers rather than colours, such as a
	normal map: sampled as stored, where a colour is decoded from sRGB to light (PC; the handhelds sample every texture as stored)
*/
load_texture :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture) {
	ok:bool
	texture, ok = load_texture_checked(filename, filter, mipmaps, linear)
	ensure(ok, "Failed to load texture") // Might change to a checkered pattern if no image is loaded
	return
}

/*
	The same as load_texture, but a file that is missing, will not decode, is not 8 bits a channel or does not divide into its
	columns and rows is `ok` = false (with the reason printed) and not a stop. For a tool that opens whatever it is pointed at.
	Nothing is allocated when `ok` is false
*/
load_texture_checked :: proc(filename:string, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture, ok:bool) {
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

	texture = create_texture_from_pixels(raw_data(loaded_image.pixels), i32(loaded_image.width), i32(loaded_image.height), filter, mipmaps, linear)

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
	`mipmaps` makes its smaller sizes too (texture_mipmap.odin), for a texture seen small or from far off. `linear` keeps the
	pixels as numbers rather than sRGB colours, for a normal map (load_texture says more).
*/
create_texture_from_pixels :: proc(pixels:rawptr, width, height:i32, filter:Filter_Mode = .LINEAR, mipmaps := false, linear := false) -> (texture:Texture) {
	texture = create_gpu_texture(pixels, width, height, filter, mipmaps, linear)
	set_default_texture_meta(&texture)
	return
}

/*
	Replaces a texture's pixels with RGBA ones (8 bits per channel), all of them or the rectangle `region` {x, y, width, height} in
	pixels from the top left; a region of zero size is the whole texture. `pixels` is the region's: `width * 4` bytes a row. Every
	copy of the Texture shows it from the next draw on, a sprite's or a model part's included, and what a camera has queued but not
	yet drawn draws with it too, as that happens at camera_end. Works inside a frame and between frames; between, it waits for the
	GPU. A texture with mipmaps is updated whole, its smaller sizes made again; a region of one stops. PC only for now
*/
update_texture :: proc(texture:Texture, pixels:rawptr, region:[4]i32 = {}) {
	ensure(texture.gpu_texture != nil, "update_texture needs a texture")
	state := &mbi.render_target_state
	ensure(!state.is_active || state.active.texture.gpu_texture != texture.gpu_texture, "update_texture was called on the render target being drawn into")
	whole := region[2] == 0 && region[3] == 0
	area := [4]i32{0, 0, texture.width, texture.height} if whole else region
	ensure(area[2] > 0 && area[3] > 0 && area[0] >= 0 && area[1] >= 0 && area[0] + area[2] <= texture.width && area[1] + area[3] <= texture.height, "update_texture's region is not inside the texture")
	levels: [][]u8
	if texture.mip_count > 1 {
		ensure(whole, "update_texture can only update a texture with mipmaps whole: its smaller sizes are made from all of it")
		levels = create_mipmap_levels(([^]u8)(pixels)[:int(texture.width) * int(texture.height) * 4], texture.width, texture.height, context.temp_allocator, texture.linear)
	}
	update_gpu_texture(texture, pixels, area, levels)
}

/*A picture with no .meta: one frame, one pixel per unit*/
@(private = "file")
set_default_texture_meta :: proc(texture:^Texture) {
	meta := get_default_texture_meta()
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
		return get_default_texture_meta(), false
	}

	meta_path := strings.concatenate({image_path[:extension_start], ".meta"})
	defer delete(meta_path)

	if os.is_file(meta_path) == false {
		return get_default_texture_meta(), false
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

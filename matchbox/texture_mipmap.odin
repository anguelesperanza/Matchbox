package matchbox

import "core:math"

/*
	Mipmaps
	=======
	A texture's smaller copies, each half the size of the one before down to one pixel. The GPU reads the one nearest the
	size the texture is drawn at, so a picture seen from far off is averaged rather than sampled a pixel here and there,
	which is what makes it shimmer. Made on the CPU here, for every target: the PC uploads them (create_gpu_texture).

	**Averaged in linear light.** The pixels are sRGB, and the average of two sRGB values is darker than the two lights
	mixed: a black and white check halved in sRGB is 128 grey, where the light that leaves it is 188. Each level is
	decoded, averaged and encoded again.

	**Weighted by alpha.** A see-through pixel's colour is whatever the painter left there, often black. Averaged in
	evenly, it darkens the edge of a cut-out at every level; weighted by how much each pixel covers, it leaves no fringe.
*/

/*How many sizes a texture of this size has, the full one included: 1 + how often the longer side halves before it is 1*/
calculate_mip_count :: proc(width, height:i32) -> i32 {
	longest := max(width, height, 1)
	return i32(math.floor(math.log2(f32(longest)))) + 1
}

/*The size of one level: halved `level` times, rounded down, never under 1*/
calculate_mip_size :: proc(width, height:i32, level:i32) -> [2]i32 {
	return {max(width >> u32(level), 1), max(height >> u32(level), 1)}
}

/*
	Every level after the first, each made from the one before: RGBA8 sRGB, `width * 4` bytes a row, or numbers kept as
	they are when `linear` (a normal map, averaged without the decode). `levels[0]` is the level half the size of
	`pixels`. Freed with destroy_mipmap_levels
*/
create_mipmap_levels :: proc(pixels:[]u8, width, height:i32, allocator := context.allocator, linear := false) -> (levels:[][]u8) {
	count := calculate_mip_count(width, height)
	levels = make([][]u8, count - 1, allocator)
	source := pixels
	source_size := [2]i32{width, height}
	for level in 1 ..< count {
		size := calculate_mip_size(width, height, level)
		levels[level - 1] = calculate_half_size_pixels(source, source_size, size, linear, allocator)
		source = levels[level - 1]
		source_size = size
	}
	return
}

destroy_mipmap_levels :: proc(levels:[][]u8, allocator := context.allocator) {
	for level in levels do delete(level, allocator)
	delete(levels, allocator)
}

/*
	`source` brought down to `size`. Each pixel averages the two by two source pixels under it; where a side was odd its
	last row or column is left out, which is what a GPU's own mipmaps do and loses a pixel's width at worst
*/
@(private = "file")
calculate_half_size_pixels :: proc(source:[]u8, source_size, size:[2]i32, linear:bool, allocator := context.allocator) -> []u8 {
	result := make([]u8, int(size.x) * int(size.y) * 4, allocator)
	step := [2]i32{source_size.x > 1 ? 2 : 1, source_size.y > 1 ? 2 : 1}
	for y in 0 ..< size.y {
		for x in 0 ..< size.x {
			light:[3]f32
			coverage:f32
			samples:f32
			for dy in 0 ..< step.y {
				for dx in 0 ..< step.x {
					at := (int(y * step.y + dy) * int(source_size.x) + int(x * step.x + dx)) * 4
					alpha := f32(source[at + 3]) / 255
					for channel in 0 ..< 3 do light[channel] += (f32(source[at + channel]) / 255 if linear else calculate_srgb_to_linear(source[at + channel])) * alpha
					coverage += alpha
					samples += 1
				}
			}
			at := (int(y) * int(size.x) + int(x)) * 4
			if coverage > 0 {
				for channel in 0 ..< 3 do result[at + channel] = u8(clamp(light[channel] / coverage, 0, 1) * 255 + 0.5) if linear else calculate_linear_to_srgb(light[channel] / coverage)
			}
			result[at + 3] = u8(coverage / samples * 255 + 0.5)
		}
	}
	return result
}

/*One sRGB byte as linear light, 0..1*/
@(private)
calculate_srgb_to_linear :: proc(value:u8) -> f32 {
	v := f32(value) / 255
	if v <= 0.04045 do return v / 12.92
	return math.pow((v + 0.055) / 1.055, 2.4)
}

/*Linear light, 0..1, as an sRGB byte*/
@(private)
calculate_linear_to_srgb :: proc(value:f32) -> u8 {
	v := clamp(value, 0, 1)
	encoded := v * 12.92 if v <= 0.0031308 else 1.055 * math.pow(v, 1 / 2.4) - 0.055
	return u8(encoded * 255 + 0.5)
}

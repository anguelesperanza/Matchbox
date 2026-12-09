package matchbox

/*
	Images drawn on the CPU
	=======================
	A picture in memory that the GPU never sees, for what ends up as a file: an exported sheet, a saved picture. Drawing
	on the GPU and reading it back would need a window and a frame, and the export has to work from a test as well.

		image := mb.create_image(200, 100, mb.WHITE)
		defer mb.destroy(&image)
		mb.render_image_rectangle(&image, {10, 10}, {50, 30}, mb.MAROON)
		mb.render_image_text(&image, font, "Hello", {10, 50}, 24, mb.BLACK)   // PC
		mb.write_image_png(image, "hello.png")                                 // PC

	**Pixels from the top left, y down**, as an image file lies, not the world's y up. Pixel (x, y) covers x..x+1 and
	y..y+1, and **a shape takes the pixels whose centres it covers**: edges are crisp, with no partial pixels, so a 10
	pixel square at whole numbers is exactly 100 pixels. Text is the exception: its glyphs come with coverage, which
	blends.

	**Colours are sRGB, as everywhere in Matchbox, and blending is in linear light**, as the GPU blends into the sRGB
	window, so a see-through shape looks the same drawn here as drawn there. An opaque colour is written as given.

	The shapes are plain Odin and work on every target. Text and PNG files use stb, which only the PC links for now
	(image_windows.odin); the handhelds stop with a message. So does load_image, whose decoder is the PC's too

		sheet := mb.load_image("tiles.png")                         // PC
		tile := mb.crop_image(sheet, {16, 0}, {16, 16})              // a new image; the sheet is untouched
		texture := mb.create_texture_from_image(tile, .POINT)
*/

import "base:runtime"
import "core:math"
import "core:math/linalg"

/*A picture in memory: `width * height` pixels, top row first, sRGB bytes with straight (not premultiplied) alpha*/
Image :: struct {
	width:i32,
	height:i32,
	pixels:[][4]u8,
	// Where `pixels` came from, so destroy_image gives them back there: a slice does not carry its allocator, and freeing
	// a temp-allocator image through context.allocator is a bad free a tracking allocator reports. Set by whatever made it
	allocator:runtime.Allocator,
}

/*An image every pixel of which is `color`. `destroy(&image)` frees it*/
create_image :: proc(width, height:i32, color := [4]f32{0, 0, 0, 0}, allocator := context.allocator) -> (image:Image) {
	ensure(width > 0 && height > 0, "An image needs a width and a height")
	image = {width = width, height = height, pixels = make([][4]u8, int(width) * int(height), allocator), allocator = allocator}
	bytes := calculate_image_color(color)
	for &pixel in image.pixels do pixel = bytes
	return
}

/*Frees the pixels through the allocator they came from. Safe on a zero Image, which has neither*/
destroy_image :: proc(image:^Image) {
	if image.pixels != nil && image.allocator.procedure != nil do delete(image.pixels, image.allocator)
	image^ = {}
}

/*An API colour (0..1 sRGB) as the bytes an image stores*/
@(private)
calculate_image_color :: proc(color:[4]f32) -> [4]u8 {
	return {u8(clamp(color.r, 0, 1) * 255 + 0.5), u8(clamp(color.g, 0, 1) * 255 + 0.5), u8(clamp(color.b, 0, 1) * 255 + 0.5), u8(clamp(color.a, 0, 1) * 255 + 0.5)}
}

/*
	`color` over pixel (x, y), by its alpha, in linear light; outside the image it is dropped. The colour is the image's
	bytes, so a shape works it out once, not per pixel
*/
@(private)
blend_image_pixel :: proc(image:^Image, x, y:i32, color:[4]u8) {
	if x < 0 || y < 0 || x >= image.width || y >= image.height || color.a == 0 do return
	pixel := &image.pixels[int(y) * int(image.width) + int(x)]
	if color.a == 255 || pixel.a == 0 {
		pixel^ = color
		return
	}
	alpha := f32(color.a) / 255
	under := f32(pixel.a) / 255
	out := alpha + under * (1 - alpha)
	for channel in 0 ..< 3 {
		mixed := (calculate_srgb_to_linear(color[channel]) * alpha + calculate_srgb_to_linear(pixel[channel]) * under * (1 - alpha)) / out
		pixel[channel] = calculate_linear_to_srgb(mixed)
	}
	pixel.a = u8(out * 255 + 0.5)
}

/*One pixel, blended over what is there*/
render_image_pixel :: proc(image:^Image, position:[2]i32, color:[4]f32) {
	blend_image_pixel(image, position.x, position.y, calculate_image_color(color))
}

/*The pixels whose centres are in `position`..`position + size`; a pixel centre on the far edge is left out, so two rectangles that meet share no pixel*/
render_image_rectangle :: proc(image:^Image, position, size:[2]f32, color:[4]f32) {
	if size.x <= 0 || size.y <= 0 do return
	bytes := calculate_image_color(color)
	// The first pixel whose centre is at or past the edge, and the first past the far edge
	low := [2]i32{i32(math.ceil(position.x - 0.5)), i32(math.ceil(position.y - 0.5))}
	high := [2]i32{i32(math.ceil(position.x + size.x - 0.5)), i32(math.ceil(position.y + size.y - 0.5))}
	for y in max(low.y, 0) ..< min(high.y, image.height) {
		for x in max(low.x, 0) ..< min(high.x, image.width) do blend_image_pixel(image, x, y, bytes)
	}
}

/*A border `thickness` wide inside the rectangle, its four sides meeting without overlap*/
render_image_rectangle_outline :: proc(image:^Image, position, size:[2]f32, thickness:f32, color:[4]f32) {
	if size.x <= 0 || size.y <= 0 || thickness <= 0 do return
	t := thickness
	if t * 2 >= size.x || t * 2 >= size.y {
		render_image_rectangle(image, position, size, color)
		return
	}
	render_image_rectangle(image, position, {size.x, t}, color) // top
	render_image_rectangle(image, {position.x, position.y + size.y - t}, {size.x, t}, color) // bottom
	render_image_rectangle(image, {position.x, position.y + t}, {t, size.y - t * 2}, color) // left
	render_image_rectangle(image, {position.x + size.x - t, position.y + t}, {t, size.y - t * 2}, color) // right
}

/*A filled circle, or a ring when `inner` is 0 or more: what render_image_circle and render_image_circle_outline draw*/
@(private = "file")
Image_Shape :: struct {
	centre:[2]f32,
	radius:f32,
	inner:f32, // a ring's inner radius: a pixel must be further out than this. Below 0 for a filled circle
}

@(private = "file")
render_image_ring :: proc(image:^Image, shape:Image_Shape, color:[4]f32) {
	if shape.radius <= 0 do return
	bytes := calculate_image_color(color)
	top := i32(math.floor(shape.centre.y - shape.radius)) - 1
	bottom := i32(math.ceil(shape.centre.y + shape.radius)) + 1
	left := i32(math.floor(shape.centre.x - shape.radius)) - 1
	right := i32(math.ceil(shape.centre.x + shape.radius)) + 1
	for y in max(top, 0) ..< min(bottom, image.height) {
		for x in max(left, 0) ..< min(right, image.width) {
			distance := linalg.length([2]f32{f32(x) + 0.5, f32(y) + 0.5} - shape.centre)
			if distance <= shape.radius && distance > shape.inner do blend_image_pixel(image, x, y, bytes)
		}
	}
}

/*The pixels whose centres are within `radius` of `centre`*/
render_image_circle :: proc(image:^Image, centre:[2]f32, radius:f32, color:[4]f32) {
	render_image_ring(image, {centre, radius, -1}, color)
}

/*A ring `thickness` wide inside `radius`: the pixels whose centres are within `radius` and further than `radius - thickness`*/
render_image_circle_outline :: proc(image:^Image, centre:[2]f32, radius, thickness:f32, color:[4]f32) {
	if thickness <= 0 do return
	render_image_ring(image, {centre, radius, radius - thickness if thickness < radius else -1}, color)
}

/*The pixels whose centres are inside the triangle (or on an edge); either winding*/
render_image_triangle :: proc(image:^Image, a, b, c:[2]f32, color:[4]f32) {
	area := calculate_edge_side(a, b, c)
	if area == 0 do return
	bytes := calculate_image_color(color)
	top := max(i32(math.floor(min(a.y, b.y, c.y))), 0)
	bottom := min(i32(math.ceil(max(a.y, b.y, c.y))) + 1, image.height)
	left := max(i32(math.floor(min(a.x, b.x, c.x))), 0)
	right := min(i32(math.ceil(max(a.x, b.x, c.x))) + 1, image.width)
	for y in top ..< bottom {
		for x in left ..< right {
			point := [2]f32{f32(x) + 0.5, f32(y) + 0.5}
			// Divided by the area, so the three are positive inside whichever way the corners were given
			if calculate_edge_side(b, c, point) / area >= 0 && calculate_edge_side(c, a, point) / area >= 0 && calculate_edge_side(a, b, point) / area >= 0 {
				blend_image_pixel(image, x, y, bytes)
			}
		}
	}
}

/*Twice the signed area of p, q, r: which side of p->q the point r is on*/
@(private = "file")
calculate_edge_side :: proc(p, q, r:[2]f32) -> f32 {
	return (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
}

/*
	A line `thickness` wide with flat ends, centred on start..end. One across or down the image is the rectangle it covers,
	so a one-pixel line on a whole number takes the pixels just before it, the same way round whichever way it runs (a
	rotated-rectangle test would put a line across on one side and a line down on the other)
*/
render_image_line :: proc(image:^Image, start, end:[2]f32, thickness:f32, color:[4]f32) {
	if thickness <= 0 || start == end do return
	half := thickness / 2
	if start.x == end.x {
		render_image_rectangle(image, {start.x - half, min(start.y, end.y)}, {thickness, abs(end.y - start.y)}, color)
		return
	}
	if start.y == end.y {
		render_image_rectangle(image, {min(start.x, end.x), start.y - half}, {abs(end.x - start.x), thickness}, color)
		return
	}
	bytes := calculate_image_color(color)
	length := linalg.length(end - start)
	along := (end - start) / length
	across := [2]f32{-along.y, along.x}
	top := max(i32(math.floor(min(start.y, end.y) - half)), 0)
	bottom := min(i32(math.ceil(max(start.y, end.y) + half)) + 1, image.height)
	left := max(i32(math.floor(min(start.x, end.x) - half)), 0)
	right := min(i32(math.ceil(max(start.x, end.x) + half)) + 1, image.width)
	for y in top ..< bottom {
		for x in left ..< right {
			offset := [2]f32{f32(x) + 0.5, f32(y) + 0.5} - start
			distance := linalg.dot(offset, along)
			if distance >= 0 && distance < length && abs(linalg.dot(offset, across)) < half do blend_image_pixel(image, x, y, bytes)
		}
	}
}

/*`source` over `destination` with its top left at `position`, blended by its alpha; what falls outside is dropped*/
render_image_onto :: proc(destination:^Image, source:Image, position:[2]i32) {
	for row in 0 ..< source.height {
		for column in 0 ..< source.width {
			blend_image_pixel(destination, position.x + column, position.y + row, source.pixels[int(row) * int(source.width) + int(column)])
		}
	}
}

/*
	A TrueType font kept whole for render_image_text, so one font draws at any size: a `Font` is an atlas baked on the GPU at
	one size, with the glyphs' pixels gone from the CPU, which cannot draw a sheet's several sizes. `destroy(&font)` frees it
*/
Image_Font :: struct {
	using backend:Backend_Image_Font, // stb's view of the file on PC (image_windows.odin)
	bytes:[]u8, // the font file, copied: stb reads it for every glyph
}

/*
	Making, reading and reshaping images
	------------------------------------
	**Each reshaping procedure takes an `Image` and returns a new one**, leaving the source as it was: crop_image,
	resize_image, flip_image and rotate_image. The render_image_ procedures, which take `^Image`, are the ones that change
	an image in place. A reshape usually wants the source kept (a tile cut from a sheet, a thumbnail of a picture still
	being edited), and resizing in place would mean reallocating behind a pointer the caller holds. So the signature says
	it: `^Image` writes, `Image` reads. `destroy` both
*/

/*An image holding a copy of `pixels`, `width * height` of them, top row first. `destroy(&image)` frees it*/
create_image_from_pixels :: proc(pixels:[][4]u8, width, height:i32, allocator := context.allocator) -> (image:Image) {
	ensure(width > 0 && height > 0, "An image needs a width and a height")
	ensure(len(pixels) == int(width) * int(height), "create_image_from_pixels needs width * height pixels")
	image = {width = width, height = height, pixels = make([][4]u8, len(pixels), allocator), allocator = allocator}
	copy(image.pixels, pixels)
	return
}

/*
	The bytes of pixel (x, y), from the top left, or {0, 0, 0, 0} off the image. Bytes, not a 0..1 colour, because they are
	what the image holds: a float would round on the way back in. Off the image is not a stop, since the usual reason to ask
	is a position worked out from something else (a neighbour, a scaled point, a brush's edge)
*/
get_image_pixel :: proc(image:Image, position:[2]i32) -> [4]u8 {
	if position.x < 0 || position.y < 0 || position.x >= image.width || position.y >= image.height do return {}
	return image.pixels[int(position.y) * int(image.width) + int(position.x)]
}

/*
	A new image of the `size` pixels from `position` (top left) on. Whatever of it falls off the source is clear, so the
	result is always `size`: cutting a sheet into tiles gives every tile the same size even when the sheet is short at an
	edge
*/
crop_image :: proc(image:Image, position, size:[2]i32, allocator := context.allocator) -> (cropped:Image) {
	cropped = create_image(size.x, size.y, allocator = allocator)
	for y in 0 ..< size.y {
		for x in 0 ..< size.x do cropped.pixels[int(y) * int(size.x) + int(x)] = get_image_pixel(image, position + {x, y})
	}
	return
}

/*
	A new image `width` by `height` with the source stretched over it. `.POINT` takes the nearest pixel, for pixel art;
	`.LINEAR` blends the four nearest, in linear light and weighted by alpha, so a see-through pixel does not darken the
	edge of an opaque one beside it (blending the bytes as they are does both). Four samples, not an average of every pixel
	covered: shrinking by more than half skips some, as a GPU's bilinear filter does without mipmaps
*/
resize_image :: proc(image:Image, width, height:i32, filter:Filter_Mode = .LINEAR, allocator := context.allocator) -> (resized:Image) {
	ensure(image.width > 0 && image.height > 0, "resize_image needs an image")
	resized = create_image(width, height, allocator = allocator)
	scale := [2]f32{f32(image.width) / f32(width), f32(image.height) / f32(height)}
	for y in 0 ..< height {
		for x in 0 ..< width {
			// Where this pixel's centre falls on the source, in the source's pixels
			centre := ([2]f32{f32(x), f32(y)} + 0.5) * scale
			out := &resized.pixels[int(y) * int(width) + int(x)]
			if filter == .POINT {
				out^ = get_image_pixel(image, {min(i32(centre.x), image.width - 1), min(i32(centre.y), image.height - 1)})
				continue
			}
			out^ = calculate_image_bilinear(image, centre - 0.5)
		}
	}
	return
}

/*The four pixels around `point` blended, where pixel (x, y)'s centre is at x, y; past the edges the edge pixel*/
@(private = "file")
calculate_image_bilinear :: proc(image:Image, point:[2]f32) -> [4]u8 {
	low := [2]i32{i32(math.floor(point.x)), i32(math.floor(point.y))}
	along := point - [2]f32{f32(low.x), f32(low.y)}
	sum:[4]f32 // linear colour times alpha, then alpha
	for corner in ([4][2]i32{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) {
		at := low + corner
		pixel := get_image_pixel(image, {clamp(at.x, 0, image.width - 1), clamp(at.y, 0, image.height - 1)})
		weight := (along.x if corner.x == 1 else 1 - along.x) * (along.y if corner.y == 1 else 1 - along.y)
		alpha := f32(pixel.a) / 255
		for channel in 0 ..< 3 do sum[channel] += calculate_srgb_to_linear(pixel[channel]) * alpha * weight
		sum.a += alpha * weight
	}
	if sum.a <= 0 do return {}
	return {calculate_linear_to_srgb(sum.r / sum.a), calculate_linear_to_srgb(sum.g / sum.a), calculate_linear_to_srgb(sum.b / sum.a), u8(sum.a * 255 + 0.5)}
}

Flip_Direction :: enum {
	HORIZONTAL, // left and right swap
	VERTICAL, // top and bottom swap
}

/*A new image, the source mirrored*/
flip_image :: proc(image:Image, direction:Flip_Direction, allocator := context.allocator) -> (flipped:Image) {
	flipped = create_image(image.width, image.height, allocator = allocator)
	for y in 0 ..< image.height {
		for x in 0 ..< image.width {
			from := [2]i32{image.width - 1 - x, y} if direction == .HORIZONTAL else [2]i32{x, image.height - 1 - y}
			flipped.pixels[int(y) * int(image.width) + int(x)] = get_image_pixel(image, from)
		}
	}
	return
}

/*
	A new image, the source turned `quarter_turns` times 90 degrees counter-clockwise (negative turns go clockwise), the way
	a Sprite's rotation turns. Whole quarter turns only, so every pixel lands on a pixel and nothing is resampled. An odd
	number swaps the width and height
*/
rotate_image :: proc(image:Image, quarter_turns:int, allocator := context.allocator) -> (rotated:Image) {
	turns := ((quarter_turns % 4) + 4) % 4
	size := [2]i32{image.width, image.height} if turns % 2 == 0 else [2]i32{image.height, image.width}
	rotated = create_image(size.x, size.y, allocator = allocator)
	for y in 0 ..< size.y {
		for x in 0 ..< size.x {
			// The source pixel that lands on (x, y). A quarter turn counter-clockwise, with y down, brings the source's
			// right-hand column to the top row
			from:[2]i32
			switch turns {
			case 0: from = {x, y}
			case 1: from = {image.width - 1 - y, x}
			case 2: from = {image.width - 1 - x, image.height - 1 - y}
			case 3: from = {y, image.height - 1 - x}
			}
			rotated.pixels[int(y) * int(size.x) + int(x)] = get_image_pixel(image, from)
		}
	}
	return
}

/*
	The image put on the GPU as a texture, with no .meta: one frame, one pixel per unit, as create_texture_from_pixels. The
	pixels are copied up, so the image can be changed or destroyed afterwards without touching the texture
*/
create_texture_from_image :: proc(image:Image, filter:Filter_Mode = .LINEAR, mipmaps := false) -> (texture:Texture) {
	ensure(image.width > 0 && image.height > 0, "create_texture_from_image needs an image")
	return create_texture_from_pixels(raw_data(image.pixels), image.width, image.height, filter, mipmaps)
}

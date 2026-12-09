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
	(image_windows.odin); the handhelds stop with a message
*/

import "core:math"
import "core:math/linalg"

/*A picture in memory: `width * height` pixels, top row first, sRGB bytes with straight (not premultiplied) alpha*/
Image :: struct {
	width:i32,
	height:i32,
	pixels:[][4]u8,
}

/*An image every pixel of which is `color`. `destroy(&image)` frees it*/
create_image :: proc(width, height:i32, color := [4]f32{0, 0, 0, 0}, allocator := context.allocator) -> (image:Image) {
	ensure(width > 0 && height > 0, "An image needs a width and a height")
	image = {width = width, height = height, pixels = make([][4]u8, int(width) * int(height), allocator)}
	bytes := calculate_image_color(color)
	for &pixel in image.pixels do pixel = bytes
	return
}

destroy_image :: proc(image:^Image) {
	delete(image.pixels)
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

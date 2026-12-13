#+build windows

package matchbox

/*
	render_texture_nine_slice (sprite.odin) and render_tilemap (tilemap.odin) drawn on WARP into a 64x64 target through a
	screen camera 64 units tall, one unit a pixel: pixel (px, py) is centred on (px - 31.5, 31.5 - py). Every colour is 0 or
	255 in each channel, which the sRGB round trip keeps exactly
*/

import "core:sync"
import "core:testing"

@(private = "file")
SIZE :: 64

@(private = "file")
Saved_Device :: struct {
	backend:           Backend_State,
	opaque_items:      [dynamic]Render_Item,
	transparent_items: [dynamic]Render_Item,
	camera_active:     bool,
	state:             Render_Target_State,
}

@(private = "file")
start_device :: proc() -> (saved:Saved_Device, ok:bool) {
	sync.mutex_lock(&render_queue_lock)
	saved = {mbi.backend, mbi.opaque_items, mbi.transparent_items, mbi.camera_active, mbi.render_target_state}
	if !start_test_gpu() do return saved, false
	mbi.opaque_items = {}
	mbi.transparent_items = {}
	return saved, true
}

@(private = "file")
stop_device :: proc(saved:Saved_Device) {
	stop_test_gpu()
	mbi.backend = saved.backend
	mbi.opaque_items = saved.opaque_items
	mbi.transparent_items = saved.transparent_items
	mbi.camera_active = saved.camera_active
	mbi.render_target_state = saved.state
	sync.mutex_unlock(&render_queue_lock)
}

@(private = "file")
pixel_at :: proc(pixels:[]u8, x, y:int) -> [4]u8 {
	offset := (y * SIZE + x) * 4
	return {pixels[offset], pixels[offset + 1], pixels[offset + 2], pixels[offset + 3]}
}

@(private = "file") RED :: [4]u8{255, 0, 0, 255}
@(private = "file") GREEN_BYTES :: [4]u8{0, 255, 0, 255}
@(private = "file") BLUE_BYTES :: [4]u8{0, 0, 255, 255}
@(private = "file") YELLOW_BYTES :: [4]u8{255, 255, 0, 255}
@(private = "file") WHITE_BYTES :: [4]u8{255, 255, 255, 255}
@(private = "file") CYAN_BYTES :: [4]u8{0, 255, 255, 255}
@(private = "file") MAGENTA_BYTES :: [4]u8{255, 0, 255, 255}

/*
	A 6x6 panel with 2-pixel borders. Each corner is red, green, blue and yellow from its top left, so a corner drawn
	stretched, mirrored or turned shows; each edge is white on its outer row and cyan on its inner one, so an edge stretched
	across its thickness shows; the middle is magenta
*/
@(private = "file")
create_panel_image :: proc() -> Image {
	image := create_image(6, 6)
	corner := [2][2][4]u8{{RED, GREEN_BYTES}, {BLUE_BYTES, YELLOW_BYTES}} // [row][column]
	for y in 0 ..< 6 {
		for x in 0 ..< 6 {
			region := [2]int{x / 2, y / 2}
			pixel := MAGENTA_BYTES
			if region.x != 1 && region.y != 1 {
				pixel = corner[y % 2][x % 2]
			} else if region.y != 1 {
				pixel = WHITE_BYTES if y == 0 || y == 5 else CYAN_BYTES // top or bottom edge
			} else if region.x != 1 {
				pixel = WHITE_BYTES if x == 0 || x == 5 else CYAN_BYTES // left or right edge
			}
			image.pixels[y * 6 + x] = pixel
		}
	}
	return image
}

@(test)
a_nine_slice_keeps_its_corners_and_edge_thickness_and_stretches_the_rest :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	image := create_panel_image()
	defer destroy_image(&image)
	texture := create_texture_from_image(image, .POINT)
	defer destroy_texture(texture)

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	// 40 by 20 units at one pixel a unit: pixels 12..51 across, 22..41 down
	render_texture_nine_slice(texture, {0, 0, 0}, {40, 20}, {2, 2, 2, 2})
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)

	// Each corner is its four texture pixels, one to a screen pixel, the right way round
	for corner in ([4][2]int{{12, 22}, {50, 22}, {12, 40}, {50, 40}}) {
		testing.expectf(t, pixel_at(pixels, corner.x, corner.y) == RED, "corner at %v: %v", corner, pixel_at(pixels, corner.x, corner.y))
		testing.expect_value(t, pixel_at(pixels, corner.x + 1, corner.y), GREEN_BYTES)
		testing.expect_value(t, pixel_at(pixels, corner.x, corner.y + 1), BLUE_BYTES)
		testing.expect_value(t, pixel_at(pixels, corner.x + 1, corner.y + 1), YELLOW_BYTES)
	}
	// The edges stretch along their length and keep their two rows
	wrong := 0
	for x in 14 ..< 50 {
		if pixel_at(pixels, x, 22) != WHITE_BYTES || pixel_at(pixels, x, 23) != CYAN_BYTES do wrong += 1
		if pixel_at(pixels, x, 40) != CYAN_BYTES || pixel_at(pixels, x, 41) != WHITE_BYTES do wrong += 1
	}
	for y in 24 ..< 40 {
		if pixel_at(pixels, 12, y) != WHITE_BYTES || pixel_at(pixels, 13, y) != CYAN_BYTES do wrong += 1
		if pixel_at(pixels, 50, y) != CYAN_BYTES || pixel_at(pixels, 51, y) != WHITE_BYTES do wrong += 1
		for x in 14 ..< 50 do if pixel_at(pixels, x, y) != MAGENTA_BYTES do wrong += 1
	}
	testing.expect_value(t, wrong, 0)
	// Nothing outside the rectangle
	testing.expect_value(t, pixel_at(pixels, 11, 30), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 52, 30), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 30, 21), [4]u8{0, 0, 0, 255})
	testing.expect_value(t, pixel_at(pixels, 30, 42), [4]u8{0, 0, 0, 255})
}

@(test)
a_tilemap_draws_its_tiles_in_their_cells_and_queues_only_the_visible_ones :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// Tile 0 red, tile 1 green, 2x2 pixels each
	tiles := create_image(4, 2, {1, 0, 0, 1})
	defer destroy_image(&tiles)
	render_image_rectangle(&tiles, {2, 0}, {2, 2}, {0, 1, 0, 1})
	tileset := create_texture_from_image(tiles, .POINT)
	defer destroy_texture(tileset)

	// 20 by 20 cells of 4 units from (-40, 40): 80 units square, wider than the 64 seen, so x and y -32..32 show columns and
	// rows 2 to 18, 17 by 17
	tilemap := create_tilemap(tileset, 20, 20, tile_size = {4, 4}, position = {-40, 40, 0}, tile_source_size = {2, 2})
	defer destroy_tilemap(&tilemap)
	for row in i32(0) ..< 20 {
		for column in i32(0) ..< 20 do set_tile(&tilemap, {column, row}, (column + row) % 2)
	}
	set_tile(&tilemap, {10, 10}, -1) // an empty cell, in view
	set_tile(&tilemap, {11, 10}, 9) // past the tileset's two tiles: drawn as nothing

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_tilemap(tilemap)
	queued := len(mbi.opaque_items) + len(mbi.transparent_items)
	draws := mbi.draw_count
	camera_end()
	draws = mbi.draw_count - draws
	render_target_end()
	testing.expect_value(t, queued, 17 * 17 - 2)
	testing.expect_value(t, draws, 1) // every visible tile in one batched draw (batch_windows.odin)

	pixels := read_render_target_pixels(target, context.temp_allocator)
	wrong := 0
	for row in 2 ..< 18 {
		for column in 2 ..< 18 {
			// The pixel at the cell's centre: x -40 + 4 column + 2, y 40 - 4 row - 2
			px, py := -40 + 4 * column + 2 + 32, 32 - (40 - 4 * row - 2)
			want := RED if (column + row) % 2 == 0 else GREEN_BYTES
			if (column == 10 || column == 11) && row == 10 do want = {0, 0, 0, 255}
			if pixel_at(pixels, px, py) != want {
				wrong += 1
				testing.expectf(t, false, "cell %v, %v: %v, wanted %v", column, row, pixel_at(pixels, px, py), want)
			}
		}
	}
	testing.expect_value(t, wrong, 0)
	// A cell's edge pixels are its own, with no seam: cell (8, 8) covers x -8..-4 and y 8..4, pixels 24..27 and 24..27
	for y in 24 ..< 28 {
		for x in 24 ..< 28 do testing.expect_value(t, pixel_at(pixels, x, y), RED)
	}
	testing.expect_value(t, pixel_at(pixels, 28, 24), GREEN_BYTES)
}

@(test)
a_tileset_with_spacing_and_margin_draws_only_its_tiles :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// Two 2x2 tiles, red then green, 1 pixel apart and 1 in from every edge: 1 + 2 + 1 + 2 + 1 = 7 by 4. The gaps and the
	// border are magenta, so a tile read from the wrong place shows it
	tiles := create_image(7, 4, {1, 0, 1, 1})
	defer destroy_image(&tiles)
	render_image_rectangle(&tiles, {1, 1}, {2, 2}, {1, 0, 0, 1})
	render_image_rectangle(&tiles, {4, 1}, {2, 2}, {0, 1, 0, 1})
	tileset := create_texture_from_image(tiles, .POINT)
	defer destroy_texture(tileset)
	set_texture_meta(&tileset, Texture_Meta{pixels_per_unit = 1, columns = 2, rows = 1, frame_count = 2, spacing = 1, margin = 1})

	// Row 0: a tilemap of 8-unit cells, tile 0 then tile 1, from (-16, 16) and found without tile_source_size
	tilemap := create_tilemap(tileset, 2, 1, tile_size = {8, 8}, position = {-16, 16, 0})
	defer destroy_tilemap(&tilemap)
	testing.expect_value(t, tilemap.tile_source_size, [2]i32{2, 2})
	set_tile(&tilemap, {0, 0}, 0)
	set_tile(&tilemap, {1, 0}, 1)

	// Row 1: the same two frames as sprites, 8 units square, centred at (-12, -4) and (-4, -4)
	sprites := [2]Sprite{create_sprite(tileset, {-12, -4, 0}), create_sprite(tileset, {-4, -4, 0})}
	sprites[1].frame = 1
	for &sprite in sprites do sprite.scale = {4, 4}

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_tilemap(tilemap)
	for sprite in sprites do render_sprite(sprite)
	camera_end()
	render_target_end()

	pixels := read_render_target_pixels(target, context.temp_allocator)
	wrong := 0
	// Every pixel of each 8x8 square: x -16..0 is pixels 16..31, y 16..8 is pixels 16..23 and y 0..-8 is pixels 32..39
	for top in ([2]int{16, 32}) {
		for y in top ..< top + 8 {
			for x in 16 ..< 32 {
				want := RED if x < 24 else GREEN_BYTES
				if pixel_at(pixels, x, y) != want do wrong += 1
			}
		}
	}
	testing.expectf(t, wrong == 0, "%v pixels are not their tile's colour", wrong)
}

@(test)
a_nine_slice_too_small_for_its_borders_shrinks_them_in_proportion :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	image := create_panel_image()
	defer destroy_image(&image)
	texture := create_texture_from_image(image, .POINT)
	defer destroy_texture(texture)

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	// Half a texture pixel a unit: each border is 4 units, so 8 across in a rectangle 4 wide. Both shrink to 2, a texel a
	// pixel, and the middle column goes. Down, 8 of 20 fit and stay 4 each, two pixels a texel. Pixels 30..33, 22..41
	render_texture_nine_slice(texture, {0, 0, 0}, {4, 20}, {2, 2, 2, 2}, pixels_per_unit = 0.5)
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)

	// The left corner's two columns, then the right corner's, each a texel a pixel; the top two rows a texel each
	for y in ([2]int{22, 23}) {
		testing.expectf(t, pixel_at(pixels, 30, y) == RED && pixel_at(pixels, 31, y) == GREEN_BYTES, "top left at row %v: %v %v", y, pixel_at(pixels, 30, y), pixel_at(pixels, 31, y))
		testing.expectf(t, pixel_at(pixels, 32, y) == RED && pixel_at(pixels, 33, y) == GREEN_BYTES, "top right at row %v: %v %v", y, pixel_at(pixels, 32, y), pixel_at(pixels, 33, y))
	}
	testing.expect_value(t, pixel_at(pixels, 30, 24), BLUE_BYTES)
	testing.expect_value(t, pixel_at(pixels, 33, 25), YELLOW_BYTES)
	// The left and right edges meet with no middle between them, and nothing spills past the rectangle
	magenta, outside := 0, 0
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			pixel := pixel_at(pixels, x, y)
			if pixel == MAGENTA_BYTES do magenta += 1
			inside := x >= 30 && x <= 33 && y >= 22 && y <= 41
			if !inside && pixel != {0, 0, 0, 255} do outside += 1
		}
	}
	testing.expect_value(t, magenta, 0)
	testing.expect_value(t, outside, 0)
	testing.expect_value(t, pixel_at(pixels, 30, 30), WHITE_BYTES)
	testing.expect_value(t, pixel_at(pixels, 31, 30), CYAN_BYTES)
	testing.expect_value(t, pixel_at(pixels, 32, 30), CYAN_BYTES)
	testing.expect_value(t, pixel_at(pixels, 33, 30), WHITE_BYTES)
}

@(test)
a_nine_slice_from_an_atlas_uses_only_its_source :: proc(t:^testing.T) {
	defer free_all(context.temp_allocator)
	saved, ok := start_device()
	defer stop_device(saved)
	if ok == false do return

	// The panel at (3, 2) in a grey 12x10 atlas
	panel := create_panel_image()
	defer destroy_image(&panel)
	atlas := create_image(12, 10, {0.5, 0.5, 0.5, 1})
	defer destroy_image(&atlas)
	for y in 0 ..< 6 {
		for x in 0 ..< 6 do atlas.pixels[(y + 2) * 12 + x + 3] = panel.pixels[y * 6 + x]
	}
	texture := create_texture_from_image(atlas, .POINT)
	defer destroy_texture(texture)

	target := create_render_target({width = SIZE, height = SIZE, no_depth = true})
	defer destroy_render_target(&target)
	render_target_start(&target, [4]f32{0, 0, 0, 1})
	camera_start(create_screen_camera(SIZE))
	render_texture_nine_slice(texture, {0, 0, 0}, {40, 20}, {2, 2, 2, 2}, source = {3, 2, 6, 6})
	camera_end()
	render_target_end()
	pixels := read_render_target_pixels(target, context.temp_allocator)

	// As the plain panel draws (a_nine_slice_keeps_its_corners_and_edge_thickness_and_stretches_the_rest), and no grey
	testing.expect_value(t, pixel_at(pixels, 12, 22), RED)
	testing.expect_value(t, pixel_at(pixels, 51, 41), YELLOW_BYTES)
	testing.expect_value(t, pixel_at(pixels, 30, 22), WHITE_BYTES)
	testing.expect_value(t, pixel_at(pixels, 30, 23), CYAN_BYTES)
	testing.expect_value(t, pixel_at(pixels, 30, 30), MAGENTA_BYTES)
	grey := 0
	for y in 0 ..< SIZE {
		for x in 0 ..< SIZE {
			pixel := pixel_at(pixels, x, y)
			if pixel.r != 0 && pixel.r != 255 do grey += 1
		}
	}
	testing.expect_value(t, grey, 0)
}


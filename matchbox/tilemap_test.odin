#+build windows

package matchbox

/*
	Tilemap cells and which of them a camera sees (tilemap.odin), on the CPU: the tileset is a Texture with a size and no GPU
	picture, which is all create_tilemap reads. Drawing is in nine_slice_tilemap_windows_test.odin
*/

import "core:testing"

@(private = "file")
TILESET :: Texture{width = 64, height = 32, columns = 4, rows = 2, frame_count = 8}

@(test)
a_new_tilemap_is_empty_and_cells_read_back_what_was_set :: proc(t:^testing.T) {
	tilemap := create_tilemap(TILESET, 5, 3)
	defer destroy_tilemap(&tilemap)
	testing.expect_value(t, tilemap.tile_source_size, [2]i32{16, 16}) // one of the tileset's frames
	for tile in tilemap.tiles do testing.expect_value(t, tile, -1)

	set_tile(&tilemap, {4, 2}, 7)
	set_tile(&tilemap, {0, 1}, 3)
	set_tile(&tilemap, {5, 0}, 1) // off the map: nothing
	set_tile(&tilemap, {-1, 0}, 1)
	testing.expect_value(t, get_tile(tilemap, {4, 2}), 7)
	testing.expect_value(t, tilemap.tiles[2 * 5 + 4], 7) // row 2, column 4
	testing.expect_value(t, get_tile(tilemap, {0, 1}), 3)
	testing.expect_value(t, tilemap.tiles[5], 3)
	testing.expect_value(t, get_tile(tilemap, {5, 0}), -1)
	testing.expect_value(t, get_tile(tilemap, {0, 3}), -1)
	changed := 0
	for tile in tilemap.tiles do if tile >= 0 do changed += 1
	testing.expect_value(t, changed, 2)

	sized := create_tilemap(TILESET, 1, 1, tile_source_size = {8, 8})
	defer destroy_tilemap(&sized)
	testing.expect_value(t, sized.tile_source_size, [2]i32{8, 8})
}

@(test)
a_world_point_finds_its_cell_counting_rows_down_from_the_top_left :: proc(t:^testing.T) {
	tilemap := create_tilemap(TILESET, 4, 3, tile_size = {2, 0.5}, position = {10, 5, 0})
	defer destroy_tilemap(&tilemap)
	cell, inside := calculate_tilemap_cell(tilemap, {10.1, 4.9})
	testing.expect_value(t, cell, [2]i32{0, 0})
	testing.expect(t, inside)
	cell, inside = calculate_tilemap_cell(tilemap, {17.9, 3.6}) // the last column; 1.4 below the top is row 2
	testing.expect_value(t, cell, [2]i32{3, 2})
	testing.expect(t, inside)
	cell, inside = calculate_tilemap_cell(tilemap, {9.9, 5.1}) // above and left: one before each
	testing.expect_value(t, cell, [2]i32{-1, -1})
	testing.expect(t, !inside)
	_, inside = calculate_tilemap_cell(tilemap, {12, 3.4}) // just below the bottom row
	testing.expect(t, !inside)
}

@(test)
only_the_cells_an_orthographic_camera_sees_are_visited :: proc(t:^testing.T) {
	tilemap := create_tilemap(TILESET, 40, 30)
	defer destroy_tilemap(&tilemap)
	camera := create_camera_2d(4)
	camera.position = {12.5, -3, 10}
	camera.target = {12.5, -3, 0}
	// Aspect 2: x 8.5..16.5 and y -5..-1, so columns 8 to 16 and rows 1 to 5 (row 0 only touches the top edge)
	low, high := calculate_tilemap_visible_cells(tilemap, calculate_camera_view_matrix(camera), {4, 2})
	testing.expect_value(t, low, [2]i32{8, 1})
	testing.expect_value(t, high, [2]i32{17, 6})

	// Turned a quarter about its axis, the camera's width runs up the world: x 10.5..14.5, y -7..1
	camera.up = {1, 0, 0}
	low, high = calculate_tilemap_visible_cells(tilemap, calculate_camera_view_matrix(camera), {4, 2})
	testing.expect_value(t, low, [2]i32{10, 0})
	testing.expect_value(t, high, [2]i32{15, 8})

	// Off the map: nothing to visit
	camera = create_camera_2d(4)
	camera.position = {-100, 0, 10}
	camera.target = {-100, 0, 0}
	low, high = calculate_tilemap_visible_cells(tilemap, calculate_camera_view_matrix(camera), {4, 2})
	testing.expect_value(t, high.x - low.x, 0)

	// Looking along the map's plane, the view is no rectangle of it: every cell
	camera.position = {0, -50, 0}
	camera.target = {0, 0, 0}
	camera.up = {0, 0, 1}
	low, high = calculate_tilemap_visible_cells(tilemap, calculate_camera_view_matrix(camera), {4, 2})
	testing.expect_value(t, low, [2]i32{0, 0})
	testing.expect_value(t, high, [2]i32{40, 30})
}

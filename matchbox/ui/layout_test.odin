#+build windows

package ui

/*
	Grid, worked out by hand
	========================
	Each expected number is worked out on paper from the grid's own definition, not read back from the code. The area is
	1000 wide and 600 tall, centred on the origin, so its top left corner is {-500, 300}, and rows fall towards smaller y.
*/

import "core:testing"

@(test)
a_grid_puts_the_first_cell_at_the_top_left_and_fills_across :: proc(t: ^testing.T) {
	area := create_rectangle_centred({0, 0}, {1000, 600})
	grid := create_grid(area, {100, 50}, 4)

	// Ten fit at this width, but only four items, so the grid is four across and one down
	testing.expect_value(t, grid.columns, 4)
	testing.expect_value(t, grid.rows, 1)

	testing.expect_value(t, calculate_grid_cell(grid, 0), Rectangle{min = {-500, 250}, max = {-400, 300}})
	testing.expect_value(t, calculate_grid_cell(grid, 2), Rectangle{min = {-300, 250}, max = {-200, 300}})
}

@(test)
a_grid_with_a_gap_stretches_items_to_fill_the_width_and_wraps_down :: proc(t: ^testing.T) {
	area := create_rectangle_centred({0, 0}, {1000, 600})
	grid := create_grid(area, {100, 50}, 12, 20)

	// (1000 + 20) / 120 gives eight columns; the eight items and seven gaps fill exactly 1000 across
	testing.expect_value(t, grid.columns, 8)
	testing.expect_value(t, grid.rows, 2)
	// The height is 50 scaled by 107.5 / 100, which f32 cannot hold exactly, so these two are compared within a tolerance
	testing.expect(t, abs(grid.item.x - 107.5) < 0.001, "item width should be 107.5")
	testing.expect(t, abs(grid.item.y - 53.75) < 0.001, "item height should be 53.75")

	// Item 8 starts a row: back at the left edge, one row and one gap down from the top
	cell := calculate_grid_cell(grid, 8)
	testing.expect_value(t, cell.min.x, f32(-500))
	testing.expect(t, abs(cell.max.y - 226.25) < 0.001, "row two should start 73.75 below the top")

	testing.expect(t, abs(calculate_grid_height(grid) - 127.5) < 0.001, "two rows and one gap should be 127.5 tall")
}

@(test)
a_grid_narrower_than_one_item_is_one_column_of_stretched_items :: proc(t: ^testing.T) {
	area := create_rectangle_centred({0, 0}, {50, 600})
	grid := create_grid(area, {100, 50}, 3)

	testing.expect_value(t, grid.columns, 1)
	testing.expect_value(t, grid.rows, 3)
	testing.expect_value(t, grid.item, [2]f32{50, 25})

	testing.expect_value(t, calculate_grid_cell(grid, 2), Rectangle{min = {-25, 225}, max = {25, 250}})
}

@(test)
an_empty_grid_has_no_height_and_no_rows :: proc(t: ^testing.T) {
	grid := create_grid(create_rectangle_centred({0, 0}, {1000, 600}), {100, 50}, 0)

	testing.expect_value(t, grid.rows, 0)
	testing.expect_value(t, calculate_grid_height(grid), f32(0))
}

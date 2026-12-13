#+build windows

package matchbox

import "core:testing"

/*A 4 by 3 grid of 10 by 5 cells, centred on (100, 50): its bottom-left corner is (80, 42.5)*/
@(test)
calculate_grid_cell_finds_the_cell_under_a_point :: proc(t:^testing.T) {
	position := [3]f32{100, 50, 0}
	cells := [2]int{4, 3}
	cell_size := [2]f32{10, 5}

	expect_cell :: proc(t:^testing.T, point:[2]f32, cell:[2]int, inside:bool, pivot := [2]f32{0.5, 0.5}, location := #caller_location) {
		got, got_inside := calculate_grid_cell({100, 50, 0}, {4, 3}, {10, 5}, point, pivot)
		testing.expectf(t, got == cell && got_inside == inside, "%v: got %v %v, want %v %v", point, got, got_inside, cell, inside, loc = location)
	}
	expect_cell(t, {80, 42.5}, {0, 0}, true)   // the bottom-left corner is in the first cell
	expect_cell(t, {119.9, 57.4}, {3, 2}, true) // just inside the top right
	expect_cell(t, {120, 50}, {4, 1}, false)    // the right edge is outside
	expect_cell(t, {100, 57.5}, {2, 3}, false)  // and the top edge
	expect_cell(t, {90, 47.5}, {1, 1}, true)    // a point on a corner of four cells is the one above and to the right
	expect_cell(t, {79, 42}, {-1, -1}, false)   // just below and left: -1, not the 0 a plain conversion gives
	expect_cell(t, {101, 51}, {0, 0}, true, pivot = {0, 0}) // the pivot moves the grid as it moves render_grid_2d's

	_, inside := calculate_grid_cell(position, cells, {0, 5}, {100, 50})
	testing.expect(t, inside == false, "a zero cell width is never inside")
}

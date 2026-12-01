#+build windows

package ui

/*
	Grid
	====
	The arithmetic for fitting items into an area, and for finding where item `index` goes once they are fitted. Ported from
	main's matchbox/layout.odin, where it lived in the matchbox package; it is here because its rectangles are this package's
	(min bottom left, max top right, +Y up), and the grid is only ever drawn with the widgets.

	Neither draws anything. Each cell comes back as a Rectangle, which is what button, draw_rect and the other widgets already
	take.
*/

/*
	A grid worked out by create_grid. `origin` is the top left corner of the first cell, and the rows run down from it, so
	they go towards smaller y.
*/
Grid :: struct {
	origin:  [2]f32, // top left corner of the first cell
	item:    [2]f32, // the size that actually fits, not the size asked for
	spacing: f32,    // the gap between cells, across and down
	columns: int,    // how many across; 0 when there are no items
	rows:    int,    // how many down; 0 when there are no items
}

/*
	Works out how to fit `count` items of about `target` size into `area`.

	`target` is a wish, not an instruction. The number of columns is however many fit at that width, and then the item size is
	stretched or squeezed so those columns fill the area exactly: no ragged margin on the right, and no items hanging off the
	edge on a narrower window than the one the numbers were picked on.

	The target's aspect ratio is kept, so cards stay card shaped as they resize.

	**The item size does not depend on `count`.** It is worked out from how many columns the area holds, whether or not there
	are enough items to fill one. Three items where twelve would fit are drawn at their proper size with space to the right,
	rather than three enormous ones. A filtered list looks like that most of the time, and its count changes as somebody types.

	Rows are however many the items need. Nothing limits them to the area's height: a grid taller than its area is the normal
	case for something that scrolls, and Scroll_View is what confines it.
*/
create_grid :: proc(area: Rectangle, target: [2]f32, count: int, spacing: f32 = 0) -> Grid {
	origin := get_rectangle_top_left(area)
	area_size := calculate_rectangle_size(area)

	if count <= 0 || target.x <= 0 || target.y <= 0 || area_size.x <= 0 {
		return Grid{origin = origin, item = target, spacing = spacing}
	}

	// How many whole items of the wished-for width fit, counting the gaps between them but not after the last one. At least
	// one, or an area narrower than a single item would come back as a grid of nothing.
	fit := max(1, int((area_size.x + spacing) / (target.x + spacing)))

	// Stretch to fill: the leftover that would have been a ragged right margin is shared out across the columns the area holds.
	// Shared across `fit` and not across `columns`, so that too few items to fill a row leaves a gap on the right instead of
	// inflating each of them to cover it.
	item_width := (area_size.x - spacing * f32(fit - 1)) / f32(fit)
	item_height := target.y * (item_width / target.x) // keep the shape

	// Only as many columns as there are items to put in them, so `rows` and calculate_grid_cell agree about the shape of a
	// short grid.
	columns := clamp(fit, 1, count)
	rows := (count + columns - 1) / columns

	return Grid{
		origin  = origin,
		item    = {item_width, item_height},
		spacing = spacing,
		columns = columns,
		rows    = rows,
	}
}

/*
	The rectangle of item `index`, filling left to right and then down.

	The result is a Rectangle like every other in this package, so it goes straight to button or draw_rect. Its top edge sits
	where the row starts, and each row below is lower on the screen, which is why the y term is subtracted: +Y is up here, and a
	grid written downwards would otherwise come out upside down.
*/
calculate_grid_cell :: proc(grid: Grid, index: int) -> Rectangle {
	columns := max(1, grid.columns)
	column := index % columns
	row := index / columns

	top_left := [2]f32{
		grid.origin.x + f32(column) * (grid.item.x + grid.spacing),
		grid.origin.y - f32(row) * (grid.item.y + grid.spacing),
	}
	return create_rectangle(top_left, grid.item)
}

/*
	How tall the whole grid is, measured in units. A scroll extent is measured against this, and so is a panel sized to what it
	holds.
*/
calculate_grid_height :: proc(grid: Grid) -> f32 {
	if grid.rows <= 0 do return 0
	return f32(grid.rows) * grid.item.y + f32(grid.rows - 1) * grid.spacing
}

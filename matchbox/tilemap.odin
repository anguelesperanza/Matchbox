package matchbox

/*
	Tilemap
	=======
	A grid of tiles cut from one tileset texture, drawn a tile a quad, only the tiles the camera can see.

		tiles := mb.load_texture("dungeon.png", .POINT)               // 16x16 tiles: a .meta's columns and rows, or say so below
		level := mb.create_tilemap(tiles, 40, 30, tile_source_size = {16, 16})
		defer mb.destroy(&level)
		mb.set_tile(&level, {3, 2}, 7)                                 // column 3, row 2: tileset tile 7
		mb.render_tilemap(level)                                       // between camera_start and camera_end

	**Row 0 is the top row** and `position` is the map's top left corner, the way a level is written as lines of text, a
	Tiled file is stored and an image is laid out; the world's +Y is up, so row 1 is one tile below row 0. A tile index
	counts through the tileset the way a sheet's frames do: left to right along the top row, then down. **An index below 0
	is an empty cell**, and a new map is all empty (-1). Out of the tileset's range draws nothing too, rather than stopping,
	so a map being edited never brings the program down.

	Each visible tile is one queued item, the same as a sprite. The tileset is the game's: destroy_tilemap frees the cells,
	not the texture, because one tileset is usually shared by several maps (a level's floor and its walls)
*/

import "core:math"
import "core:math/linalg"

Tilemap :: struct {
	tileset:Texture,
	tiles:[]i32, // columns * rows, row 0 (the top) first. Below 0 is empty. Read with get_tile, write with set_tile
	columns:i32,
	rows:i32,
	position:[3]f32, // the top left corner of the map in world units; z is its layer, as a sprite's
	tile_size:[2]f32, // one cell's width and height in world units
	tile_source_size:[2]i32, // one tile's width and height in the tileset's pixels
	tint:[4]f32,
}

/*
	An empty map `columns` by `rows`. `tile_source_size` is a tile's size in the tileset's pixels; zero takes the size of
	one of the texture's frames, so a tileset with a .meta giving its columns and rows needs nothing here. `destroy(&level)`
	frees the cells
*/
create_tilemap :: proc(tileset:Texture, columns, rows:i32, tile_size:[2]f32 = {1, 1}, position:[3]f32 = {}, tile_source_size:[2]i32 = {}, allocator := context.allocator) -> (tilemap:Tilemap) {
	ensure(columns > 0 && rows > 0, "A tilemap needs columns and rows")
	ensure(tile_size.x > 0 && tile_size.y > 0, "A tilemap's tile_size must be above zero")
	ensure(tileset.width > 0, "create_tilemap needs a tileset texture")
	source_size := tile_source_size
	if source_size.x <= 0 || source_size.y <= 0 {
		frame := calculate_texture_frame_rectangle(tileset, 0)
		source_size = {i32(frame[2]), i32(frame[3])}
	}
	ensure(source_size.x > 0 && source_size.y > 0 && source_size.x <= tileset.width && source_size.y <= tileset.height, "A tile must fit in the tileset")

	tilemap = {
		tileset = tileset,
		tiles = make([]i32, int(columns) * int(rows), allocator),
		columns = columns,
		rows = rows,
		position = position,
		tile_size = tile_size,
		tile_source_size = source_size,
		tint = {1, 1, 1, 1},
	}
	for &tile in tilemap.tiles do tile = -1
	return
}

/*Frees the cells. Not the tileset, which may be another map's too*/
destroy_tilemap :: proc(tilemap:^Tilemap) {
	delete(tilemap.tiles)
	tilemap^ = {}
}

/*The tile at `cell` (column, row from the top left), or -1, empty, off the map*/
get_tile :: proc(tilemap:Tilemap, cell:[2]i32) -> i32 {
	if cell.x < 0 || cell.y < 0 || cell.x >= tilemap.columns || cell.y >= tilemap.rows do return -1
	return tilemap.tiles[int(cell.y) * int(tilemap.columns) + int(cell.x)]
}

/*Puts `tile` at `cell`; -1 empties it. Off the map does nothing, so a brush dragged past the edge paints what it can*/
set_tile :: proc(tilemap:^Tilemap, cell:[2]i32, tile:i32) {
	if cell.x < 0 || cell.y < 0 || cell.x >= tilemap.columns || cell.y >= tilemap.rows do return
	tilemap.tiles[int(cell.y) * int(tilemap.columns) + int(cell.x)] = tile
}

/*Which cell a world point is in, for the mouse or a collision. `inside` is false off the map, with the cell it would be*/
calculate_tilemap_cell :: proc(tilemap:Tilemap, point:[2]f32) -> (cell:[2]i32, inside:bool) {
	cell = {
		i32(math.floor((point.x - tilemap.position.x) / tilemap.tile_size.x)),
		i32(math.floor((tilemap.position.y - point.y) / tilemap.tile_size.y)),
	}
	inside = cell.x >= 0 && cell.y >= 0 && cell.x < tilemap.columns && cell.y < tilemap.rows
	return
}

/*
	Queues the map's tiles to be drawn at camera_end, as render_sprite queues a sprite. Under an orthographic camera only the
	cells it can see are visited, so a large map costs what is on screen; a perspective camera's view is not a rectangle,
	and it gets every tile. On whole screen pixels when the camera snaps, with neighbours sharing each edge, so no seam
	opens between tiles
*/
render_tilemap :: proc(tilemap:Tilemap, mode:Sprite_Mode = .CUTOUT) {
	ensure(tilemap.tileset.width > 0, "render_tilemap needs a tilemap from create_tilemap")
	low, high := [2]i32{0, 0}, [2]i32{tilemap.columns, tilemap.rows}
	// Shadow casting keeps every tile, as is_quad_outside_view does: one off screen can still throw a shadow onto it
	if mbi.view_culling.enabled && !mbi.lighting.casting {
		low, high = calculate_tilemap_visible_cells(tilemap, mbi.view, mbi.view_culling.half_size)
	}

	// The tileset's .meta spacing and margin: the first tile starts `margin` in, and each next one `spacing` past the last
	spacing, margin := tilemap.tileset.spacing, tilemap.tileset.margin
	tileset_columns := (tilemap.tileset.width - 2 * margin + spacing) / (tilemap.tile_source_size.x + spacing)
	tile_count := tileset_columns * ((tilemap.tileset.height - 2 * margin + spacing) / (tilemap.tile_source_size.y + spacing))
	texture_size := [2]f32{f32(tilemap.tileset.width), f32(tilemap.tileset.height)}
	source_size := [2]f32{f32(tilemap.tile_source_size.x), f32(tilemap.tile_source_size.y)}
	blend, alpha_cutoff := calculate_sprite_blend(mode)

	for row in low.y ..< high.y {
		// Worked out from the map's corner for each edge, not by adding a tile at a time, so two neighbours compute their
		// shared edge the same way and no hairline opens between them
		top := tilemap.position.y - f32(row) * tilemap.tile_size.y
		bottom := tilemap.position.y - f32(row + 1) * tilemap.tile_size.y
		if mbi.pixel_scale > 0 {
			top = calculate_snapped_to_pixel(top, mbi.pixel_scale)
			bottom = calculate_snapped_to_pixel(bottom, mbi.pixel_scale)
		}
		for column in low.x ..< high.x {
			tile := tilemap.tiles[int(row) * int(tilemap.columns) + int(column)]
			if tile < 0 || tile >= tile_count do continue
			left := tilemap.position.x + f32(column) * tilemap.tile_size.x
			right := tilemap.position.x + f32(column + 1) * tilemap.tile_size.x
			if mbi.pixel_scale > 0 {
				left = calculate_snapped_to_pixel(left, mbi.pixel_scale)
				right = calculate_snapped_to_pixel(right, mbi.pixel_scale)
			}
			if right <= left || top <= bottom do continue

			corner := [2]f32{f32(tile % tileset_columns), f32(tile / tileset_columns)} * (source_size + f32(spacing)) + f32(margin)
			uv := [4]f32{corner.x / texture_size.x, corner.y / texture_size.y, (corner.x + source_size.x) / texture_size.x, (corner.y + source_size.y) / texture_size.y}
			centre := [3]f32{(left + right) * 0.5, (top + bottom) * 0.5, tilemap.position.z}
			model := calculate_model_matrix(centre, linalg.QUATERNIONF32_IDENTITY, {right - left, top - bottom, 1})
			queue_render(mbi.sprite_mesh, model, tilemap.tint, blend, .NONE, tilemap.tileset, uv, alpha_cutoff)
		}
	}
}

/*
	The cells an orthographic view can see, columns and rows from `low` up to (not including) `high`. The view's rectangle,
	`half_size` either side of its centre, is followed along the view's depth to the map's plane, so a camera turned about
	its axis or looking at the map from an angle still gets the cells it sees (their bounding box). A view looking along the
	plane sees no rectangle of it: every cell
*/
@(private)
calculate_tilemap_visible_cells :: proc(tilemap:Tilemap, view:matrix[4, 4]f32, half_size:[2]f32) -> (low, high:[2]i32) {
	everything_low, everything_high := [2]i32{0, 0}, [2]i32{tilemap.columns, tilemap.rows}
	world := linalg.inverse(view)
	origin := world[3].xyz
	along_x, along_y, along_depth := world[0].xyz, world[1].xyz, world[2].xyz
	if abs(along_depth.z) < 1e-6 do return everything_low, everything_high

	lowest := [2]f32{max(f32), max(f32)}
	highest := [2]f32{min(f32), min(f32)}
	for corner in ([4][2]f32{{-1, -1}, {1, -1}, {-1, 1}, {1, 1}}) {
		point := origin + along_x * corner.x * half_size.x + along_y * corner.y * half_size.y
		point += along_depth * ((tilemap.position.z - point.z) / along_depth.z) // slid along the view's depth onto the map
		lowest = linalg.min(lowest, point.xy)
		highest = linalg.max(highest, point.xy)
	}

	// A cell's column runs right from the corner and its row down, so the view's top edge gives the first row
	low = {
		i32(math.floor((lowest.x - tilemap.position.x) / tilemap.tile_size.x)),
		i32(math.floor((tilemap.position.y - highest.y) / tilemap.tile_size.y)),
	}
	high = {
		i32(math.floor((highest.x - tilemap.position.x) / tilemap.tile_size.x)) + 1,
		i32(math.floor((tilemap.position.y - lowest.y) / tilemap.tile_size.y)) + 1,
	}
	low = linalg.clamp(low, everything_low, everything_high)
	high = linalg.clamp(high, low, everything_high)
	return
}

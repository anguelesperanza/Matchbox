package matchbox

/*
	Texture meta
	============
	Reads the small text file that can sit next to an image: `name.meta`.
	Shared by all targets: it only parses text.

	Example (meme_cat.meta):

		# lines starting with # are comments
		ppu     = 100   # image pixels per world unit
		columns = 2     # frames across
		rows    = 2     # frames down
		frames  = 4     # optional: how many of the columns * rows cells are used
		spacing = 1     # optional: pixels between neighbouring frames
		margin  = 2     # optional: pixels between the frames and the image's edges, on all four sides

	Spacing and margin are in this image's own pixels, so a target's smaller copy with them (written by hand: sheetpack
	packs frames edge to edge and writes neither) gives its own. The image must then be exactly
	2 * margin + columns * frame width + (columns - 1) * spacing wide, and the same down, or it does not load.

	A target's smaller copy of a sheet (sheetpack's -3ds and -vita) also says what the
	full-size sheet's ppu is:

		ppu        = 64
		source_ppu = 256   # optional: the full-size art's ppu

	A clip's offset is written in the pixels of the art the game was made with, so on the
	3DS's quarter-size sheet it has to shrink by 64 / 256 to land in the same place. Without
	`source_ppu` the offset is taken to be in this sheet's own pixels, as it always was.

	A missing file means: ppu 1, one frame. An image with no file that is then
	animated gets a guessed grid instead (calculate_guessed_texture_meta below).
*/

import "core:strings"
import "core:strconv"

Texture_Meta :: struct {
	pixels_per_unit:f32,
	columns:i32,
	rows:i32,
	frame_count:i32,
	source_pixels_per_unit:f32, // the full-size sheet's ppu, for a target's smaller copy; 0 when the file has none
	spacing:i32, // pixels between neighbouring frames, across and down
	margin:i32, // pixels between the outer frames and the image's edges, on every side
}

/*What a texture with no .meta file gets*/
get_default_texture_meta :: proc() -> Texture_Meta {
	return Texture_Meta{pixels_per_unit = 1, columns = 1, rows = 1, frame_count = 1}
}

/*Parses the text of a .meta file. On a problem `error` says what and `line` says where (1 = first line)*/
parse_texture_meta :: proc(text:string) -> (meta:Texture_Meta, error:string, line:int) {
	meta = get_default_texture_meta()
	frames_given := false

	rest := text
	for raw_line in strings.split_lines_iterator(&rest) {
		line += 1

		// Cut off a comment, then the spaces around what is left
		content := raw_line
		if hash := strings.index_byte(content, '#'); hash >= 0 {
			content = content[:hash]
		}
		content = strings.trim_space(content)
		if len(content) == 0 {
			continue
		}

		equals := strings.index_byte(content, '=')
		if equals < 0 {
			return meta, "expected `name = value`", line
		}
		key := strings.trim_space(content[:equals])
		value := strings.trim_space(content[equals + 1:])

		switch key {
		case "ppu":
			number, ok := strconv.parse_f32(value)
			if ok == false || number <= 0 {
				return meta, "ppu must be a number above 0", line
			}
			meta.pixels_per_unit = number

		case "source_ppu":
			number, ok := strconv.parse_f32(value)
			if ok == false || number <= 0 {
				return meta, "source_ppu must be a number above 0", line
			}
			meta.source_pixels_per_unit = number

		case "columns":
			number, ok := strconv.parse_int(value, 10)
			if ok == false || number < 1 {
				return meta, "columns must be a whole number of 1 or more", line
			}
			meta.columns = i32(number)

		case "rows":
			number, ok := strconv.parse_int(value, 10)
			if ok == false || number < 1 {
				return meta, "rows must be a whole number of 1 or more", line
			}
			meta.rows = i32(number)

		case "frames":
			number, ok := strconv.parse_int(value, 10)
			if ok == false || number < 1 {
				return meta, "frames must be a whole number of 1 or more", line
			}
			meta.frame_count = i32(number)
			frames_given = true

		case "spacing":
			number, ok := strconv.parse_int(value, 10)
			if ok == false || number < 0 {
				return meta, "spacing must be a whole number of 0 or more", line
			}
			meta.spacing = i32(number)

		case "margin":
			number, ok := strconv.parse_int(value, 10)
			if ok == false || number < 0 {
				return meta, "margin must be a whole number of 0 or more", line
			}
			meta.margin = i32(number)

		case:
			return meta, "unknown name (expected ppu, source_ppu, columns, rows, frames, spacing or margin)", line
		}
	}

	// Without `frames`, every cell of the grid is a frame
	if frames_given == false {
		meta.frame_count = meta.columns * meta.rows
	}
	if meta.frame_count > meta.columns * meta.rows {
		return meta, "frames is more than columns * rows", 0
	}

	line = 0
	return
}

/*Puts a .meta file's values on a texture: one place, so a field added to Texture_Meta reaches every target's loader*/
@(private)
set_texture_meta :: proc(texture:^Texture, meta:Texture_Meta) {
	texture.pixels_per_unit = meta.pixels_per_unit
	texture.source_pixels_per_unit = meta.source_pixels_per_unit
	texture.columns = meta.columns
	texture.rows = meta.rows
	texture.frame_count = meta.frame_count
	texture.spacing = meta.spacing
	texture.margin = meta.margin
}

/*Whether an image of `width` x `height` splits into the meta's grid of equal frames, with its spacing and margin, and no pixel over*/
@(private)
is_texture_meta_fitting :: proc(meta:Texture_Meta, width, height:i32) -> bool {
	frames_width := width - 2 * meta.margin - (meta.columns - 1) * meta.spacing
	frames_height := height - 2 * meta.margin - (meta.rows - 1) * meta.spacing
	return frames_width >= meta.columns && frames_height >= meta.rows && frames_width % meta.columns == 0 && frames_height % meta.rows == 0
}

/*
	A best guess at how a sheet with no .meta file is laid out, from its pixels
	(RGBA, 8 bits a channel, `width * 4` bytes a row). A .meta file always wins
	over this; it is what an image gets when it is animated without one.

	Two guesses, in order:

	1. Transparent gaps. Frames that do not touch their cell's edge leave fully
	   transparent pixel columns and rows between them. The finest even grid
	   whose every cell edge lands on such a gap, with something drawn in every
	   column and row of cells, is taken. This is what sheetpack's sheets look
	   like, and it reads shia.png as the 13 x 13 its .meta says.
	2. A strip of square frames. Art that runs edge to edge leaves no gaps, so an
	   image a whole number of times wider than it is tall is read as one row of
	   square frames (or one column, the other way round).

	Without either, one frame. Trailing empty cells (a last row half filled) are
	not counted as frames. `ppu` stays 1, as for any image with no .meta: a ppu of
	the frame height (what sheetpack writes) left a guessed sheet not drawing, and
	the game can set `pixels_per_unit` on the sprite for the size it wants.

	Not used on images that are only drawn, never animated: a wrong guess there
	would crop a plain picture -- a background with gaps in it -- to its first cell.
*/
@(private)
calculate_guessed_texture_meta :: proc(pixels:[]u8, width, height:i32) -> Texture_Meta {
	meta := get_default_texture_meta()
	if width <= 0 || height <= 0 || len(pixels) < int(width * height * 4) {
		return meta
	}

	// Which pixel columns and rows have anything in them (alpha above 0)
	column_used := make([]bool, width, context.temp_allocator)
	row_used := make([]bool, height, context.temp_allocator)
	for y in 0..<height {
		for x in 0..<width {
			if pixels[(y * width + x) * 4 + 3] > 0 {
				column_used[x] = true
				row_used[y] = true
			}
		}
	}

	meta.columns = calculate_gap_divisions(column_used)
	meta.rows = calculate_gap_divisions(row_used)

	if meta.columns == 1 && meta.rows == 1 {
		if width > height && width % height == 0 {
			meta.columns = width / height
		} else if height > width && height % width == 0 {
			meta.rows = height / width
		}
	}

	// Count frames up to the last cell with something in it
	cell_width := width / meta.columns
	cell_height := height / meta.rows
	meta.frame_count = 1
	for cell in 0..<meta.columns * meta.rows {
		left := (cell % meta.columns) * cell_width
		top := (cell / meta.columns) * cell_height
		if is_cell_drawn(pixels, width, left, top, cell_width, cell_height) {
			meta.frame_count = cell + 1
		}
	}
	return meta
}

// How many equal pieces the line splits into along transparent gaps: the most
// pieces such that no drawn run crosses a piece's edge and every piece has
// something in it. 1 when there is no such split.
@(private="file")
calculate_gap_divisions :: proc(used:[]bool) -> i32 {
	length := len(used)
	best := 1
	for count in 2..=length {
		if length % count != 0 do continue
		size := length / count

		fits := true
		for piece in 0..<count {
			// The edge before this piece: a drawn pixel on both sides means art crosses it
			edge := piece * size
			if piece > 0 && used[edge - 1] && used[edge] {
				fits = false
				break
			}
			drawn := false
			for i in edge..<edge + size {
				if used[i] {
					drawn = true
					break
				}
			}
			if drawn == false {
				fits = false
				break
			}
		}
		if fits do best = count
	}
	return i32(best)
}

@(private="file")
is_cell_drawn :: proc(pixels:[]u8, width, left, top, cell_width, cell_height:i32) -> bool {
	for y in top..<top + cell_height {
		for x in left..<left + cell_width {
			if pixels[(y * width + x) * 4 + 3] > 0 do return true
		}
	}
	return false
}

package matchbox

/*
	Widgets
	=======
	  button / Button_Style   draws, hovers, answers a click, and can be disabled
	  toggle                  a box ticked or not, with its label
	  Text_Field              somewhere to type, with its label above it        (text_field.odin)
	  Number_Field            a number dragged sideways, or clicked and typed   (number_field.odin)
	  Scroll_View             a panel whose contents can be taller than it is   (scroll_view.odin)
	  Dropdown                pick one of a list, at a box or at a point        (dropdown.odin)
	  Modal                   a full-screen dim with something centred on top   (modal.odin)
	  Status_Line             a short message with a severity colour            (status_line.odin)

	Three of these come in two halves (Scroll_View, Dropdown and Modal) for one reason. Drawing is immediate, so what opens
	out over the screen has to be drawn last; but every widget tests the pointer for itself, so the same widget has to take
	the pointer first.

	A widget takes a `Rectangle` for where it is, and its colours come from its style struct, the way a game hands
	create_animator its blend: a defaulted parameter, so a tool changes one field and leaves the rest.
*/


Text_Align :: enum {
	CENTER,
	LEFT,
}

UI_Defaults :: struct {
	disabled_dim: f32, // what a disabled widget's colours are multiplied by
	status_fade:  f32, // seconds a timed status message spends fading out

	text_field_padding: f32, // box edge to text
	text_field_caret:   f32, // caret width
	text_field_ring:    f32, // focus ring thickness
	text_field_gap:     f32, // between the label's line and the box
	text_field_blink:   f32, // seconds for a full off-on cycle of the caret

	scroll_bar_width:  f32,
	scroll_thumb_min:  f32, // shortest the thumb gets, so it can still be taken hold of
	scroll_inset:      f32, // bar to panel edge
	scroll_wheel_step: f32, // units per notch

	dropdown_padding: f32, // box edge to label
	dropdown_row_gap: f32, // hairline between options
}

UI_DEFAULTS :: UI_Defaults {
	disabled_dim = 0.45,
	status_fade  = 0.5,

	text_field_padding = 8,
	text_field_caret   = 2,
	text_field_ring    = 2,
	text_field_gap     = 4,
	text_field_blink   = 1.06,

	scroll_bar_width  = 8,
	scroll_thumb_min  = 24,
	scroll_inset      = 2,
	scroll_wheel_step = 48,

	dropdown_padding = 8,
	dropdown_row_gap = 1,
}

@(private)
calculate_dimmed :: proc(color: [4]f32, amount: f32) -> [4]f32 {
	dim := amount if amount > 0 else UI_DEFAULTS.disabled_dim
	return {color.r * dim, color.g * dim, color.b * dim, color.a}
}

// ---- button ---------------------------------------------------------------------

Button_Style :: struct {
	fill:       [4]f32,
	hover:      [4]f32, // replaces the fill while the pointer is over it
	text_color: [4]f32,
	align:      Text_Align,
	padding:    f32, // from the left edge, when aligned LEFT

	// There and not pressable: dimmed, never highlighted, never true. In the style because whether a button can be
	// pressed changes per frame
	disabled:     bool,
	disabled_dim: f32,
}

BUTTON_STYLE :: Button_Style {
	fill         = {0.24, 0.25, 0.30, 1},
	hover        = {0.35, 0.35, 0.42, 1},
	text_color   = {1, 1, 1, 1},
	align        = .CENTER,
	padding      = 10,
	disabled_dim = UI_DEFAULTS.disabled_dim,
}

/*
	A button that draws itself and answers in one call: true on the frame it is clicked. Not hovered, and not pressed, when
	something above has claimed the pointer: a button under an open dropdown neither lights up nor answers
*/
button :: proc(rectangle: Rectangle, text: string, style := BUTTON_STYLE, font: ^Font = nil) -> bool {
	font := font if font != nil else get_default_ui_font()

	hovered := !style.disabled && is_pointer_over_rectangle(rectangle) && !is_pointer_claimed()

	fill := style.fill
	label := style.text_color
	switch {
	case style.disabled:
		fill = calculate_dimmed(fill, style.disabled_dim)
		label = calculate_dimmed(label, style.disabled_dim)
	case hovered:
		fill = style.hover
	}

	render_ui_rectangle(rectangle, fill)

	if len(text) > 0 {
		measured := calculate_text_size(font^, text)
		x: f32
		switch style.align {
		case .CENTER:
			x = rectangle.min.x + (calculate_rectangle_size(rectangle).x - measured.x) * 0.5
		case .LEFT:
			x = rectangle.min.x + style.padding
		}
		render_ui_text(font, text, {x, calculate_baseline_centred(font, rectangle)}, label)
	}

	return hovered && is_pointer_pressed(.LEFT)
}

/*
	A style with `disabled` set the way the caller says:

		if ui.button(rectangle, "Save", ui.calculate_button_enabled_if(name != "")) { ... }
*/
calculate_button_enabled_if :: proc(enabled: bool, style := BUTTON_STYLE) -> Button_Style {
	style := style
	style.disabled = !enabled
	return style
}

// ---- toggle ---------------------------------------------------------------------

Toggle_Style :: struct {
	box:        [4]f32,
	box_hover:  [4]f32,
	tick:       [4]f32,
	text_color: [4]f32,

	disabled:     bool,
	disabled_dim: f32,
}

TOGGLE_STYLE :: Toggle_Style {
	box          = {0.16, 0.16, 0.20, 1},
	box_hover    = {0.22, 0.22, 0.28, 1},
	tick         = {0.55, 0.72, 1.00, 1},
	text_color   = {0.92, 0.92, 0.95, 1},
	disabled_dim = 0.45,
}

/*
	A box ticked or not, with its label beside it. True on the frame it is clicked, `value` already flipped. The square is as
	tall as `rectangle`, at its left, and **the whole rectangle is the click target**, label included
*/
toggle :: proc(rectangle: Rectangle, value: ^bool, label: string = "", style := TOGGLE_STYLE, font: ^Font = nil) -> (changed: bool) {
	hot := !style.disabled && is_pointer_over_rectangle(rectangle) && !is_pointer_claimed()

	if hot && is_pointer_pressed(.LEFT) {
		value^ = !value^
		changed = true
	}

	font := font if font != nil else get_default_ui_font()
	side := calculate_rectangle_size(rectangle).y
	dim := style.disabled_dim if style.disabled_dim > 0 else TOGGLE_STYLE.disabled_dim

	box_color := style.box_hover if hot else style.box
	tick_color := style.tick
	text_color := style.text_color
	if style.disabled {
		box_color = calculate_dimmed(box_color, dim)
		tick_color = calculate_dimmed(tick_color, dim)
		text_color = calculate_dimmed(text_color, dim)
	}

	box := Rectangle{min = rectangle.min, max = rectangle.min + {side, side}}
	render_ui_rectangle(box, box_color)
	if value^ {
		inset := side * 0.25
		render_ui_rectangle({min = box.min + inset, max = box.max - inset}, tick_color)
	}
	if len(label) > 0 {
		render_ui_text(font, label, {rectangle.min.x + side + 10, calculate_baseline_centred(font, box)}, text_color)
	}
	return
}

MODAL_DIM :: [4]f32{0, 0, 0, 0.6}

/*
	Something put up over a screen, in two halves like Dropdown:

		ui.modal_start(&dialog)   // early: takes the pointer
		... the whole screen ...
		if box, open := ui.modal_overlay(&dialog, {480, 320}); open { ... }
*/
Modal :: struct {
	open:      bool,
	opened_on: u64, // the frame it opened, whose click belongs to what opened it
}

open_modal :: proc(modal: ^Modal) {
	modal.open = true
	modal.opened_on = mbi.ui.frame
}

close_modal :: proc(modal: ^Modal) {
	modal.open = false
}

is_modal_open :: proc(modal: ^Modal) -> bool {
	return modal.open
}

/*Takes the pointer for the frame while the modal is up. Call early*/
modal_start :: proc(modal: ^Modal) -> bool {
	if modal.open do claim_pointer()
	return modal.open
}

/*
	Draws the dim and hands back a centred box for the content. Call late.

	The pointer is given back here so buttons in the box answer normally, except on the frame it opened, where the press that
	opened it belongs to whatever was clicked, and is held so it reaches nothing
*/
modal_overlay :: proc(modal: ^Modal, size: [2]f32, dim := MODAL_DIM) -> (content: Rectangle, open: bool) {
	if !modal.open do return {}, false

	screen := get_screen_rectangle()
	render_ui_rectangle(screen, dim)

	if modal.opened_on == mbi.ui.frame {
		claim_pointer()
	} else {
		release_pointer()
	}
	return create_rectangle_centred(calculate_rectangle_centre(screen), size), true
}

/*Whether the click landed on the dim rather than the content. After whatever went inside, so a button in the content gets the click first*/
is_modal_dismissed :: proc(content: Rectangle) -> bool {
	return is_pointer_pressed(.LEFT) && !is_pointer_over_rectangle(content) && !is_pointer_claimed()
}

Status_Level :: enum {
	INFO, // what is happening
	GOOD, // it worked
	WARN, // it worked, but
	BAD, // it did not work
}

STATUS_COLOR :: [Status_Level][4]f32 {
	.INFO = {0.80, 0.82, 0.88, 1},
	.GOOD = {0.55, 0.80, 0.55, 1},
	.WARN = {0.90, 0.75, 0.40, 1},
	.BAD  = {0.90, 0.45, 0.45, 1},
}

// The longest message kept: it sizes an array, so a constant
STATUS_MAX_BYTES :: 160

/*
	A short message with a severity. **The text is copied in**: it is nearly always a `fmt.tprintf`, and keeping the pointer
	would show freed memory by the next frame
*/
Status_Line :: struct {
	buffer:  [STATUS_MAX_BYTES]u8,
	length:  int,
	level:   Status_Level,
	set_at:  f64,
	seconds: f32, // 0 stays until replaced
}

/*Puts a message on the line, cut at a character boundary if it is too long*/
set_status :: proc(status: ^Status_Line, text: string, level: Status_Level = .INFO, seconds: f32 = 0) {
	cut := min(len(text), STATUS_MAX_BYTES)
	for cut > 0 && cut < len(text) && text[cut] & 0xc0 == 0x80 do cut -= 1

	copy(status.buffer[:], text[:cut])
	status.length = cut
	status.level = level
	status.set_at = mbi.ui.time
	status.seconds = seconds
}

clear_status :: proc(status: ^Status_Line) {
	status.length = 0
}

get_status_text :: proc(status: ^Status_Line) -> string {
	return string(status.buffer[:status.length])
}

/*How visible the line is, 0 to 1: a timed message spends its last half second fading, so it expires rather than vanishing like a glitch*/
calculate_status_alpha :: proc(status: ^Status_Line) -> f32 {
	if status.length == 0 do return 0
	if status.seconds <= 0 do return 1

	left := status.seconds - f32(mbi.ui.time - status.set_at)
	if left <= 0 do return 0
	if left >= UI_DEFAULTS.status_fade do return 1
	return left / UI_DEFAULTS.status_fade
}

/*Draws the line from a top-left, and returns the room it took. Nothing when empty or faded*/
render_status :: proc(status: ^Status_Line, top_left: [2]f32, font: ^Font = nil) -> [2]f32 {
	alpha := calculate_status_alpha(status)
	if alpha <= 0 do return {}

	font := font if font != nil else get_default_ui_font()
	colors := STATUS_COLOR
	color := colors[status.level]
	color.a *= alpha

	text := get_status_text(status)
	render_ui_text(font, text, {top_left.x, top_left.y - calculate_font_ascent(font^)}, color)
	return calculate_text_size(font^, text)
}

SCROLLBAR_TRACK :: [4]f32{1, 1, 1, 0.06}
SCROLLBAR_THUMB :: [4]f32{1, 1, 1, 0.28}
SCROLLBAR_HOVER :: [4]f32{1, 1, 1, 0.45}

/*
	A panel whose contents can be taller than it is. The offset is in units, not an index, so nothing has to know how many
	items fit: they are laid out at their natural positions and the ones outside are clipped.

		origin := ui.scroll_start(&view, panel, f32(len(items)) * ROW)
		defer ui.scroll_end(&view)

	Content is laid out downwards from `origin`, so the first row's top edge is at origin.y and the next is ROW below it.
	The offset grows as the content goes up past the top edge: scrolled to the bottom it is `content - panel height`
*/
Scroll_View :: struct {
	offset: f32, // how far the content is pulled up; clamped by the next scroll_start

	area:    Rectangle,
	content: f32,

	// Where inside the thumb the drag took hold, so it does not jump
	dragging: bool,
	grab:     f32,
}

/*Starts the panel: takes the wheel and the thumb, clamps, clips to `area`, and returns the top-left to lay content out from*/
scroll_start :: proc(view: ^Scroll_View, area: Rectangle, content_height: f32) -> [2]f32 {
	view.area = area
	view.content = max(content_height, 0)

	max_offset := get_scroll_max(view)

	if max_offset > 0 && is_pointer_over_rectangle(area) && !is_pointer_claimed() {
		view.offset -= get_pointer_wheel().y * UI_DEFAULTS.scroll_wheel_step
	}

	update_scroll_drag(view, max_offset)
	view.offset = clamp(view.offset, 0, max_offset)

	clip_start(area.min, area.max)
	return {area.min.x, area.max.y + view.offset}
}

/*Ends the panel and draws the bar, after the clip is lifted so the bar is not cut in half by it*/
scroll_end :: proc(view: ^Scroll_View) {
	clip_end()
	render_scrollbar(view)
}

get_scroll_max :: proc(view: ^Scroll_View) -> f32 {
	return max(0, view.content - calculate_rectangle_size(view.area).y)
}

/*Brings a band of content into view. `top` is how far below the content's top edge the band starts, and `height` how tall it is. Safe every frame*/
scroll_to :: proc(view: ^Scroll_View, top: f32, height: f32) {
	bottom := top + height
	panel_height := calculate_rectangle_size(view.area).y
	switch {
	case top < view.offset:
		view.offset = top
	case bottom > view.offset + panel_height:
		view.offset = bottom - panel_height
	}
}

@(private)
calculate_scrollbar_track :: proc(view: ^Scroll_View) -> Rectangle {
	area := view.area
	return {
		min = {area.max.x - UI_DEFAULTS.scroll_bar_width - UI_DEFAULTS.scroll_inset, area.min.y + UI_DEFAULTS.scroll_inset},
		max = {area.max.x - UI_DEFAULTS.scroll_inset, area.max.y - UI_DEFAULTS.scroll_inset},
	}
}

@(private)
calculate_scrollbar_thumb :: proc(view: ^Scroll_View) -> Rectangle {
	track := calculate_scrollbar_track(view)
	max_offset := get_scroll_max(view)
	if max_offset <= 0 do return track

	track_height := calculate_rectangle_size(track).y
	visible := clamp(calculate_rectangle_size(view.area).y / max(view.content, 1), 0, 1)
	height := max(track_height * visible, min(UI_DEFAULTS.scroll_thumb_min, track_height))
	travel := track_height - height

	// The thumb starts at the top of the track and moves down as the offset grows
	top := track.max.y - travel * (view.offset / max_offset)
	return {min = {track.min.x, top - height}, max = {track.max.x, top}}
}

@(private)
update_scroll_drag :: proc(view: ^Scroll_View, max_offset: f32) {
	if max_offset <= 0 || !is_pointer_held(.LEFT) {
		view.dragging = false
		return
	}

	thumb := calculate_scrollbar_thumb(view)
	if !view.dragging {
		if !is_pointer_pressed(.LEFT) || is_pointer_claimed() || !is_pointer_over_rectangle(thumb) do return
		view.dragging = true
		view.grab = thumb.max.y - get_pointer_position().y
	}

	track := calculate_scrollbar_track(view)
	travel := calculate_rectangle_size(track).y - calculate_rectangle_size(thumb).y
	if travel <= 0 do return

	top := get_pointer_position().y + view.grab
	view.offset = clamp((track.max.y - top) / travel, 0, 1) * max_offset
}

@(private)
render_scrollbar :: proc(view: ^Scroll_View) {
	if get_scroll_max(view) <= 0 do return

	render_ui_rectangle(calculate_scrollbar_track(view), SCROLLBAR_TRACK)
	thumb := calculate_scrollbar_thumb(view)
	color := SCROLLBAR_THUMB
	if view.dragging || (is_pointer_over_rectangle(thumb) && !is_pointer_claimed()) do color = SCROLLBAR_HOVER
	render_ui_rectangle(thumb, color)
}

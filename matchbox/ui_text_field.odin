package matchbox

import "core:math"
import "core:strings"
import "core:strconv"
import "core:unicode/utf8"


TEXT_FIELD_FILL :: [4]f32{0.12, 0.12, 0.15, 1}
TEXT_FIELD_PLACEHOLDER :: [4]f32{0.6, 0.6, 0.6, 1}
TEXT_FIELD_FOCUS_RING :: [4]f32{1, 1, 1, 1}
TEXT_FIELD_LABEL :: [4]f32{0.78, 0.80, 0.86, 1}

/*
	A single line of typed text, UTF-8 throughout. No selection, no dragging the caret, no scrolling when the text outruns
	the box: it exists for names and paths
*/
Text_Field :: struct {
	rectangle:   Rectangle,
	fill:        [4]f32, // TEXT_FIELD_FILL when left at zero
	text:        [dynamic]u8,
	placeholder: string, // shown, dimmed, while empty
	caret:       int, // byte offset, always on a character boundary
	focused:     bool,
	max_bytes:   int, // 0 for no limit

	// Drawn above the box. Not part of `rectangle`, so the hit test and the caret are untouched by it; place_text_field
	// leaves room for it
	label:       string,
	label_color: [4]f32,

	// When the caret last moved: it is drawn solid for half a second after, so it does not blink out mid-keystroke
	blink_from: f64,
}

destroy_text_field :: proc(field: ^Text_Field) {
	delete(field.text)
	field.text = nil
}

/*What has been typed. Points into the field*/
get_text_field_string :: proc(field: ^Text_Field) -> string {
	return string(field.text[:])
}

/*Replaces the contents, caret at the end*/
set_text_field_text :: proc(field: ^Text_Field, text: string) {
	clear(&field.text)
	append(&field.text, text)
	field.caret = len(field.text)
	field.blink_from = mbi.ui.time
}

/*
	Takes this frame's input when the field has focus. Clicking inside focuses it and clicking anywhere else drops focus, so
	several fields on one screen have one focus between them without knowing about each other.

	Turns typing on while focused and never off: the screen owning the fields calls end_text_input when it closes, so one
	field cannot switch input off in the same frame another switched it on
*/
update_text_field :: proc(field: ^Text_Field) {
	if is_pointer_pressed(.LEFT) && !is_pointer_claimed() {
		field.focused = is_pointer_over_rectangle(field.rectangle)
		if field.focused do field.blink_from = mbi.ui.time
		mbi.ui.keyboard_asked_again |= field.focused
	}

	if !field.focused do return
	start_text_input()
	mbi.ui.keyboard_wanted = true

	edited := false
	defer if edited do field.blink_from = mbi.ui.time

	if typed := get_text_input(); len(typed) > 0 {
		insert_text_field_text(field, typed)
		edited = true
	}

	if is_key_held(.CONTROL) && is_key_pressed(.V) {
		// A pasted newline would be invisible in a one-line box
		insert_text_field_text(field, strings.trim_space(get_clipboard_text(context.temp_allocator)))
		edited = true
	}

	if is_key_repeated(.BACK) && field.caret > 0 {
		_, size := utf8.decode_last_rune(field.text[:field.caret])
		remove_range(&field.text, field.caret - size, field.caret)
		field.caret -= size
		edited = true
	}
	if is_key_repeated(.DELETE) && field.caret < len(field.text) {
		_, size := utf8.decode_rune(field.text[field.caret:])
		remove_range(&field.text, field.caret, field.caret + size)
		edited = true
	}
	if is_key_repeated(.LEFT) && field.caret > 0 {
		_, size := utf8.decode_last_rune(field.text[:field.caret])
		field.caret -= size
		edited = true
	}
	if is_key_repeated(.RIGHT) && field.caret < len(field.text) {
		_, size := utf8.decode_rune(field.text[field.caret:])
		field.caret += size
		edited = true
	}
	if is_key_pressed(.HOME) {
		field.caret = 0
		edited = true
	}
	if is_key_pressed(.END) {
		field.caret = len(field.text)
		edited = true
	}
}

/*Puts text in at the caret, as far as `max_bytes` allows, cut on a character boundary so a long paste never leaves broken UTF-8*/
insert_text_field_text :: proc(field: ^Text_Field, text: string) {
	text := text
	if field.max_bytes > 0 {
		room := field.max_bytes - len(field.text)
		if room <= 0 do return
		if len(text) > room {
			cut := room
			for cut > 0 && text[cut] & 0xc0 == 0x80 do cut -= 1
			text = text[:cut]
		}
	}
	if len(text) == 0 do return

	inject_at(&field.text, field.caret, text)
	field.caret += len(text)
}

/*The room the label takes above the box, gap included. Zero without one*/
calculate_text_field_label_height :: proc(field: ^Text_Field, font: ^Font = nil) -> f32 {
	if len(field.label) == 0 do return 0
	font := font if font != nil else get_default_ui_font()
	return calculate_font_ascent(font^) + calculate_font_descent(font^) + UI_DEFAULTS.text_field_gap
}

/*The whole height a field takes, label included, for a box `box_height` tall*/
calculate_text_field_height :: proc(field: ^Text_Field, box_height: f32, font: ^Font = nil) -> f32 {
	return calculate_text_field_label_height(field, font) + box_height
}

/*Puts the field, label and box together, at `top_left`, with a box `size` big. Set `label` first*/
place_text_field :: proc(field: ^Text_Field, top_left: [2]f32, size: [2]f32, font: ^Font = nil) {
	box_top := top_left.y - calculate_text_field_label_height(field, font)
	field.rectangle = {min = {top_left.x, box_top - size.y}, max = {top_left.x + size.x, box_top}}
}

/*Draws the label, the box, the text and the caret. After update_text_field*/
render_text_field :: proc(field: ^Text_Field, font: ^Font = nil) {
	font := font if font != nil else get_default_ui_font()
	rectangle := field.rectangle

	render_ui_rectangle(rectangle, field.fill if field.fill != {} else TEXT_FIELD_FILL)

	baseline := calculate_baseline_centred(font, rectangle)
	left := rectangle.min.x + UI_DEFAULTS.text_field_padding

	if len(field.label) > 0 {
		color := field.label_color if field.label_color != {} else TEXT_FIELD_LABEL
		render_ui_text(font, field.label, {rectangle.min.x, rectangle.max.y + UI_DEFAULTS.text_field_gap + calculate_font_descent(font^)}, color)
	}

	if field.focused do render_ui_rectangle_outline(rectangle, TEXT_FIELD_FOCUS_RING, UI_DEFAULTS.text_field_ring)

	shown := get_text_field_string(field)
	if len(shown) > 0 {
		render_ui_text(font, shown, {left, baseline}, WHITE)
	} else if len(field.placeholder) > 0 {
		render_ui_text(font, field.placeholder, {left, baseline}, TEXT_FIELD_PLACEHOLDER)
	}

	if !field.focused do return

	blink := f64(UI_DEFAULTS.text_field_blink)
	since := mbi.ui.time - field.blink_from
	if since > blink * 0.5 && math.mod(since, blink) > blink * 0.5 do return

	before := shown[:field.caret]
	caret_x := left + calculate_text_size(font^, before).x
	render_ui_rectangle({min = {caret_x, baseline - calculate_font_descent(font^)}, max = {caret_x + UI_DEFAULTS.text_field_caret, baseline + calculate_font_ascent(font^)}}, WHITE)
}



Number_Field_Style :: struct {
	speed:          f32, // how far the value moves per unit dragged
	step:           f32, // what the value snaps to; zero is continuous
	drag_threshold: f32, // units before a press is a drag rather than a click
	decimals:       int,

	fill:       [4]f32,
	hover:      [4]f32,
	active:     [4]f32, // while dragging or typing
	text_color: [4]f32,
}

NUMBER_FIELD_STYLE :: Number_Field_Style {
	speed          = 0.01,
	drag_threshold = 3,
	decimals       = 2,
	fill           = {0.16, 0.16, 0.20, 1},
	hover          = {0.22, 0.22, 0.28, 1},
	active         = {0.26, 0.34, 0.52, 1},
	text_color     = {0.92, 0.92, 0.95, 1},
}

/*Held by the caller, one per field. The number itself is the caller's, passed by pointer*/
Number_Field :: struct {
	pressed:     bool,
	dragging:    bool,
	press_x:     f32,
	press_value: f32,

	typing: bool,
	text:   Text_Field,
	shown:  [32]u8, // the number as the placeholder while typing
}

/*
	A number changed by dragging sideways across it, or by clicking and typing. True on any frame the value changes.

	**A drag is measured from where it started**, so the value does not drift, and `style.step` snaps the result rather than
	each frame's change. **A click that does not drag opens the field for typing**, empty, with the number as the
	placeholder. Enter or a click elsewhere keeps what was typed when it is a number; Escape, or text that is not one,
	leaves the value as it was
*/
number_field :: proc(field: ^Number_Field, rectangle: Rectangle, value: ^f32, style := NUMBER_FIELD_STYLE, font: ^Font = nil) -> (changed: bool) {
	changed = update_number_field(field, rectangle, value, style)
	render_number_field(field, rectangle, value^, style, font)
	return changed
}

/*Whether a drag or typing is under way: when an editor takes an undo step*/
is_number_field_active :: proc(field: ^Number_Field) -> bool {
	return field.dragging || field.typing
}

destroy_number_field :: proc(field: ^Number_Field) {
	destroy_text_field(&field.text)
}

@(private)
update_number_field :: proc(field: ^Number_Field, rectangle: Rectangle, value: ^f32, style: Number_Field_Style) -> (changed: bool) {
	before := value^

	if field.typing {
		field.text.rectangle = rectangle
		update_text_field(&field.text)

		switch {
		case is_key_pressed(.ESCAPE):
			stop_number_field_typing(field)
		case is_key_pressed(.RETURN) || is_key_pressed(.KEYPAD_ENTER) || !field.text.focused:
			typed := strings.trim_space(get_text_field_string(&field.text))
			if parsed, ok := strconv.parse_f32(typed); ok && len(typed) > 0 {
				value^ = calculate_number_snapped(parsed, style.step)
			}
			stop_number_field_typing(field)
		}
		return value^ != before
	}

	mouse := get_pointer_position()

	switch {
	case field.pressed && !is_pointer_held(.LEFT):
		// Let go. Without having dragged, that was a click
		if !field.dragging do start_number_field_typing(field, rectangle, value^, style)
		field.pressed = false
		field.dragging = false

	case field.pressed:
		if !field.dragging && math.abs(mouse.x - field.press_x) >= style.drag_threshold do field.dragging = true
		if field.dragging do value^ = calculate_number_snapped(field.press_value + (mouse.x - field.press_x) * style.speed, style.step)
		claim_pointer()

	case is_pointer_pressed(.LEFT) && !is_pointer_claimed() && is_pointer_over_rectangle(rectangle):
		field.pressed = true
		field.dragging = false
		field.press_x = mouse.x
		field.press_value = value^
		claim_pointer()
	}

	return value^ != before
}

@(private)
start_number_field_typing :: proc(field: ^Number_Field, rectangle: Rectangle, value: f32, style: Number_Field_Style) {
	field.typing = true
	set_text_field_text(&field.text, "")
	field.text.placeholder = calculate_number_text(field.shown[:], value, style.decimals)
	field.text.rectangle = rectangle
	field.text.focused = true
	field.text.blink_from = mbi.ui.time
	start_text_input()
}

@(private)
stop_number_field_typing :: proc(field: ^Number_Field) {
	field.typing = false
	field.text.focused = false
	// Typing is the screen's to turn off, but a field that turned it on for itself turns it off again
	end_text_input()
}

/*
	A number as the field shows it. No "+" (strconv always writes a sign) and no "-0.00" for a number that shows as zero: a
	rotation turned back into angles gives -0 for an unturned axis, which read "-0.0" in the inspector
*/
@(private)
calculate_number_text :: proc(buffer: []u8, value: f32, decimals: int) -> string {
	text := strings.trim_prefix(strconv.write_float(buffer, f64(value), 'f', decimals, 32), "+")
	if len(text) > 1 && text[0] == '-' && strings.trim_left(text[1:], "0.") == "" do text = text[1:]
	return text
}

@(private)
calculate_number_snapped :: proc(value, step: f32) -> f32 {
	if step <= 0 do return value
	return math.round(value / step) * step
}

@(private)
render_number_field :: proc(field: ^Number_Field, rectangle: Rectangle, value: f32, style: Number_Field_Style, font: ^Font) {
	font := font if font != nil else get_default_ui_font()

	fill: [4]f32
	switch {
	case field.dragging || field.typing:
		fill = style.active
	case is_pointer_over_rectangle(rectangle) && !is_pointer_claimed():
		fill = style.hover
	case:
		fill = style.fill
	}

	if field.typing {
		field.text.rectangle = rectangle
		field.text.fill = fill
		render_text_field(&field.text, font)
		return
	}

	render_ui_rectangle(rectangle, fill)

	buffer: [32]u8
	text := calculate_number_text(buffer[:], value, style.decimals)

	clip_start(rectangle.min, rectangle.max)
	render_ui_text(font, text, {rectangle.min.x + 8, calculate_baseline_centred(font, rectangle)}, style.text_color)
	clip_end()
}

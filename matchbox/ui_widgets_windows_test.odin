#+build windows

package matchbox

/*
	The UI's widgets, driven without a window
	=========================================
	Each test writes `mbi.ui.input` a frame at a time (where the pointer is, whether the button went down) and calls the
	widget the way a screen does. Nothing draws: every drawing call checks for a screen pass and returns. What is checked is
	what an editor relies on: pointer claims, the dropdown's two halves, the number field's drag and typing, the clip in hit
	tests, the scroll view's flipped arithmetic, and text measured the same at every UI scale.

	Moved from matchbox/ui's ui_test.odin with the package (#126). The screen is Matchbox's with no window: 1280 by 720, the
	origin in the middle, so x runs -640..640 and y -360..360. Typing is committed by clicking elsewhere, and the keyboard is
	Matchbox's. Each test writes mbi, so it takes mbi_lock (start_widget_test) and puts back what it changed
*/

import "core:math"
import "core:sync"
import "core:testing"

@(private = "file")
Saved_Widget_State :: struct {
	ui:           UI_State,
	clip:         Clip_State,
	window_size:  [2]i32,
	is_running:   bool,
	cursor_shape: Cursor_Shape,
}

// Takes the lock and starts from a UI with no input, no clip, a scale of 1 and no window, with no GPU to bake fonts on
@(private = "file")
start_widget_test :: proc() -> Saved_Widget_State {
	sync.mutex_lock(&mbi_lock)
	saved := Saved_Widget_State{mbi.ui, mbi.clip, mbi.window_size, mbi.is_running, mbi.cursor_shape}
	mbi.ui.input = {}
	mbi.ui.fonts = {}
	mbi.ui.scale = 1
	mbi.ui.time = 0
	mbi.ui.keyboard_shown = false
	mbi.clip = {}
	mbi.window_size = {}
	mbi.is_running = false
	return saved
}

// Frees the fonts the test made (with its own allocator, which is gone when it ends) and puts mbi back
@(private = "file")
end_widget_test :: proc(saved:Saved_Widget_State) {
	destroy_ui_fonts(&mbi.ui.fonts)
	mbi.ui = saved.ui
	mbi.clip = saved.clip
	mbi.window_size = saved.window_size
	mbi.is_running = saved.is_running
	mbi.cursor_shape = saved.cursor_shape
	sync.mutex_unlock(&mbi_lock)
}

// One frame of pointer: where it is, and the left button's state
@(private = "file")
pointer :: proc(at: [2]f32, pressed := false, held := false) {
	mbi.ui.frame += 1
	mbi.ui.input.mouse = at
	mbi.ui.input.claimed = false
	mbi.ui.input.buttons[.LEFT] = {pressed = pressed, pressing = held || pressed}
	mbi.ui.input.buttons[.RIGHT] = {}
	mbi.ui.input.text_length = 0
	mbi.ui.keyboard_wanted = false // what ui_frame_start forgets each frame
	mbi.ui.keyboard_asked_again = false
}

@(test)
a_button_answers_a_press_over_it_and_nothing_else :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	box := create_rectangle({100, 100}, {80, 30}) // x 100..180, y 70..100

	pointer({120, 85}, pressed = true)
	testing.expect(t, button(box, "Go"), "a press inside did not click")

	pointer({20, 20}, pressed = true)
	testing.expect(t, !button(box, "Go"), "a press outside clicked")

	pointer({120, 85}, pressed = true)
	claim_pointer()
	testing.expect(t, !button(box, "Go"), "a press something above had claimed still clicked")

	pointer({120, 85}, pressed = true)
	testing.expect(t, !button(box, "Go", calculate_button_enabled_if(false)), "a disabled button clicked")
}

@(test)
the_clip_is_part_of_being_over_a_rectangle :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	row := create_rectangle({0, -200}, {100, 20}) // y -220..-200

	// A row scrolled below its panel is cut from the picture, and must not answer the pointer through whatever is drawn
	// there instead
	pointer({50, -210})
	clip_start({0, -150}, {100, 0})
	testing.expect(t, !is_pointer_over_rectangle(row), "a row outside the clip answered the pointer")
	clip_end()

	testing.expect(t, is_pointer_over_rectangle(row), "with the clip lifted the row should answer")

	// Nested clips intersect: the inner one cannot reach past the outer
	clip_start({0, -100}, {100, 0})
	clip_start({0, -300}, {100, 0})
	testing.expect(t, !is_pointer_over_rectangle(row), "an inner clip escaped the outer one")
	clip_end()
	clip_end()
}

@(test)
a_dropdown_opens_takes_the_pointer_and_picks :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	options := []string{"one", "two", "three"}
	box := create_rectangle({100, 100}, {120, 30}) // y 70..100
	picker: Dropdown

	pointer({110, 85}, pressed = true)
	testing.expect(t, !dropdown(&picker, box, options), "opening is not a change")
	testing.expect(t, picker.open, "a press on the box did not open it")

	// The rows hang under the box, 30 tall with a 1 unit gap: 40..70, 9..39, -22..8
	pointer({110, -10})
	dropdown(&picker, box, options)
	testing.expect(t, is_pointer_claimed(), "the open list did not take the pointer over it")

	pointer({110, -10}, pressed = true)
	testing.expect(t, dropdown(&picker, box, options), "picking another option was not a change")
	testing.expect_value(t, picker.selected, 2)
	testing.expect(t, !picker.open, "picking did not close the list")

	// Open again and click away: closed, nothing chosen
	pointer({110, 85}, pressed = true)
	dropdown(&picker, box, options)
	pointer({400, 300}, pressed = true)
	testing.expect(t, !dropdown(&picker, box, options), "clicking away was a change")
	testing.expect(t, !picker.open && picker.selected == 2, "clicking away should close and keep the choice")
}

@(test)
a_dropdown_near_the_bottom_opens_upwards :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	options := []string{"one", "two", "three"}
	box := create_rectangle({0, -330}, {120, 30}) // y -360..-330: the bottom edge of the screen
	picker := Dropdown{anchor = .BOX, rectangle = box, row = {120, 30}}

	// No room below, so the list sits on top of the box: 3 rows and 2 gaps is 92 tall, from y -330 up
	list := calculate_dropdown_list(&picker, len(options))
	testing.expect_value(t, list.min.y, -330)
	testing.expect_value(t, list.max.y, -238)

	// And the rows still run from the top down: the first is the highest
	first := calculate_dropdown_row(&picker, 0, len(options))
	testing.expect_value(t, first.max.y, list.max.y)
	testing.expect(t, calculate_dropdown_row(&picker, 2, len(options)).max.y < first.max.y, "the third row should be lower than the first")
}

@(test)
a_context_menu_ignores_the_click_that_opened_it :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	options := []string{"Rename", "Delete"}
	menu: Dropdown

	pointer({300, 300}, pressed = true)
	open_context_menu(&menu, {300, 300}, {140, 30})
	_, picked := context_menu(&menu, options)
	testing.expect(t, !picked, "the opening click picked the first entry")
	testing.expect(t, menu.open, "the menu closed on the frame it opened")

	pointer({310, 255}, pressed = true) // the second row: 239..269
	chosen, picked_again := context_menu(&menu, options)
	testing.expectf(t, picked_again && chosen == 1, "picking the second entry gave %v, %v", chosen, picked_again)
}

@(test)
a_number_field_drags_from_where_it_started :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	field: Number_Field
	defer destroy_number_field(&field)
	box := create_rectangle({0, 0}, {100, 30}) // y -30..0

	value: f32 = 1
	style := NUMBER_FIELD_STYLE
	style.speed = 0.1
	style.step = 0.5

	pointer({50, -15}, pressed = true)
	number_field(&field, box, &value, style)

	// Two units is under the threshold: still a press, not a drag
	pointer({52, -15}, held = true)
	number_field(&field, box, &value, style)
	testing.expect_value(t, value, 1)

	// 23 units right of where the drag began is 1 + 2.3 = 3.3, and the result is snapped, not the step: 3.5. Measured from
	// the start wherever the pointer goes, even off the field
	pointer({73, -60}, held = true)
	testing.expect(t, number_field(&field, box, &value, style), "a drag did not change the value")
	testing.expect_value(t, value, 3.5)
	testing.expect(t, is_number_field_active(&field), "a drag under way should be active")

	pointer({73, -60})
	number_field(&field, box, &value, style)
	testing.expect(t, !field.typing, "letting go of a drag opened the field for typing")
}

@(test)
a_number_field_clicked_is_typed_into :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	field: Number_Field
	defer destroy_number_field(&field)
	box := create_rectangle({0, 0}, {100, 30})
	value: f32 = 4

	pointer({50, -15}, pressed = true)
	number_field(&field, box, &value)
	pointer({50, -15})
	number_field(&field, box, &value)
	testing.expect(t, field.typing, "a click without a drag did not open the field for typing")
	testing.expect_value(t, field.text.placeholder, "4.00")

	// What the keyboard would have typed, then a click elsewhere to keep it
	pointer({50, -15})
	copy(mbi.ui.input.text[:], "-2.5")
	mbi.ui.input.text_length = 4
	number_field(&field, box, &value)

	pointer({300, 300}, pressed = true)
	testing.expect(t, number_field(&field, box, &value), "committing the typing was not a change")
	testing.expect_value(t, value, -2.5)
	testing.expect(t, !field.typing && !is_text_input_open(), "committing did not end the typing")
}

@(test)
a_modal_is_not_dismissed_by_the_click_that_opened_it :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	modal: Modal

	pointer({10, 10}, pressed = true)
	open_modal(&modal)
	modal_start(&modal)
	content, open := modal_overlay(&modal, {200, 100})
	testing.expect(t, open, "the modal is not open")
	testing.expect(t, !is_modal_dismissed(content), "the opening click dismissed it")

	// The content is centred on the screen, whose middle is the origin
	testing.expect_value(t, calculate_rectangle_centre(content), [2]f32{0, 0})
	testing.expect_value(t, calculate_rectangle_size(content), [2]f32{200, 100})

	pointer({400, 300}, pressed = true) // on the dim, outside the box
	modal_start(&modal)
	content, _ = modal_overlay(&modal, {200, 100})
	testing.expect(t, is_modal_dismissed(content), "a later click on the dim did not dismiss it")
}

@(test)
a_timed_status_fades_then_goes :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	status: Status_Line

	set_status(&status, "saved", .GOOD, 2)
	testing.expect_value(t, get_status_text(&status), "saved")

	mbi.ui.time = 1
	testing.expect_value(t, calculate_status_alpha(&status), 1)
	mbi.ui.time = 1.75 // a quarter of a second left, half of the fade
	testing.expectf(t, math.abs(calculate_status_alpha(&status) - 0.5) < 1e-4, "halfway through the fade: %v", calculate_status_alpha(&status))
	mbi.ui.time = 3
	testing.expect_value(t, calculate_status_alpha(&status), 0)
}

@(test)
text_measures_the_same_at_every_scale :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)

	TEXT :: "The quick brown fox, 1234"
	at_1 := calculate_text_size(get_ui_font(16)^, TEXT)

	mbi.ui.scale = 2
	at_2 := calculate_text_size(get_ui_font(16)^, TEXT)

	// Baked at 32 pixels and drawn 1:1, but laid out in the same units: a pixel font rounds each advance to whole pixels at the size it is baked at, so up to a unit a glyph apart, never
	// twice as big
	testing.expectf(t, at_1.x > 0 && at_1.y > 0, "nothing measured: %v", at_1)
	testing.expectf(t, math.abs(at_1.x - at_2.x) <= f32(len(TEXT)), "width %v at 1 against %v at 2", at_1.x, at_2.x)
	testing.expectf(t, math.abs(at_1.y - at_2.y) <= 1, "height %v at 1 against %v at 2", at_1.y, at_2.y)

	// The height is the font's, not the glyphs': a line does not jump as it changes
	mbi.ui.scale = 1
	font := get_ui_font(16)
	testing.expect_value(t, calculate_text_size(font^, "Play").y, calculate_text_size(font^, "Play Card").y)
}

@(test)
wrapped_text_fits_and_breaks_a_word_too_long_to :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	font := get_ui_font(16)

	width := calculate_text_size(font^, "a line of text").x
	lines := wrap_text(font^, "a line of text that is too long for one line", width, context.temp_allocator)
	testing.expectf(t, len(lines) > 1, "nothing wrapped: %v", lines)
	for line in lines {
		testing.expectf(t, calculate_text_size(font^, line).x <= width, "%q is wider than %v", line, width)
		testing.expectf(t, len(line) == 0 || line[0] != ' ', "%q starts with a space", line)
	}

	narrow := calculate_text_size(font^, "abc").x
	broken := wrap_text(font^, "abcdefghij", narrow, context.temp_allocator)
	testing.expectf(t, len(broken) >= 3, "a word wider than the box was not broken: %v", broken)
}

// ---- what Stargate's tests did not cover: the arithmetic that turned over -----------------------

@(test)
a_scroll_view_lays_content_out_downwards_and_scrolls_it_up :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	view: Scroll_View
	panel := create_rectangle({0, 0}, {100, 100}) // y -100..0, content 300 tall: 200 to scroll

	pointer({50, -50})
	origin := scroll_start(&view, panel, 300)
	scroll_end(&view)
	testing.expect_value(t, origin, [2]f32{0, 0}) // not scrolled: content starts at the panel's top edge

	// A notch away from the user scrolls up: the offset goes down, which cannot go below 0
	mbi.ui.input.wheel = {0, 1}
	scroll_start(&view, panel, 300)
	scroll_end(&view)
	testing.expect_value(t, view.offset, 0)

	// A notch towards the user (negative) scrolls the content up by a step, so its origin rises above the panel's top edge
	pointer({50, -50})
	mbi.ui.input.wheel = {0, -1}
	origin = scroll_start(&view, panel, 300)
	scroll_end(&view)
	testing.expect_value(t, view.offset, UI_DEFAULTS.scroll_wheel_step)
	testing.expect_value(t, origin.y, UI_DEFAULTS.scroll_wheel_step)

	// scroll_to takes distances down from the content's top: a band at 250..290 needs the offset to reach 190
	view.offset = 0
	scroll_to(&view, 250, 40)
	testing.expect_value(t, view.offset, 190)
}

@(test)
dragging_the_scroll_thumb_down_scrolls_the_content_up :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	view: Scroll_View
	panel := create_rectangle({0, 0}, {100, 100})

	pointer({50, -50})
	scroll_start(&view, panel, 300)
	scroll_end(&view)

	// At the top the thumb is at the top of the track
	thumb := calculate_scrollbar_thumb(&view)
	track := calculate_scrollbar_track(&view)
	testing.expect_value(t, thumb.max.y, track.max.y)

	// Take hold of the thumb's middle and pull to the bottom of the track: scrolled all the way
	grab := calculate_rectangle_centre(thumb)
	pointer(grab, pressed = true)
	scroll_start(&view, panel, 300)
	scroll_end(&view)
	testing.expect(t, view.dragging, "a press on the thumb did not take hold of it")

	pointer({grab.x, track.min.y - 50}, held = true)
	scroll_start(&view, panel, 300)
	scroll_end(&view)
	testing.expect_value(t, view.offset, 200)
	testing.expect_value(t, calculate_scrollbar_thumb(&view).min.y, track.min.y)
}

@(test)
the_on_screen_keyboard_follows_a_text_fields_focus :: proc(t: ^testing.T) {
	saved := start_widget_test()
	defer end_widget_test(saved)
	field: Text_Field
	defer destroy_text_field(&field)
	field.rectangle = create_rectangle({0, 0}, {100, 30})

	pointer({50, -15}, pressed = true)
	update_text_field(&field)
	ui_frame_end()
	testing.expect(t, mbi.ui.keyboard_shown, "focusing the field did not show the keyboard")

	// Kept up while the field has focus, and asked for again when the focused field is tapped (after Back put it away)
	pointer({50, -15})
	update_text_field(&field)
	testing.expect(t, mbi.ui.keyboard_wanted && !mbi.ui.keyboard_asked_again, "an untouched focused field asked again")
	ui_frame_end()
	pointer({50, -15}, pressed = true)
	update_text_field(&field)
	testing.expect(t, mbi.ui.keyboard_asked_again, "tapping the focused field did not ask for the keyboard again")
	ui_frame_end()

	pointer({300, 300}, pressed = true)
	update_text_field(&field)
	ui_frame_end()
	testing.expect(t, !field.focused && !mbi.ui.keyboard_shown, "a click elsewhere kept the keyboard up")
	end_text_input()
}

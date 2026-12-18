package matchbox

/*
	UI
	==
	A toolkit for tools and menus, and on-screen controls for touch screens. Part of Matchbox since #126, when the
	`matchbox/ui` package moved in: a game calls mb.button and mb.text_field as it calls mb.render_sprite. Matchbox is
	the rendering behind it, so the UI draws with Matchbox's own shapes, text and clip and has none of its own.

	  ui.odin               the UI's state, its frame, its scale, rectangles, the pointer as widgets see it, fonts,
	                        and the touch controls (a stick, a d-pad and buttons that act as gamepad 0)
	  ui_widgets.odin       button, toggle, modal, status line, scroll view
	  ui_dropdown.odin      dropdown and context menu
	  ui_text_field.odin    text field and number field

	**Screen units, +Y up.** Everything is measured in the units of the screen pass (set_screen_height), the origin at the
	middle of the window. ui_frame_start sets the screen height to the window's height divided by the UI scale, so at a
	scale of 1 a unit is a window pixel and at 1.5 a 1920 wide window lays out as 1280. Every draw, hit test and pointer
	position agrees, and text is baked at the scaled size so it stays sharp. Layout runs downwards while +Y is up: a
	panel's rows go from its top edge towards smaller y.

	**One rectangle convention.** A `Rectangle` is `min` (bottom left) and `max` (top right), the form clip_start and
	calculate_visible_rectangle already use. There is no pivot. `create_rectangle` builds one from a top-left corner and a
	size, which is how a layout is usually thought of.

	**Immediate mode, ordered by input.** A widget draws itself and answers in one call, and nothing is kept between frames
	but what the caller holds (a `Dropdown`, a `Text_Field`). There are no callbacks. What opens out over the screen (a
	dropdown's list, a context menu, a modal) claims the pointer first (claim_pointer) so nothing under it answers the same
	click, and is drawn last so it is on top: the screen pass paints in submission order, which is what makes that work.

	The UI's state is `mbi.ui`. A test writes `mbi.ui.input` to drive a widget without a window, and takes mbi_lock to do
	it, as every test writing mbi does. Nothing draws without a screen pass: a test can run a whole panel for its input
	and layout and the drawing half does nothing.
*/

import "core:math"
import "core:math/linalg"

// A rectangle of the screen: `min` the bottom left corner, `max` the top right
Rectangle :: struct {
	min: [2]f32,
	max: [2]f32,
}

/*The UI's state, in `mbi.ui`. Its starting values are written where mbi is declared (matchbox_info.odin)*/
UI_State :: struct {
	input: UI_Input,

	// The multiplier from units to window pixels: set by set_ui_scale, 1 until then
	scale: f32,

	// Counted by ui_frame_start, for the widgets that must ignore the click that opened them on the frame it happened
	frame: u64,

	// Seconds since the window opened, as of ui_frame_start. A status line's fade and a caret's blink run off this, so a test can set it
	time: f64,

	fonts:         UI_Fonts,
	font_settings: UI_Font_Settings,

	cursor_wanted: Cursor_Shape,
	cursor_shown:  Cursor_Shape,

	// The on-screen keyboard, settled the way the pointer shape is: a focused text field wants it this frame, and
	// ui_frame_end shows or hides it when that changes. Asked again when a focused field is tapped, because a person can
	// put the keyboard away with Back while the field keeps its focus, and the tap is how they would bring it back
	keyboard_wanted:      bool,
	keyboard_shown:       bool,
	keyboard_asked_again: bool,
}

/*
	Starts the UI's frame: reads the input into `mbi.ui.input`, counts the frame and the clock, sets the screen height from
	the scale, and forgets last frame's claim on the pointer. Call once a frame, after poll_events, before anything asks
	about the pointer, and before the screen pass starts
*/
ui_frame_start :: proc() {
	mbi.ui.frame += 1
	mbi.ui.time = get_time()
	set_screen_height(f32(get_window_size()[1]) / get_ui_scale())
	read_ui_input(&mbi.ui.input)
	mbi.ui.cursor_wanted = .ARROW
	mbi.ui.keyboard_wanted = false
	mbi.ui.keyboard_asked_again = false
}

/*
	Ends the UI's frame: shows the pointer shape asked for, and the on-screen keyboard while a text field has focus. After
	everything that might ask for one, so the last widget to ask wins: the edge being dragged rather than the panel under it
*/
ui_frame_end :: proc() {
	if mbi.ui.cursor_wanted != mbi.ui.cursor_shown {
		set_cursor_shape(mbi.ui.cursor_wanted)
		mbi.ui.cursor_shown = mbi.ui.cursor_wanted
	}
	if mbi.ui.keyboard_wanted != mbi.ui.keyboard_shown || (mbi.ui.keyboard_wanted && mbi.ui.keyboard_asked_again) {
		set_soft_keyboard_visible(mbi.ui.keyboard_wanted)
		mbi.ui.keyboard_shown = mbi.ui.keyboard_wanted
	}
}

/*
	Asks for a pointer shape for this frame; the last ask before ui_frame_end wins, and with no ask it goes back to the
	arrow. For widgets, which ask every frame they are hovered: set_cursor_shape sets the shape at once and keeps it, so
	calling it from every widget every frame would make the pointer flicker between their asks
*/
request_cursor_shape :: proc(shape:Cursor_Shape) {
	mbi.ui.cursor_wanted = shape
}

/*Draws everything bigger from the next frame: the unit becomes 1 / `scale` window pixels. Zero or less is 1*/
set_ui_scale :: proc(scale:f32) {
	mbi.ui.scale = scale if scale > 0 else 1
}

get_ui_scale :: proc() -> f32 {
	return mbi.ui.scale if mbi.ui.scale > 0 else 1
}

/*The whole screen as a rectangle, in units: what a layout divides up. Wider or narrower as the window is; 1280 by 720 with no window*/
get_screen_rectangle :: proc() -> Rectangle {
	if get_window_size()[1] <= 0 do return {min = {-640, -360}, max = {640, 360}}
	low, high := calculate_visible_rectangle()
	return {min = low, max = high}
}

/*A size in units as window pixels: what a render target drawn into a rectangle of this size should be, so it is not stretched*/
calculate_pixels :: proc(size:[2]f32) -> [2]f32 {
	return size * get_ui_scale()
}

// ---- rectangles ------------------------------------------------------------------

/*A rectangle from its top-left corner and its size. Layout starts at a top edge and goes down, so this is the usual way to make one*/
create_rectangle :: proc(top_left:[2]f32, size:[2]f32) -> Rectangle {
	return {min = {top_left.x, top_left.y - size.y}, max = {top_left.x + size.x, top_left.y}}
}

/*A rectangle `size` big, centred on `centre`*/
create_rectangle_centred :: proc(centre, size:[2]f32) -> Rectangle {
	return {min = centre - size * 0.5, max = centre + size * 0.5}
}

calculate_rectangle_size :: proc(rectangle:Rectangle) -> [2]f32 {
	return rectangle.max - rectangle.min
}

calculate_rectangle_centre :: proc(rectangle:Rectangle) -> [2]f32 {
	return (rectangle.min + rectangle.max) * 0.5
}

get_rectangle_top_left :: proc(rectangle:Rectangle) -> [2]f32 {
	return {rectangle.min.x, rectangle.max.y}
}

/*The area two rectangles share; an empty one (no area) when they do not meet*/
calculate_rectangle_intersection :: proc(a, b:Rectangle) -> Rectangle {
	low := [2]f32{max(a.min.x, b.min.x), max(a.min.y, b.min.y)}
	high := [2]f32{min(a.max.x, b.max.x), min(a.max.y, b.max.y)}
	return {min = low, max = {max(high.x, low.x), max(high.y, low.y)}}
}

// ---- the pointer ----------------------------------------------------------------
//
// The pointer as the widgets see it: where it is in screen units, which buttons went down this frame, and whether
// something on top has already claimed it. Read once a frame into `mbi.ui.input`, so a test can write the same struct
// and drive a widget without a window. The keyboard is Matchbox's, asked directly (is_key_pressed); only typed text is
// copied, so a test can type by writing `mbi.ui.input.text`. The pointer is *claimed*, not captured: is_mouse_captured
// is the operating system's lock for looking around, a different thing.

Pointer_Button_State :: struct {
	pressed:  bool, // went down this frame
	pressing: bool, // is down
	released: bool, // came up this frame
}

UI_Input :: struct {
	mouse:   [2]f32, // screen units
	delta:   [2]f32, // units moved since last frame
	wheel:   [2]f32, // notches this frame; positive y is away from the user
	buttons: [Mouse]Pointer_Button_State,

	/*
		Whether something on top has claimed the pointer this frame. False again at the next ui_frame_start.

		Drawing is immediate, so what is drawn last is on top and nothing knows what is above it. A widget that opens out
		over others claims the pointer, and whatever is underneath asks before acting on a click of its own: otherwise the
		click that picks an option out of an open list also lands on whatever the list was covering
	*/
	claimed: bool,

	// What was typed this frame, as UTF-8, and whether typing is being accepted at all: a text field turns it on while it
	// has focus, so an editor's single-key shortcuts can stand aside
	text:        [MAX_TEXT_INPUT]u8,
	text_length: int,
	text_open:   bool,
}

@(private)
read_ui_input :: proc(input:^UI_Input) {
	previous := input.mouse
	input.mouse = calculate_mouse_screen_position()
	input.delta = input.mouse - previous
	input.wheel = {f32(get_mouse_wheel_horizontal_value()) / 120, f32(get_mouse_wheel_value()) / 120}

	for button in Mouse {
		input.buttons[button] = {
			pressed  = is_mouse_pressed(button),
			pressing = is_mouse_held(button),
			released = is_mouse_released(button),
		}
	}

	input.claimed = false

	typed := get_typed_text()
	input.text_length = min(len(typed), MAX_TEXT_INPUT)
	copy(input.text[:input.text_length], typed)
}

get_pointer_position :: proc() -> [2]f32 {
	return mbi.ui.input.mouse
}

get_pointer_delta :: proc() -> [2]f32 {
	return mbi.ui.input.delta
}

/*Notches turned this frame: x sideways (positive right), y forwards (positive away from the user)*/
get_pointer_wheel :: proc() -> [2]f32 {
	return mbi.ui.input.wheel
}

/*True only on the frame the button went down, as the UI read it at ui_frame_start*/
is_pointer_pressed :: proc(button:Mouse) -> bool {
	return mbi.ui.input.buttons[button].pressed
}

/*True every frame the button is down: what a drag reads*/
is_pointer_held :: proc(button:Mouse) -> bool {
	return mbi.ui.input.buttons[button].pressing
}

/*True only on the frame the button came back up*/
is_pointer_released :: proc(button:Mouse) -> bool {
	return mbi.ui.input.buttons[button].released
}

/*Claims the pointer for whatever is on top, for the rest of this frame*/
claim_pointer :: proc() {
	mbi.ui.input.claimed = true
}

/*Hands the pointer back: a modal, having drawn its dim, gives it to the buttons inside it*/
release_pointer :: proc() {
	mbi.ui.input.claimed = false
}

/*Whether something above has claimed the pointer this frame. Ask before acting on a click*/
is_pointer_claimed :: proc() -> bool {
	return mbi.ui.input.claimed
}

/*
	Whether the pointer is inside a rectangle and inside the clip in force (is_point_in_clip). The clip is part of the
	question because a row scrolled out of a panel is cut out of the picture by the scissor, and would answer the pointer
	anyway without this: the scissor is drawing state and a hit test never sees it
*/
is_pointer_over_rectangle :: proc(rectangle:Rectangle) -> bool {
	mouse := mbi.ui.input.mouse
	return is_point_in_rectangle(mouse, rectangle.min, rectangle.max) && is_point_in_clip(mouse)
}

/*Starts accepting typed text. The screen owning the fields ends it*/
start_text_input :: proc() {
	mbi.ui.input.text_open = true
}

end_text_input :: proc() {
	mbi.ui.input.text_open = false
}

/*Whether typing is being accepted: what an editor checks before treating a key as a shortcut rather than a letter someone typed*/
is_text_input_open :: proc() -> bool {
	return mbi.ui.input.text_open
}

/*What was typed this frame, while typing is accepted; empty otherwise*/
get_text_input :: proc() -> string {
	if !mbi.ui.input.text_open do return ""
	return string(mbi.ui.input.text[:mbi.ui.input.text_length])
}

// ---- fonts ----------------------------------------------------------------------
//
// One face at whatever sizes are asked for, as Matchbox Fonts. Sizes are units, baked at the UI scale: get_ui_font(13) at
// a scale of 2 is a 26 pixel atlas drawn 1:1, not a 13 pixel one stretched. With no GPU yet (a test, or before init) a
// size is only measured (create_font_metrics), so a layout test measures text exactly as the running program draws it;
// the atlas is made once there is a GPU. Text is placed by its baseline (render_text), so text of different sizes on one
// line sits on one line; calculate_font_ascent is what to take off a top edge.

UI_Font_Settings :: struct {
	bytes:        []byte, // the .ttf; Matchbox's default font until a program sets its own, before the first get_ui_font
	size:         f32, // units: the size get_default_ui_font hands back
	line_spacing: f32, // extra gap between lines, as a fraction of a line
}

UI_Fonts :: struct {
	cache: map[i32]^Font, // by baked pixel size
}

/*The face at `size` units, at the current UI scale. The pointer is good until shutdown: sizes are few, and nothing is evicted*/
get_ui_font :: proc(size:f32) -> ^Font {
	scale := get_ui_scale()
	pixels := max(i32(math.round(size * scale)), 1)

	font, found := mbi.ui.fonts.cache[pixels]
	if !found {
		font = new(Font)
		font^ = create_font_metrics(mbi.ui.font_settings.bytes, f32(pixels), scale)
		mbi.ui.fonts.cache[pixels] = font
	}
	if font.texture.width == 0 && mbi.is_running do bake_ui_font(font)
	return font
}

/*The size most of a tool is written in*/
get_default_ui_font :: proc() -> ^Font {
	return get_ui_font(mbi.ui.font_settings.size)
}

/*
	The baseline that puts a line of text in the vertical middle of `rectangle`. Centred by the font's ascent plus descent
	rather than these glyphs', so a label does not sit higher or lower as its letters change
*/
calculate_baseline_centred :: proc(font:^Font, rectangle:Rectangle) -> f32 {
	return calculate_rectangle_centre(rectangle).y - (calculate_font_ascent(font^) - calculate_font_descent(font^)) * 0.5
}

/*Gives a measured-only font its atlas, keeping where it is so every pointer to it sees the atlas*/
@(private)
bake_ui_font :: proc(font:^Font) {
	font^ = create_font(mbi.ui.font_settings.bytes, font.size, font.pixels_per_unit)
}

/*Frees the UI's fonts; shutdown calls it while there is still a GPU, and the tests call it at their end*/
@(private)
destroy_ui_fonts :: proc(fonts:^UI_Fonts) {
	for _, font in fonts.cache {
		if font.texture.width > 0 do destroy_font(font^)
		free(font)
	}
	delete(fonts.cache)
	fonts^ = {}
}

// ---- drawing ---------------------------------------------------------------------
//
// The widgets draw with Matchbox's shapes and text. These only turn a Rectangle into the position and size those take,
// and skip drawing outside a screen pass, where a test runs a widget for its input and layout alone.

@(private)
is_ui_drawing :: proc() -> bool {
	return mbi.camera_active && mbi.screen_pass
}

@(private)
render_ui_rectangle :: proc(rectangle:Rectangle, fill:[4]f32) {
	if !is_ui_drawing() || fill.a <= 0 do return
	render_rectangle({rectangle.min.x, rectangle.min.y, 0}, calculate_rectangle_size(rectangle), fill, pivot = {0, 0})
}

/*A border of one even thickness all the way round, inside the rectangle*/
@(private)
render_ui_rectangle_outline :: proc(rectangle:Rectangle, color:[4]f32, thickness:f32) {
	if !is_ui_drawing() || color.a <= 0 do return
	render_rectangle_outline({rectangle.min.x, rectangle.min.y, 0}, calculate_rectangle_size(rectangle), thickness, color, pivot = {0, 0})
}

@(private)
render_ui_triangle :: proc(a, b, c:[2]f32, fill:[4]f32) {
	if !is_ui_drawing() do return
	render_triangle({a.x, a.y, 0}, {b.x, b.y, 0}, {c.x, c.y, 0}, fill)
}

/*
	Text with its baseline starting at `position`, snapped to whole window pixels: a pixel font drawn at a half pixel is two
	grey columns where there should be one black one. (With an odd window height the middle of the screen is a pixel
	centre, which this does not account for.)
*/
@(private)
render_ui_text :: proc(font:^Font, text:string, position:[2]f32, color:[4]f32) {
	if len(text) == 0 || !is_ui_drawing() do return
	if font.texture.width == 0 do bake_ui_font(font)
	scale := get_ui_scale()
	snapped := [2]f32{math.round(position.x * scale) / scale, math.round(position.y * scale) / scale}
	render_text_string(font^, text, {snapped.x, snapped.y, 0}, color)
}

/*
	Touch controls
	--------------
	On-screen controls for playing on a touch screen: a stick, a d-pad and buttons, each held by its own finger, so one
	thumb steers while the other presses. They act as a gamepad: what they hold is added to pad 0, so
	is_gamepad_pressed, is_gamepad_held, get_thumbstick_value and everything built on them (the camera and movement
	helpers) answer a thumb on the screen as they answer a real pad, and a game's gamepad code needs no change.

		stick := mb.create_touch_stick()                       // floating: appears where the left thumb lands
		jump := mb.create_touch_button(.FACE_DOWN, label = "A")

		mb.poll_events()
		mb.update_touch_stick(&stick)       // after poll_events, before the game reads the pad
		mb.update_touch_button(&jump)
		if mb.is_gamepad_pressed(.FACE_DOWN) { ... }           // a real pad's A or the on-screen one
		...
		mb.screen_start()
		mb.render_touch_stick(stick)
		mb.render_touch_button(jump, font = &font)
		mb.screen_end()

	Update and render are apart, as a Text_Field's are, because the pad has to hold this frame's answer
	before the game reads it, and the drawing belongs in the screen pass at the end of the frame. Update every control
	every frame it is on screen: the pad is emptied at each poll_events, and a control not updated holds nothing.

	Why pad 0 and not a pad of its own: the point is that gamepad code works unchanged, and nearly all of it reads
	pad 0, the default `id` of every gamepad call. A real pad's input and the touch controls' are added together, so
	both work at once: the buttons either holds are held, and the sticks are summed (and kept to length 1).

	Sizes and offsets are in points, a phone's way of measuring a thumb: window pixels times get_display_scale, so a
	control is the same size under a finger on any screen. Placed by an Anchor on the window's edge and an offset in
	from it (a positive offset points in from the edge, so {110, 110} from BOTTOM_RIGHT is up and to the left), so a
	control stays at its corner in portrait and landscape. Drawn in the screen pass, whatever set_screen_height says. On the 3DS the fingers are on the bottom
	screen and the screen pass is the top one, so the controls do not line up there; it has real buttons.

	A finger on a control is still the mouse's LEFT, as every first finger is: a game that also reads the mouse sees a
	press on its control.
*/


/*
	What the touch controls hold this frame, added to pad 0 by the gamepad calls. In `mbi.touch_gamepad`. Buttons are
	masks from get_gamepad_button_mask, so one u32 works on every target: the PC's and Android's Button is a bit index,
	the handhelds' a bit mask already
*/
Touch_Gamepad :: struct {
	pressed:u32,
	held:u32,
	released:u32,
	left_thumbstick:[2]f32, // -1..1, +y up, as a real stick's
	right_thumbstick:[2]f32,
	claimed_slots:bit_set[0 ..< MAX_TOUCHES], // the touch slots a control holds, so two controls never share a finger
	is_used:bool, // a control has been updated this run: pad 0 then counts as connected
}

/*How the touch controls look. TOUCH_CONTROL_STYLE is the default; copy it and change a field to restyle*/
Touch_Control_Style :: struct {
	fill:[4]f32, // a control's face while nothing holds it
	held_fill:[4]f32, // its face while a finger holds it
	outline:[4]f32,
	outline_thickness:f32, // points
	knob:[4]f32, // the stick's knob, and the arrows on the d-pad
	label_color:[4]f32, // a button's label
	only_with_touch:bool, // draw nothing until a finger has been used (is_touch_active), as on a PC played with a pad
}

TOUCH_CONTROL_STYLE :: Touch_Control_Style{
	fill = {1, 1, 1, 0.12},
	held_fill = {1, 1, 1, 0.3},
	outline = {1, 1, 1, 0.45},
	outline_thickness = 3,
	knob = {1, 1, 1, 0.6},
	label_color = {1, 1, 1, 0.85},
}

/*
	A thumbstick on the screen. Floating, the default, it appears where a thumb lands inside `zone` and is centred
	there, so the thumb never has to find it; fixed, it sits at its place and a thumb must land on it. Either way the
	finger that took it keeps it until it lifts, however far it slides
*/
Touch_Stick :: struct {
	anchor:Anchor, // where it rests: an edge or corner of the window
	offset:[2]f32, // points in from the anchor's edges; +x right and +y up where the anchor is the middle
	radius:f32, // points: how far the knob travels from the centre for a full push
	is_floating:bool,
	zone:[4]f32, // floating only: where a thumb summons it, as fractions of the window {left, top, right, bottom}, y down
	thumbstick:Button, // .LEFT_THUMBSTICK or .RIGHT_THUMBSTICK: the pad stick it moves

	// This frame's state, from update_touch_stick
	slot:int, // the touch slot holding it, or -1
	centre:[2]f32, // window pixels: where the base is, the rest place or where the thumb landed
	knob:[2]f32, // window pixels: where the knob is drawn
	value:[2]f32, // -1..1, +y up, the dead zone taken out: what the pad's stick reads
}

/*A d-pad on the screen: the finger's direction from its centre holds DPAD_UP, DOWN, LEFT and RIGHT, two at once on a diagonal*/
Touch_Dpad :: struct {
	anchor:Anchor,
	offset:[2]f32, // points in from the anchor's edges; +x right and +y up where the anchor is the middle
	radius:f32, // points, centre to the end of an arm
	diagonals:bool, // eight directions, a diagonal holding two arms; false for four, as a puzzle game may want

	// This frame's state, from update_touch_dpad
	slot:int,
	held:[4]bool, // up, down, left, right
}

/*A round button on the screen, holding any pad button while a finger is on it*/
Touch_Button :: struct {
	button:Button, // the pad button it holds: FACE_DOWN, START, LEFT_SHOULDER, LEFT_TRIGGER, any of them
	anchor:Anchor,
	offset:[2]f32, // points in from the anchor's edges; +x right and +y up where the anchor is the middle
	radius:f32, // points
	label:string, // drawn in the middle when render_touch_button is given a font; not copied, so a literal or a string the game keeps

	// This frame's state, from update_touch_button
	slot:int,
	held:bool,
	pressed:bool, // went down this frame
	released:bool, // came up this frame
}

/*
	A stick, floating in the lower left by default: a thumb landing anywhere in the left half's lower part brings it there.
	A `zone` left at zero is the lower part of the half of the window `anchor` is on, so a right stick needs only
	`create_touch_stick(anchor = .BOTTOM_RIGHT, thumbstick = .RIGHT_THUMBSTICK)`; one anchored in the middle takes the
	whole lower part. Update the buttons on its side before it, so a thumb landing on a button is the button's
*/
create_touch_stick :: proc(
	anchor := Anchor.BOTTOM_LEFT,
	offset := [2]f32{110, 110},
	radius:f32 = 55,
	is_floating := true,
	zone := [4]f32{},
	thumbstick := Button.LEFT_THUMBSTICK,
) -> Touch_Stick {
	zone := zone
	if zone == {} {
		#partial switch anchor {
		case .TOP_LEFT, .LEFT, .BOTTOM_LEFT:
			zone = {0, 0.35, 0.5, 1}
		case .TOP_RIGHT, .RIGHT, .BOTTOM_RIGHT:
			zone = {0.5, 0.35, 1, 1}
		case:
			zone = {0, 0.35, 1, 1}
		}
	}
	return Touch_Stick{anchor = anchor, offset = offset, radius = radius, is_floating = is_floating, zone = zone, thumbstick = thumbstick, slot = -1}
}

/*A d-pad in the lower left, where a stick would be: a game shows one or the other there*/
create_touch_dpad :: proc(anchor := Anchor.BOTTOM_LEFT, offset := [2]f32{110, 110}, radius:f32 = 70, diagonals := true) -> Touch_Dpad {
	return Touch_Dpad{anchor = anchor, offset = offset, radius = radius, diagonals = diagonals, slot = -1}
}

/*A button in the lower right, for the thumb that is not on the stick. Place several by `offset`*/
create_touch_button :: proc(button := Button.FACE_DOWN, anchor := Anchor.BOTTOM_RIGHT, offset := [2]f32{80, 80}, radius:f32 = 38, label := "") -> Touch_Button {
	return Touch_Button{button = button, anchor = anchor, offset = offset, radius = radius, label = label, slot = -1}
}

/*
	Takes this frame's fingers and moves the stick, then adds its value to pad 0's stick. Returns the value, -1..1 and
	+y up, for a game that would rather read it here
*/
update_touch_stick :: proc(stick:^Touch_Stick) -> [2]f32 {
	mbi.touch_gamepad.is_used = true
	scale := get_display_scale()
	rest := calculate_touch_control_centre(stick.anchor, stick.offset)
	radius := stick.radius * scale

	if !is_touch_slot_still_held(stick.slot) do stick.slot = -1
	if stick.slot < 0 {
		stick.centre = rest
		for slot in 0 ..< MAX_TOUCHES {
			touch := get_touch(slot)
			if !touch.pressed || slot in mbi.touch_gamepad.claimed_slots do continue
			lands := linalg.length(touch.position - rest) <= radius * 1.25
			if stick.is_floating do lands = is_point_in_window_fraction(touch.position, stick.zone)
			if !lands do continue
			stick.slot = slot
			mbi.touch_gamepad.claimed_slots += {slot}
			if stick.is_floating do stick.centre = touch.position
			break
		}
	}

	stick.knob = stick.centre
	stick.value = {}
	if stick.slot >= 0 {
		pull := get_touch(stick.slot).position - stick.centre
		if length := linalg.length(pull); length > radius do pull *= radius / length
		stick.knob = stick.centre + pull
		// Window y is down and a stick's +y is up
		stick.value = calculate_thumbstick_dead_zone({pull.x / radius, -pull.y / radius})
	}

	#partial switch stick.thumbstick {
	case .LEFT_THUMBSTICK:
		mbi.touch_gamepad.left_thumbstick += stick.value
	case .RIGHT_THUMBSTICK:
		mbi.touch_gamepad.right_thumbstick += stick.value
	}
	return stick.value
}

/*
	Takes this frame's fingers and holds the d-pad's arms, adding them to pad 0's DPAD buttons. Returns the direction,
	each of x and y -1, 0 or 1 and +y up
*/
update_touch_dpad :: proc(dpad:^Touch_Dpad) -> [2]f32 {
	mbi.touch_gamepad.is_used = true
	centre := calculate_touch_control_centre(dpad.anchor, dpad.offset)
	radius := dpad.radius * get_display_scale()

	if !is_touch_slot_still_held(dpad.slot) do dpad.slot = -1
	if dpad.slot < 0 do dpad.slot = claim_touch_slot_in_circle(centre, radius)

	was_held := dpad.held
	dpad.held = {}
	if dpad.slot >= 0 {
		pull := get_touch(dpad.slot).position - centre
		// The middle fifth is no direction, so a thumb resting on the centre does not drift
		if linalg.length(pull) > radius * 0.2 {
			// Degrees anticlockwise from right, with y flipped to up
			angle := math.atan2(-pull.y, pull.x) * 180 / math.PI
			if angle < 0 do angle += 360
			// Each arm spans 90 degrees around its own direction; with diagonals it spans 135, so the 45 between two arms
			// holds both
			half := f32(67.5) if dpad.diagonals else 45
			dpad.held[0] = calculate_angle_distance(angle, 90) < half
			dpad.held[1] = calculate_angle_distance(angle, 270) < half
			dpad.held[2] = calculate_angle_distance(angle, 180) < half
			dpad.held[3] = calculate_angle_distance(angle, 0) < half
		}
	}

	arms := [4]Button{.DPAD_UP, .DPAD_DOWN, .DPAD_LEFT, .DPAD_RIGHT}
	for button, arm in arms do add_touch_gamepad_button(button, was_held[arm], dpad.held[arm])

	direction:[2]f32
	if dpad.held[0] do direction.y += 1
	if dpad.held[1] do direction.y -= 1
	if dpad.held[2] do direction.x -= 1
	if dpad.held[3] do direction.x += 1
	return direction
}

/*Takes this frame's fingers and holds the button while one is on it, adding it to pad 0. Returns whether it is held*/
update_touch_button :: proc(touch_button:^Touch_Button) -> bool {
	mbi.touch_gamepad.is_used = true
	centre := calculate_touch_control_centre(touch_button.anchor, touch_button.offset)
	radius := touch_button.radius * get_display_scale()

	if !is_touch_slot_still_held(touch_button.slot) do touch_button.slot = -1
	// A little past the drawn edge: a thumb aims at a button's middle and lands wherever it lands
	if touch_button.slot < 0 do touch_button.slot = claim_touch_slot_in_circle(centre, radius * 1.15)

	was_held := touch_button.held
	touch_button.held = touch_button.slot >= 0
	touch_button.pressed = touch_button.held && !was_held
	touch_button.released = was_held && !touch_button.held
	add_touch_gamepad_button(touch_button.button, was_held, touch_button.held)
	return touch_button.held
}

/*Draws the stick in the screen pass: its base, and the knob where the thumb has pushed it*/
render_touch_stick :: proc(stick:Touch_Stick, style := TOUCH_CONTROL_STYLE) {
	if style.only_with_touch && !is_touch_active() do return
	scale := get_display_scale()
	centre := calculate_screen_position_from_window_pixels(stick.centre)
	radius := stick.radius * scale * calculate_screen_units_per_pixel()
	fill := style.held_fill if stick.slot >= 0 else style.fill
	render_circle({centre.x, centre.y, 0}, radius, fill)
	render_circle_outline({centre.x, centre.y, 0}, radius, style.outline_thickness * scale * calculate_screen_units_per_pixel(), style.outline)
	knob := calculate_screen_position_from_window_pixels(stick.knob)
	render_circle({knob.x, knob.y, 0}, radius * 0.45, style.knob)
}

/*Draws the d-pad in the screen pass: four arms, a held one filled*/
render_touch_dpad :: proc(dpad:Touch_Dpad, style := TOUCH_CONTROL_STYLE) {
	if style.only_with_touch && !is_touch_active() do return
	scale := get_display_scale()
	units := calculate_screen_units_per_pixel()
	centre := calculate_screen_position_from_window_pixels(calculate_touch_control_centre(dpad.anchor, dpad.offset))
	length := dpad.radius * scale * units
	width := length * 0.62
	thickness := style.outline_thickness * scale * units

	// Four arms around a middle square, each starting where the square ends, so no outline crosses another
	reach := length - width / 2
	render_rectangle({centre.x, centre.y, 0}, {width, width}, style.fill)
	directions := [4][2]f32{{0, 1}, {0, -1}, {-1, 0}, {1, 0}}
	for direction, arm in directions {
		along := width / 2 + reach / 2
		middle := [3]f32{centre.x + direction.x * along, centre.y + direction.y * along, 0}
		size := [2]f32{width, reach} if direction.x == 0 else [2]f32{reach, width}
		fill := style.held_fill if dpad.held[arm] else style.fill
		render_rectangle(middle, size, fill)
		render_rectangle_outline(middle, size, thickness, style.outline)
		// A dot near the arm's end shows which way it points
		tip := [3]f32{centre.x + direction.x * length * 0.72, centre.y + direction.y * length * 0.72, 0}
		render_circle(tip, width * 0.16, style.knob)
	}
}

/*Draws the button in the screen pass, with its label in the middle when a font is given*/
render_touch_button :: proc(touch_button:Touch_Button, style := TOUCH_CONTROL_STYLE, font:^Font = nil) {
	if style.only_with_touch && !is_touch_active() do return
	scale := get_display_scale()
	units := calculate_screen_units_per_pixel()
	centre := calculate_screen_position_from_window_pixels(calculate_touch_control_centre(touch_button.anchor, touch_button.offset))
	radius := touch_button.radius * scale * units
	fill := style.held_fill if touch_button.held else style.fill
	render_circle({centre.x, centre.y, 0}, radius, fill)
	render_circle_outline({centre.x, centre.y, 0}, radius, style.outline_thickness * scale * units, style.outline)
	if font != nil && touch_button.label != "" {
		size := calculate_text_size(font^, touch_button.label)
		// render_text places the baseline; the text's middle is half its ascent above it
		baseline := [3]f32{centre.x - size.x / 2, centre.y - font.ascent / font.pixels_per_unit / 2, 0}
		render_text(font^, touch_button.label, baseline, style.label_color)
	}
}

/*
	Called by start_touch_frame on every target, at the start of poll_events: empties the touch pad, which the controls
	fill again as they are updated, and lets go of the slots whose finger lifted
*/
@(private)
start_touch_gamepad_frame :: proc() {
	gamepad := &mbi.touch_gamepad
	gamepad.pressed = 0
	gamepad.held = 0
	gamepad.released = 0
	gamepad.left_thumbstick = {}
	gamepad.right_thumbstick = {}
	for slot in 0 ..< MAX_TOUCHES {
		if !mbi.touch_input.touches[slot].held do gamepad.claimed_slots -= {slot}
	}
}

/*Whether the touch controls hold `button` in `set` (one of Touch_Gamepad's three) for pad `id`: only pad 0 has them*/
@(private)
is_touch_gamepad_button :: proc(set:u32, button:Button, id:i32) -> bool {
	return id == 0 && set & get_gamepad_button_mask(button) != 0
}

/*
	A real stick's `axis` with the touch controls' added, for pad `id`. Kept to length 1 only when the on-screen stick
	adds something, so two together are not past full; a real stick alone is left as it reads, its square corners and all
*/
@(private)
add_touch_gamepad_thumbstick :: proc(axis:[2]f32, thumbstick:Button, id:i32) -> [2]f32 {
	if id != 0 do return axis
	touch:[2]f32
	#partial switch thumbstick {
	case .LEFT_THUMBSTICK:
		touch = mbi.touch_gamepad.left_thumbstick
	case .RIGHT_THUMBSTICK:
		touch = mbi.touch_gamepad.right_thumbstick
	}
	if touch == {} do return axis
	total := axis + touch
	if length := linalg.length(total); length > 1 do total /= length
	return total
}

/*A control's button into the touch pad, pressed or released by how it was held at its last update*/
@(private = "file")
add_touch_gamepad_button :: proc(button:Button, was_held, held:bool) {
	mask := get_gamepad_button_mask(button)
	if held do mbi.touch_gamepad.held |= mask
	if held && !was_held do mbi.touch_gamepad.pressed |= mask
	if was_held && !held do mbi.touch_gamepad.released |= mask
}

/*Whether the finger in `slot` is still on the glass; false for -1 and for a finger that lifted this frame*/
@(private = "file")
is_touch_slot_still_held :: proc(slot:int) -> bool {
	return slot >= 0 && get_touch(slot).held
}

/*The first finger that landed this frame inside the circle and no control holds yet, now held by the caller; -1 for none*/
@(private = "file")
claim_touch_slot_in_circle :: proc(centre:[2]f32, radius:f32) -> int {
	for slot in 0 ..< MAX_TOUCHES {
		touch := get_touch(slot)
		if !touch.pressed || slot in mbi.touch_gamepad.claimed_slots do continue
		if linalg.length(touch.position - centre) > radius do continue
		mbi.touch_gamepad.claimed_slots += {slot}
		return slot
	}
	return -1
}

/*A control's centre in window pixels (top left, y down), from its anchor and its offset in points (+y up)*/
@(private = "file")
calculate_touch_control_centre :: proc(anchor:Anchor, offset:[2]f32) -> [2]f32 {
	size := get_window_size()
	fraction:[2]f32 // across and down the window, 0 to 1
	switch anchor {
	case .TOP_LEFT:     fraction = {0, 0}
	case .TOP:          fraction = {0.5, 0}
	case .TOP_RIGHT:    fraction = {1, 0}
	case .LEFT:         fraction = {0, 0.5}
	case .CENTER:       fraction = {0.5, 0.5}
	case .RIGHT:        fraction = {1, 0.5}
	case .BOTTOM_LEFT:  fraction = {0, 1}
	case .BOTTOM:       fraction = {0.5, 1}
	case .BOTTOM_RIGHT: fraction = {1, 1}
	}
	// A positive offset points in from the edge it is anchored to, so a control in any corner needs no minus signs.
	// Away from an edge (the middle of the window) +x is right and +y up. Window y is down, hence the flips
	direction := [2]f32{1, -1}
	if fraction.x == 1 do direction.x = -1
	if fraction.y == 0 do direction.y = 1
	return {f32(size.x) * fraction.x, f32(size.y) * fraction.y} + direction * offset * get_display_scale()
}

/*Whether a window position is inside `zone`, given as fractions of the window {left, top, right, bottom}, y down*/
@(private = "file")
is_point_in_window_fraction :: proc(position:[2]f32, zone:[4]f32) -> bool {
	size := get_window_size()
	if size.x <= 0 || size.y <= 0 do return false
	fraction := position / [2]f32{f32(size.x), f32(size.y)}
	return fraction.x >= zone[0] && fraction.x <= zone[2] && fraction.y >= zone[1] && fraction.y <= zone[3]
}

/*Screen-pass units per window pixel, for turning a size in pixels into one the render calls take*/
@(private = "file")
calculate_screen_units_per_pixel :: proc() -> f32 {
	return calculate_screen_position_from_window_pixels({1, 0}).x - calculate_screen_position_from_window_pixels({0, 0}).x
}

/*How far apart two angles in degrees are, the short way round, 0 to 180*/
@(private = "file")
calculate_angle_distance :: proc(a, b:f32) -> f32 {
	difference := abs(a - b)
	for difference > 360 do difference -= 360
	return min(difference, 360 - difference)
}

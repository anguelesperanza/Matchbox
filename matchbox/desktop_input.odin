package matchbox

/*
	Input that only a desktop has, but whose types a game written for the PC still has to compile against on the 3DS and the
	Vita (where the procedures that use them answer nothing). Shared and untagged, so the two copies cannot drift apart
*/

// Bytes of typed text kept per frame: a fixed array bound, so a constant. A person types a few characters a frame; a paste
// would not come through WM_CHAR. Shared, as the UI's own copy of the frame's typing (ui.odin) is sized by it on every target
MAX_TEXT_INPUT :: 256

// The mouse pointer's picture over the window. Set with set_cursor_shape
Cursor_Shape :: enum {
	ARROW, // the zero value, what a window has when nothing has asked for another
	TEXT, // the I-beam over a text field
	RESIZE_HORIZONTAL, // east-west, over a vertical splitter
	RESIZE_VERTICAL, // north-south, over a horizontal splitter
	HAND, // over something clickable
	CROSSHAIR,
	RESIZE_DIAGONAL_DOWN, // north-west to south-east, over a corner like the bottom right one
	RESIZE_DIAGONAL_UP, // south-west to north-east
	MOVE, // four arrows, over something that can be dragged about
	NOT_ALLOWED, // over something that cannot be used now
}

// How the window sits on the desktop. Set with set_window_mode; a handheld's screen is always FULLSCREEN
Window_Mode :: enum {
	WINDOWED, // a title bar and borders, the zero value and how init opens the window
	BORDERLESS, // no title bar or borders, the drawing area where and as big as it was
	FULLSCREEN, // borderless, covering the whole monitor the window is on
}

// A file dropped on the window from Explorer, and where in the window it landed (pixels, as get_mouse_position gives them)
Dropped_File :: struct {
	path:     string,
	position: [2]i32,
}

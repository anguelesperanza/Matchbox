#+build windows

package matchbox


/*
	Window
	======
	This file handles the window creation events

	For Windows: this handles win32, and starts the GPU (gpu_windows.odin)
*/

// Core
import "base:runtime"
import "core:log"
import win "core:sys/windows"

// Vendor
import gi "vendor:windows/GameInput"

/*Initialize the core of Matchbox: the window, the GPU and input*/
init :: proc(title:string, width:i32, height:i32) {

	// First, so the GPU's messages (create_gpu keeps this context for NRI's callback) have somewhere to go
	use_or_create_logger()
	context.logger = mbi.logger

	win.SetProcessDPIAware()

	mbi.is_running = true
	mbi.left_trigger_as_button_value = 0.2
	mbi.right_trigger_as_button_value = 0.2
	mbi.window_size = {width, height}

	rectangle:win.RECT = {left = 0, top = 0, right = width, bottom = height}
	mbi.screen_height = mbi.screen_settings.default_height

	// Create a handle to the instance of the application - The thing the OS uses to ID the executable
	instance := win.HINSTANCE(win.GetModuleHandleW(nil)) // Create Instance

	// Create the attributes that the window will use when it's registered
	window_class: win.WNDCLASSEXW = {
		cbSize = size_of(win.WNDCLASSEXW),
		style = win.CS_OWNDC | win.CS_HREDRAW | win.CS_VREDRAW,
		lpfnWndProc = window_event_proc,
		cbClsExtra = 0,
		cbWndExtra = 0,
		hInstance = instance,
		hIcon = nil,
		hCursor = nil,
		hbrBackground = nil,
		lpszMenuName = nil,
		lpszClassName = win.L("Basic_Game_Class"),
		hIconSm = nil,
	}

	win.RegisterClassExW(&window_class)
	load_cursors()
	win.AdjustWindowRect(lpRect = &rectangle, dwStyle = win.WS_OVERLAPPEDWINDOW, bMenu = win.FALSE) // Adjust window


	// Made hidden, then shown cloaked: DWM paints a window that has never presented white, so a window shown at creation, or
	// at the end of init, flashes white before the first frame. Hiding it until then instead would leave the swapchain
	// presenting to a hidden window; cloaked, the window is visible to everything but the screen. show_window uncloaks it
	// after the first present (end_gpu_frame)
	mbi.window = win.CreateWindowExW(
		dwExStyle = 0,
		lpClassName = window_class.lpszClassName,
		lpWindowName = win.utf8_to_wstring(title),  //win.L("Basic Window"),
		dwStyle = win.WS_OVERLAPPEDWINDOW | win.WS_SYSMENU,
		X = win.CW_USEDEFAULT,
		Y = win.CW_USEDEFAULT,
		nWidth = rectangle.right - rectangle.left,
		nHeight = rectangle.bottom - rectangle.top,
		hWndParent = nil,
		hMenu = nil,
		hInstance = instance,
		lpParam = nil,
	)

	if mbi.window == nil {
		return
	}
	cloak := win.BOOL(true)
	mbi.window_cloaked = win.SUCCEEDED(win.DwmSetWindowAttribute(mbi.window, u32(win.DWMWINDOWATTRIBUTE.DWMWA_CLOAK), &cloak, size_of(cloak)))
	win.ShowWindow(mbi.window, win.SW_SHOW)

	// Files dragged from Explorer onto the window arrive as WM_DROPFILES (get_dropped_files)
	win.DragAcceptFiles(mbi.window, win.TRUE)

	create_gpu()
	create_built_in_meshes()

	// The frame clock counts from here (clock.odin)
	frequency, counter:win.LARGE_INTEGER
	win.QueryPerformanceFrequency(&frequency)
	win.QueryPerformanceCounter(&counter)
	start_clock(&mbi.clock, u64(counter), u64(frequency))
	play_input_script_from_arguments() // -input-script:<path>, so a game's own build can be driven by a check


	result := gi.Create(&mbi.input)
	if win.SUCCEEDED(result) == false {
	}

}

/*Uncloaks the window init made cloaked, once the first frame has been presented to it, so the first thing shown is that frame*/
@(private)
show_window :: proc() {
	if mbi.window_cloaked == false do return
	mbi.window_cloaked = false
	cloak := win.BOOL(false)
	win.DwmSetWindowAttribute(mbi.window, u32(win.DWMWINDOWATTRIBUTE.DWMWA_CLOAK), &cloak, size_of(cloak))
}

/*Returns true if the window is running; other returns fale -> Almost always will return true*/
is_running :: proc() -> bool {
	return mbi.is_running
}

/*Stops running the application*/
stop_running :: proc() {
	mbi.is_running = false
}

/*Cleans up resources created by Matchbox*/
shutdown :: proc() {

	// Win32
	release_mouse_capture() // the clip and the hidden cursor outlive a program that exits holding them
	destroy_frame_timer()
	stop_input_script()
	if mbi.window_icon != nil do win.DestroyIcon(mbi.window_icon)
	mbi.window_icon = nil

	// GameInput -- User may not have a controller so the values can be nil by shutdown call
	release_gamepads()
	if mbi.input != nil do mbi.input->Release() // -> Left commented out as something causes this to wait for 8 seconds and not sure what

	// Every GPU object goes before the device: D3D12 and Vulkan report what the process left
	if mbi.render_target_state.internal_target.width > 0 do destroy_render_target(&mbi.render_target_state.internal_target)
	destroy_post_state()
	destroy_shadow_map()
	destroy_ambient_occlusion_map(programs = true)
	destroy_skybox_state()
	destroy_built_in_meshes()
	destroy_gpu()
	delete(mbi.opaque_items)
	delete(mbi.transparent_items)
	delete(mbi.skin_state.rows)
	delete(mbi.instances)
	delete(mbi.shader_texture_sets)
	delete(mbi.shader_values.bytes)
	delete(mbi.shader_values.snapshots)

	if mbi.logger_made {
		log.destroy_console_logger(mbi.logger, runtime.heap_allocator())
		mbi.logger = {}
		mbi.logger_made = false
	}
}

/*
	mbi.logger: the game's own when its context has one, so Matchbox's messages go where the game's do; otherwise core:log's
	console logger, from Info up (Debug up in a -debug build). Odin's default logger writes nothing, which is why a game
	that never thought about logging used to miss everything init said, the graphics API it picked included
*/
@(private)
use_or_create_logger :: proc() {
	if context.logger.procedure != nil && context.logger.procedure != runtime.default_logger_proc {
		mbi.logger = context.logger
		return
	}
	lowest := log.Level.Debug when ODIN_DEBUG else log.Level.Info
	mbi.logger = log.create_console_logger(lowest, allocator = runtime.heap_allocator())
	mbi.logger_made = true
}

/*The quad, triangle, line and circle every render_ shape draws*/
@(private)
create_built_in_meshes :: proc() {
	sprite_vertices, sprite_indices := create_quad_geometry()
	mbi.sprite_mesh = create_mesh(sprite_vertices, sprite_indices)
	delete(sprite_vertices)
	delete(sprite_indices)

	triangle_vertices, triangle_indices := create_triangle_geometry()
	mbi.triangle_mesh = create_mesh(triangle_vertices, triangle_indices)
	delete(triangle_vertices)
	delete(triangle_indices)

	line_vertices, line_indices := create_line_geometry()
	mbi.line_mesh = create_line_mesh(line_vertices, line_indices)
	delete(line_vertices)
	delete(line_indices)

	circle_vertices, circle_indices := create_circle_geometry()
	mbi.circle_mesh = create_mesh(circle_vertices, circle_indices)
	delete(circle_vertices)
	delete(circle_indices)

	fade_vertices, fade_indices := create_fade_geometry()
	mbi.fade_mesh = create_mesh(fade_vertices, fade_indices)
	delete(fade_vertices)
	delete(fade_indices)
}

@(private)
destroy_built_in_meshes :: proc() {
	destroy_mesh(mbi.triangle_mesh)
	destroy_mesh(mbi.circle_mesh)
	destroy_mesh(mbi.fade_mesh)
	destroy_mesh(mbi.line_mesh)
	destroy_mesh(mbi.sprite_mesh)
}

/*
	Puts the window in `mode`. Leaving FULLSCREEN puts the drawing area back where and as big as it was before it. Call
	after init. Fullscreen is a borderless window over the monitor, not Windows' exclusive mode: that would take code of its
	own on each of NRI's three backends and makes alt-tab slow, and a window covering the monitor is shown just as directly
*/
set_window_mode :: proc(mode:Window_Mode) {
	if mbi.window == nil || mode == mbi.window_mode do return
	area := mbi.windowed_area if mbi.window_mode == .FULLSCREEN else get_window_area()
	if mode == .FULLSCREEN {
		mbi.windowed_area = area
		area = get_window_monitor().rcMonitor
	}
	mbi.window_mode = mode
	place_window(area)
}

get_window_mode :: proc() -> Window_Mode {
	return mbi.window_mode
}

/*
	Sets the drawing area's size in pixels, the size get_window_size reports, keeping its top left where it is. While
	FULLSCREEN this is the size the window has when it leaves
*/
set_window_size :: proc(width:i32, height:i32) {
	if mbi.window == nil do return
	if mbi.window_mode == .FULLSCREEN {
		mbi.windowed_area.right = mbi.windowed_area.left + width
		mbi.windowed_area.bottom = mbi.windowed_area.top + height
		return
	}
	area := get_window_area()
	place_window({area.left, area.top, area.left + width, area.top + height})
}

/*
	Moves the drawing area's top left to `position`, in desktop pixels (the main monitor's top left is 0, 0; others can be
	negative). Moving it onto another monitor is how a game picks one. While FULLSCREEN this is where the window goes when
	it leaves
*/
set_window_position :: proc(position:[2]i32) {
	if mbi.window == nil do return
	if mbi.window_mode == .FULLSCREEN {
		mbi.windowed_area = calculate_moved_area(mbi.windowed_area, position)
		return
	}
	place_window(calculate_moved_area(get_window_area(), position))
}

/*Where the drawing area's top left is now, in desktop pixels*/
get_window_position :: proc() -> [2]i32 {
	area := get_window_area()
	return {area.left, area.top}
}

/*The size in pixels of the monitor the window is mostly on*/
get_monitor_size :: proc() -> [2]i32 {
	area := get_window_monitor().rcMonitor
	return {area.right - area.left, area.bottom - area.top}
}

/*How many times a second the window's monitor shows a new picture. 0 when Windows does not say (its "hardware default")*/
get_monitor_refresh_rate :: proc() -> i32 {
	monitor := get_window_monitor()
	mode := win.DEVMODEW{dmSize = size_of(win.DEVMODEW)}
	if win.EnumDisplaySettingsW(cstring16(&monitor.szDevice[0]), win.ENUM_CURRENT_SETTINGS, &mode) == false do return 0
	// 0 and 1 are Windows' "the hardware's default", which is not a rate
	if mode.dmDisplayFrequency <= 1 do return 0
	return i32(mode.dmDisplayFrequency)
}

/*
	Whether a frame waits for the monitor before it is shown. On by default. Off, the frame is shown as soon as it is drawn,
	tearing where the backend allows it, and a game runs as fast as it can draw. The swapchain is made again at the start of
	the next frame
*/
set_vsync :: proc(enabled:bool) {
	if mbi.vsync_off == (enabled == false) do return
	mbi.vsync_off = enabled == false
	mbi.did_resize = true
}

/*What the window's messages have said about it. Lives in mbi.window_status*/
Window_Status :: struct {
	focused:bool, // WM_SETFOCUS until WM_KILLFOCUS: the keyboard's input comes here
	minimized:bool, // the last WM_SIZE was SIZE_MINIMIZED
	resized:bool, // the drawing area's size changed between the last two poll_events: is_window_resized's answer all frame
	resize_pending:bool, // a WM_SIZE changed it since the last poll_events, which moves this into `resized`
}

/*Sets the text in the window's title bar and on its taskbar button*/
set_window_title :: proc(title:string) {
	if mbi.window == nil do return
	win.SetWindowTextW(mbi.window, win.utf8_to_wstring(title, context.temp_allocator))
}

/*
	Sets the picture on the window's title bar, taskbar button and alt-tab, from `image`'s pixels (copied, so the image
	can be destroyed after). Windows scales it to each place: 32 x 32 or 256 x 256 scale best. Without a call the window
	has Windows' blank program icon
*/
set_window_icon :: proc(image:Image) {
	if mbi.window == nil || image.width <= 0 || image.height <= 0 do return
	ensure(len(image.pixels) >= int(image.width) * int(image.height), "set_window_icon: the image has fewer pixels than its size")
	icon := create_icon_from_pixels(image.pixels, image.width, image.height)
	if icon == nil do return
	// ICON_BIG (1) is alt-tab's and the taskbar's, ICON_SMALL (0) the title bar's; one icon, scaled, serves both
	win.SendMessageW(mbi.window, win.WM_SETICON, 1, win.LPARAM(uintptr(icon)))
	win.SendMessageW(mbi.window, win.WM_SETICON, 0, win.LPARAM(uintptr(icon)))
	// The window does not own an icon it was sent: the one before is ours to destroy, now nothing shows it
	if mbi.window_icon != nil do win.DestroyIcon(mbi.window_icon)
	mbi.window_icon = icon
}

/*
	An icon from straight-alpha RGBA pixels, top row first. A 32-bit colour bitmap with alpha is drawn by its alpha, so the
	mask CreateIconIndirect insists on is all zeros, which leaves every pixel to the alpha
*/
@(private)
create_icon_from_pixels :: proc(pixels:[][4]u8, width, height:i32) -> win.HICON {
	header := win.BITMAPINFO{bmiHeader = {
		biSize = size_of(win.BITMAPINFOHEADER),
		biWidth = width,
		biHeight = -height, // negative: top row first, as the image is
		biPlanes = 1,
		biBitCount = 32,
		biCompression = win.BI_RGB,
	}}
	bits:rawptr
	color := win.CreateDIBSection(nil, &header, win.DIB_RGB_COLORS, &bits, nil, 0)
	if color == nil do return nil
	defer win.DeleteObject(win.HGDIOBJ(color))
	destination := ([^][4]u8)(bits)[:len(pixels)]
	for pixel, index in pixels do destination[index] = {pixel.b, pixel.g, pixel.r, pixel.a} // Windows' order is BGRA

	mask := win.CreateBitmap(width, height, 1, 1, nil)
	if mask == nil do return nil
	defer win.DeleteObject(win.HGDIOBJ(mask))

	info := win.ICONINFO{fIcon = win.TRUE, hbmMask = mask, hbmColor = color}
	return win.CreateIconIndirect(&info) // copies both bitmaps, so they are deleted above
}

/*Whether the window is the one the keyboard types into. A game can pause, or quieten its sound, while it is not*/
is_window_focused :: proc() -> bool {
	return mbi.window_status.focused
}

/*Whether the window is minimised to the taskbar. Nothing drawn is seen, so a game can skip drawing until it is not*/
is_window_minimized :: proc() -> bool {
	return mbi.window_status.minimized
}

/*
	True for the one frame after the drawing area's size changed: the user dragged an edge, maximised it, or the game
	called set_window_size or set_window_mode. get_window_size has the new size. A minimise is not a resize, nor is the
	restore that puts back the size it had
*/
is_window_resized :: proc() -> bool {
	return mbi.window_status.resized
}

/*
	Called by poll_events after the messages. Latched there rather than cleared before them: a resize the game made
	itself since the last poll (set_window_size mid-frame sends WM_SIZE there and then) is still the next frame's news
*/
@(private)
update_window_status :: proc() {
	mbi.window_status.resized = mbi.window_status.resize_pending
	mbi.window_status.resize_pending = false
}

/*The window's drawing area in desktop pixels*/
@(private)
get_window_area :: proc() -> win.RECT {
	client:win.RECT
	win.GetClientRect(mbi.window, &client)
	top_left := win.POINT{client.left, client.top}
	win.ClientToScreen(mbi.window, &top_left)
	return {top_left.x, top_left.y, top_left.x + client.right - client.left, top_left.y + client.bottom - client.top}
}

@(private)
calculate_moved_area :: proc(area:win.RECT, position:[2]i32) -> win.RECT {
	return {position.x, position.y, position.x + area.right - area.left, position.y + area.bottom - area.top}
}

/*The monitor the window is mostly on (the nearest when it is on none), with its name for EnumDisplaySettingsW*/
@(private)
get_window_monitor :: proc() -> win.MONITORINFOEXW {
	info:win.MONITORINFOEXW
	info.cbSize = size_of(win.MONITORINFOEXW)
	monitor := win.MonitorFromWindow(mbi.window, .MONITOR_DEFAULTTONEAREST)
	win.GetMonitorInfoW(monitor, (^win.MONITORINFO)(&info))
	return info
}

/*
	Gives the window the style of mbi.window_mode and sizes it so its drawing area is `area`. A maximised window is restored
	first: Windows keeps it maximised under a new style and size, and it would jump back when the user next restores it
*/
@(private)
place_window :: proc(area:win.RECT) {
	if win.IsZoomed(mbi.window) do win.ShowWindow(mbi.window, win.SW_RESTORE)
	style := win.WS_OVERLAPPEDWINDOW if mbi.window_mode == .WINDOWED else win.WS_POPUP
	// Shown only if it was: a hidden window (the tests') stays hidden rather than covering the screen
	if win.IsWindowVisible(mbi.window) do style |= win.WS_VISIBLE
	win.SetWindowLongW(mbi.window, win.GWL_STYLE, transmute(i32)style)
	frame := area
	win.AdjustWindowRect(&frame, style, win.FALSE)
	win.SetWindowPos(mbi.window, win.HWND_TOP, frame.left, frame.top, frame.right - frame.left, frame.bottom - frame.top, win.SWP_FRAMECHANGED | win.SWP_NOOWNERZORDER)
}

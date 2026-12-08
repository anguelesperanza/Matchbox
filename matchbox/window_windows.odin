#+build windows

package matchbox


/*
	Window
	======
	This file handles the window creation events

	For Windows: this handles win32, and starts the GPU (gpu_windows.odin)
*/

// Core
import win "core:sys/windows"

// Vendor
import gi "vendor:windows/GameInput"

/*Initialize the core of Matchbox: the window, the GPU and input*/
init :: proc(title:string, width:i32, height:i32) {

	win.SetProcessDPIAware()

	mbi.is_running = true
	mbi.left_trigger_as_button_value = 0.2
	mbi.right_trigger_as_button_value = 0.2
	mbi.asset_path = "assets/"
	mbi.target_asset_path = "assets/pc/"
	mbi.window_size = {width, height, 0, 0}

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


	// Non Breaking issue: CreateWindowExW will immediate call the wm.ShowWindow(...) proc to present the window to the screen, if the `Y` is `win.CW_USEDEFUALT`
	// My problem is that this will happen before the GPU is even initialzed, let alone setup. Thus, the window is white before it's set by `clear_background`
	// I'd like to find a way to solve this cause setting Y to 0 and moving manually showing the window at the end of `init` has the same issue
	mbi.window = win.CreateWindowExW(
		dwExStyle = 0,
		lpClassName = window_class.lpszClassName,
		lpWindowName = win.utf8_to_wstring(title),  //win.L("Basic Window"),
		dwStyle = win.WS_OVERLAPPEDWINDOW | win.WS_VISIBLE | win.WS_SYSMENU,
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

	// Files dragged from Explorer onto the window arrive as WM_DROPFILES (get_dropped_files)
	win.DragAcceptFiles(mbi.window, win.TRUE)

	create_gpu()
	create_built_in_meshes()

	// The frame clock counts from here (clock.odin)
	frequency, counter:win.LARGE_INTEGER
	win.QueryPerformanceFrequency(&frequency)
	win.QueryPerformanceCounter(&counter)
	start_clock(&mbi.clock, u64(counter), u64(frequency))


	result := gi.Create(&mbi.input)
	if win.SUCCEEDED(result) == false {
	}



	// win.ShowWindow(mbi.window, win.SW_SHOW)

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
cleanup :: proc() {

	// Win32
	release_mouse_capture() // the clip and the hidden cursor outlive a program that exits holding them

	// GameInput -- User may not have a controller so the values can be nil by cleanup call
	if mbi.gamepad != nil do mbi.gamepad->Release()
	if mbi.input != nil do mbi.input->Release() // -> Left commented out as something causes this to wait for 8 seconds and not sure what

	// Every GPU object goes before the device: D3D12 and Vulkan report what the process left
	if mbi.render_target_state.internal_target.width > 0 do destroy_render_target(&mbi.render_target_state.internal_target)
	destroy_shadow_map()
	destroy_skybox_state()
	destroy_built_in_meshes()
	destroy_gpu()
	delete(mbi.opaque_items)
	delete(mbi.transparent_items)
	delete(mbi.skin_state.rows)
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
}

@(private)
destroy_built_in_meshes :: proc() {
	destroy_mesh(mbi.triangle_mesh)
	destroy_mesh(mbi.circle_mesh)
	destroy_mesh(mbi.line_mesh)
	destroy_mesh(mbi.sprite_mesh)
}

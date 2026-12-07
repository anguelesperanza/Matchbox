#+build windows

package matchbox


/*
	Window
	======
	This file handles the window creation events

	For Windows: this handles win32 and D3D11 Setup
*/

// Core
import win "core:sys/windows"

// Vendor
import "vendor:directx/d3d11"
import "vendor:directx/dxgi"
import gi "vendor:windows/GameInput"

/*Initialize the core of Matchbox; from Windows, to D3D11, etc*/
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
	// My problem is that this will happen before d3d11 is even initialzed, let alone setup. Thus, the window is white before it's set by `clear_background`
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

	when NRI {
		create_gpu()
		create_built_in_meshes()
	} else {
		create_d3d11()
	}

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

/*The D3D11 device, swapchain, shaders and built-in meshes: the PC's drawing until the NRI port replaces it (gpu_windows.odin)*/
@(private)
create_d3d11 :: proc() {
	// Setup D3D11
	{
		feature_levels := []d3d11.FEATURE_LEVEL {d3d11.FEATURE_LEVEL._11_0}
		creation_flags := d3d11.CREATE_DEVICE_FLAGS {.BGRA_SUPPORT}

		when ODIN_DEBUG {creation_flags += {.DEBUG}} // If in debug mode; enable debug for d3d11

		result := d3d11.CreateDevice(
			pAdapter = nil,
			DriverType = .HARDWARE,
			Software = nil,
			Flags = creation_flags,
			pFeatureLevels = raw_data(feature_levels),
			FeatureLevels = u32(len(feature_levels)),
			SDKVersion = d3d11.SDK_VERSION,
			ppDevice = &mbi.device,
			pFeatureLevel = nil,
			ppImmediateContext = &mbi.device_context,
		)


		ensure(win.SUCCEEDED(result), "CreateDevice failed")

	}


	// Debug Layer
	when ODIN_DEBUG {
		device_debug:^d3d11.IDebug
		mbi.device->QueryInterface(d3d11.IDebug_UUID, (^rawptr)(&device_debug))

		if device_debug != nil {
			info_queue:^d3d11.IInfoQueue
			result := device_debug->QueryInterface(d3d11.IInfoQueue_UUID, (^rawptr)(&info_queue))
			if win.SUCCEEDED(result) {
				info_queue->SetBreakOnSeverity(.CORRUPTION, true)
				info_queue->SetBreakOnSeverity(.ERROR, true)


				allow_severities := []d3d11.MESSAGE_SEVERITY {.CORRUPTION, .ERROR, .INFO}

				filter := d3d11.INFO_QUEUE_FILTER {
					AllowList = {
						NumSeverities = u32(len(allow_severities)),
						pSeverityList = raw_data(allow_severities),
					},
				}
				info_queue->AddStorageFilterEntries(&filter)
				info_queue->Release()
			}
			device_debug->Release()
		}
	}

	// Create swapchain
	{
		{
			result := mbi.device->QueryInterface(dxgi.IDevice1_UUID, (^rawptr)(&mbi.dxgi_device))
			ensure(win.SUCCEEDED(result), "DXGI device interface query failed")

			result = mbi.dxgi_device->GetAdapter(&mbi.dxgi_adapter)
			ensure(win.SUCCEEDED(result), "DXGI adapter interface query failed")

			mbi.dxgi_adapter->GetParent(dxgi.IFactory2_UUID, (^rawptr)(&mbi.factory))
		}

		mbi.swapchain_description.Width = 0
		mbi.swapchain_description.Height = 0
		mbi.swapchain_description.Format = .B8G8R8A8_UNORM_SRGB
		mbi.window_samples = 1
		mbi.swapchain_description.SampleDesc = {Count = 1,Quality = 0}
		mbi.swapchain_description.BufferUsage = {.RENDER_TARGET_OUTPUT}
		mbi.swapchain_description.BufferCount = 2
		mbi.swapchain_description.Scaling = .STRETCH
		mbi.swapchain_description.SwapEffect = .DISCARD
		mbi.swapchain_description.AlphaMode = .UNSPECIFIED
		mbi.swapchain_description.Flags = {}

		result := mbi.factory->CreateSwapChainForHwnd(
			pDevice = mbi.device,
			hWnd = mbi.window,
			pDesc = &mbi.swapchain_description,
			pFullscreenDesc = nil,
			pRestrictToOutput = nil,
			ppSwapChain = &mbi.swapchain,
		)

		ensure(win.SUCCEEDED(result), "CreateSwapChain failed")
	}
	{
		result := mbi.swapchain->GetBuffer(0, d3d11.ITexture2D_UUID, (^rawptr)(&mbi.framebuffer))
		ensure(win.SUCCEEDED(result), "Get Framebuffer failed")

		result = mbi.device->CreateRenderTargetView(mbi.framebuffer, nil, &mbi.framebuffer_view)
	}

	{
		create_depth_buffer()
		create_pipeline()

		create_built_in_meshes()
	}

	create_white_texture()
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

	when NRI {
		// Every GPU object goes before the device: D3D11 forgave what the process left, D3D12 and Vulkan report it
		if mbi.render_target_state.internal_target.width > 0 do destroy_render_target(&mbi.render_target_state.internal_target)
		destroy_shadow_map()
		destroy_skybox_state()
		destroy_built_in_meshes()
		destroy_gpu()
		// What destroy_pipeline frees on D3D11, besides its GPU objects
		delete(mbi.opaque_items)
		delete(mbi.transparent_items)
		delete(mbi.skin_state.rows)
	} else {
		destroy_d3d11()
	}
}

/*The quad, triangle, line and circle every render_ shape draws, on either path*/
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

@(private)
destroy_d3d11 :: proc() {
	destroy_built_in_meshes()
	destroy_pipeline()
	// mbi.blend_state->Release()
	mbi.white_texture_view->Release()
	mbi.white_texture->Release()
	destroy_depth_buffer()
	mbi.framebuffer->Release()
	mbi.framebuffer_view->Release()
	mbi.dxgi_adapter->Release()
	mbi.dxgi_device->Release()
	mbi.factory->Release()
	mbi.swapchain->Release()
	mbi.device_context->Release()
	mbi.device->Release()
}

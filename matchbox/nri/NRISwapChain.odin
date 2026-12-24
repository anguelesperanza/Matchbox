// © 2021 NVIDIA Corporation

// Goal: presentation functionality
package NRI

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_SWAP_CHAIN_H :: 1

// Color space:
//  - BT.709 - LDR https://en.wikipedia.org/wiki/Rec._709
//  - BT.2020 - HDR https://en.wikipedia.org/wiki/Rec._2020
//  - https://registry.khronos.org/DataFormat/specs/1.4/dataformat.1.4.html#PRIMARY_CONVERSION
// Transfer function:
//  - G10 - linear (gamma 1.0)
//  - G22 - sRGB (gamma ~2.2)
//  - G2084 - SMPTE ST.2084 (Perceptual Quantization)
//  - https://registry.khronos.org/DataFormat/specs/1.4/dataformat.1.4.html#TRANSFER_CONVERSION
// Bits per channel:
//  - 8, 10, 16 (float)
SwapChainFormat :: enum u8 {
	// Bits per channel:
	//  - 8, 10, 16 (float)
	BT709_G10_16BIT    = 0,

	// Bits per channel:
	//  - 8, 10, 16 (float)
	BT709_G22_8BIT     = 1,

	// Bits per channel:
	//  - 8, 10, 16 (float)
	BT709_G22_10BIT    = 2,

	// Bits per channel:
	//  - 8, 10, 16 (float)
	BT2020_G2084_10BIT = 3,

	// Bits per channel:
	//  - 8, 10, 16 (float)
	MAX_NUM            = 4,
}

// https://registry.khronos.org/vulkan/specs/latest/man/html/VkPresentScalingFlagBitsKHR.html
Scaling :: enum u8 {
	ONE_TO_ONE = 0,
	STRETCH    = 1,
	MAX_NUM    = 2,
}

// https://registry.khronos.org/vulkan/specs/latest/man/html/VkPresentGravityFlagBitsKHR.html
Gravity :: enum u8 {
	MIN      = 0,
	MAX      = 1,
	CENTERED = 2,
	MAX_NUM  = 3,
}

SwapChainBitsEnum :: enum u8 {
	VSYNC             = 0,
	WAITABLE          = 1,
	ALLOW_TEARING     = 2,
	ALLOW_LOW_LATENCY = 3,
	LATEST_READY      = 4,
}

SwapChainBits :: bit_set[SwapChainBitsEnum; u8]

WindowsWindow :: struct {
	hwnd: rawptr, //    HWND
} // Expects "WIN32" platform macro

X11Window :: struct {
	dpy:    rawptr, //    Display
	window: u64,    //    Window
} // Expects "NRI_ENABLE_XLIB_SUPPORT"

WaylandWindow :: struct {
	display: rawptr, //    wl_display
	surface: rawptr, //    wl_surface
} // Expects "NRI_ENABLE_WAYLAND_SUPPORT"

MetalWindow :: struct {
	caMetalLayer: rawptr, //    CAMetalLayer
} // Expects "APPLE" platform macro

AndroidWindow :: struct {
	nativeWindow: rawptr, //    ANativeWindow
} // Expects "__ANDROID__" platform macro

Window :: struct {
	// Only one entity must be initialized
	windows: WindowsWindow,
	x11:     X11Window,
	wayland: WaylandWindow,
	metal:   MetalWindow,
	android: AndroidWindow,
}

ChromaticityCoords :: struct {
	x, y: f32, // [0; 1]
}

// HDR10 static metadata (SMPTE ST.2086 and CTA-861.3), luminance in nits (cd/m2)
// Luminance must be finite and non-negative; 0 means unknown
// Known values must satisfy minLuminance <= maxLuminance and MaxFALL <= MaxCLL
HdrMetadata :: struct {
	// Mastering display
	redPrimary:   ChromaticityCoords,
	greenPrimary: ChromaticityCoords,
	bluePrimary:  ChromaticityCoords,
	whitePoint:   ChromaticityCoords,
	minLuminance: f32,
	maxLuminance: f32,

	// Content
	maxContentLightLevel:      f32, // aka "MaxCLL", the brightest pixel
	maxFrameAverageLightLevel: f32, // aka "MaxFALL", the brightest frame average
}

// SwapChain textures will be created as "color attachment" resources
// queuedFrameNum = 0 - auto-selection between 1 (for waitable) or 2 (otherwise)
// queuedFrameNum = 2 - recommended if the GPU frame time is less than the desired frame time, but the sum of 2 frames is greater
SwapChainDesc :: struct {
	window:         Window,
	queue:          ^Queue,          // GRAPHICS or COMPUTE (requires "features.presentFromCompute")
	width:          Dim_t,
	height:         Dim_t,
	textureNum:     u8,              // desired value, real value must be queried using "GetSwapChainTextures"
	format:         SwapChainFormat, // desired format, real value must be queried using "GetTextureDesc" for one of the swap chain textures (VK: "UNSUPPORTED" if the surface has no format in the color space of an HDR format)
	flags:          SwapChainBits,
	queuedFrameNum: u8,              // aka "max frame latency", aka "number of frames in flight" (mostly for D3D11)

	// Present scaling and positioning, silently ignored if "features.resizableSwapChain" is not supported or not supported by the implicitly choosen present mode
	scaling:     Scaling,      // VK: if scaling is not supported, "OUT_OF_DATE" error is triggered on resizing
	gravityX:    Gravity,
	gravityY:    Gravity,
	hdrMetadata: ^HdrMetadata, // VK only: requires "VK_EXT_hdr_metadata"; ignored on Windows and by other backends
}

// Describes color settings and capabilities of the closest display:
//  - Luminance provided in nits (cd/m2)
//  - SDR = standard dynamic range
//  - LDR = low dynamic range (in many cases LDR == SDR)
//  - HDR = high dynamic range, assumes G2084:
//      - BT709_G10_16BIT: HDR gets enabled and applied implicitly if Windows HDR is enabled
//      - BT2020_G2084_10BIT: HDR requires explicit color conversions and enabled HDR in Windows
//  - "SDR scale in HDR mode" = sdrLuminance / 80
DisplayDesc :: struct {
	redPrimary:            ChromaticityCoords,
	greenPrimary:          ChromaticityCoords,
	bluePrimary:           ChromaticityCoords,
	whitePoint:            ChromaticityCoords,
	minLuminance:          f32,
	maxLuminance:          f32,
	maxFullFrameLuminance: f32,
	sdrLuminance:          f32,
	isHDR:                 bool,
}

// Threadsafe: yes
SwapChainInterface :: struct {
	CreateSwapChain:      proc "c" (device: ^Device, swapChainDesc: ^SwapChainDesc, swapChain: ^^SwapChain) -> Result,
	DestroySwapChain:     proc "c" (swapChain: ^SwapChain),
	GetSwapChainTextures: proc "c" (swapChain: ^SwapChain, textureNum: ^u32) -> [^]^Texture,

	// Returns "FAILURE" if swap chain's window is outside of all monitors
	GetDisplayDesc: proc "c" (swapChain: ^SwapChain, displayDesc: ^DisplayDesc) -> Result,

	// "acquireSemaphore" must be created with "SWAPCHAIN_SEMAPHORE" initial value (ignored in D3D and WGPU). VK/WGPU: may return "OUT_OF_DATE"
	// WGPU: "NOT_READY" means no texture was acquired; skip the frame, process window events and retry without recreating the swap chain
	AcquireNextTexture: proc "c" (swapChain: ^SwapChain, acquireSemaphore: ^Fence, textureIndex: ^u32) -> Result,

	// "presentId" must identify a previously queued presentation. Call once immediately before input sampling
	WaitForPresent: proc "c" (swapChain: ^SwapChain, presentId: u64) -> Result,

	// A non-zero "presentId" associates the presentation with a tracked frame. Use 0 for an untracked presentation.
	// Non-zero "presentId" values must strictly increase across frames for each swap chain, i.e. gaps are allowed
	// "releaseSemaphore" must be created with "SWAPCHAIN_SEMAPHORE" initial value (ignored in D3D)
	QueuePresent: proc "c" (swapChain: ^SwapChain, releaseSemaphore: ^Fence, presentId: u64) -> Result,
}


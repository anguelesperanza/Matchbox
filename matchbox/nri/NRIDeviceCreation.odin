// © 2021 NVIDIA Corporation

// Goal: device creation
package NRI

import "core:c"

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_DEVICE_CREATION_H :: 1

Message :: enum u8 {
	INFO    = 0,
	WARNING = 1,
	ERROR   = 2,
	MAX_NUM = 3,
}

DeviceLostInfoLevel :: enum u8 {
	NONE    = 0,
	BASIC   = 1,
	VERBOSE = 2,
	MAX_NUM = 3,
}

DeviceLostDump :: struct {
	data: rawptr, // opaque backend-specific binary data, NRI-owned and valid until device destruction
	size: u64,    // bytes, 0 if "data" is NULL
}

// Callbacks must be thread safe
AllocationCallbacks :: struct {
	Allocate:                           proc "c" (userArg: rawptr, size: c.size_t, alignment: c.size_t) -> rawptr,
	Reallocate:                         proc "c" (userArg: rawptr, memory: rawptr, size: c.size_t, alignment: c.size_t) -> rawptr,
	Free:                               proc "c" (userArg: rawptr, memory: rawptr),
	userArg:                            rawptr,
	disable3rdPartyAllocationCallbacks: bool, // to use "AllocationCallbacks" only for NRI needs
}

CallbackInterface :: struct {
	MessageCallback: proc "c" (messageType: Message, file: cstring, line: u32, message: cstring, userArg: rawptr),
	AbortExecution:  proc "c" (userArg: rawptr), // called when reporting a positive "Result"
	userArg:         rawptr,
}

// Use largest offset for the resource type planned to be used as an unbounded array
VKBindingOffsets :: struct {
	sRegister: u32, // samplers
	tRegister: u32, // shader resources, including acceleration structures (SRVs)
	bRegister: u32, // constant buffers
	uRegister: u32, // storage shader resources (UAVs)
}

VKExtensions :: struct {
	instanceExtensions:   [^]cstring,
	instanceExtensionNum: u32,
	deviceExtensions:     [^]cstring,
	deviceExtensionNum:   u32,
}

// A collection of queues of the same type
QueueFamilyDesc :: struct {
	queuePriorities: [^]f32, // "queueNum" entries in range [-1; 1] (low < 0, normal = 0, high > 0, D3D12: low == normal)
	queueNum:        u32,
	queueType:       QueueType,
}

// D3D12: process-global settings affect all subsequently created D3D12 devices; later NRI device creation does not disable them
DeviceCreationDesc :: struct {
	graphicsAPI:         GraphicsAPI,
	robustness:          Robustness,
	deviceLostInfoLevel: DeviceLostInfoLevel, // D3D12: process-global
	adapterDesc:         ^AdapterDesc,
	callbackInterface:   CallbackInterface,
	allocationCallbacks: AllocationCallbacks,

	// One "GRAPHICS" queue is created by default
	queueFamilies:  [^]QueueFamilyDesc,
	queueFamilyNum: u32, // put "GRAPHICS" queue at the beginning of the list

	// D3D specific
	d3dShaderExtRegister: u32, // vendor specific shader extensions (default is "NRI_SHADER_EXT_REGISTER", space is always "0")
	d3dZeroBufferSize:    u32, // no "memset" functionality in D3D, "CmdZeroBuffer" implemented via a bunch of copies (4 Mb by default)

	// Directory holding "D3D12Core.dll" of the Agility SDK NRI was built against:
	// - useful for hosts that cannot export "D3D12SDKVersion" / "D3D12SDKPath" (managed runtimes, plugins)
	// - process-global: NULL keeps the current SDK selection, including a previously supplied custom path
	// - existing global configuration is preserved; switching to a different runtime fails while incompatible devices remain alive
	// - may be silently ignored if not supported
	d3d12AgilitySdkPath: cstring,

	// Vulkan specific
	vkBindingOffsets:         VKBindingOffsets,
	vkExtensions:             VKExtensions, // to enable
	vkInstanceCreateInfoNext: rawptr,       // appended to "VkInstanceCreateInfo::pNext" after NRI's "VkDebugUtilsMessengerCreateInfoEXT" and "VkValidationFeaturesEXT" (i.e. "VkLayerSettingsCreateInfoEXT")

	// Switches (disabled by default)
	enableNRIValidation:               bool, // embedded validation layer, checks for NRI specifics
	enableGraphicsAPIValidation:       bool, // GAPI-provided validation layer (D3D12: process-global; METAL: ignored, set "MTL_DEBUG_LAYER=1" instead)
	enableD3D11CommandBufferEmulation: bool, // enable? but why? (auto-enabled if deferred contexts are not supported)
	enableD3D12RayTracingValidation:   bool, // slow but useful, can only be enabled if envvar "NV_ALLOW_RAYTRACING_VALIDATION" is set to "1"
	enableD3D12GpuBasedValidation:     bool, // D3D12: "ID3D12Debug1::SetEnableGPUBasedValidation" (slow, process-global, requires "enableGraphicsAPIValidation")
	enableMemoryZeroInitialization:    bool, // page-clears are fast, but memory is not cleared by default in VK

	// Switches (enabled by default)
	disableVKRayTracing:          bool, // to save CPU memory in some implementations
	disableD3D12EnhancedBarriers: bool, // even if AgilitySDK is in use, some apps still use legacy barriers. It can be important for integrations
	disableD3D12BreakOnError:     bool, // D3D12: don't "SetBreakOnSeverity" for "ERROR" and "CORRUPTION" (messages still go through "CallbackInterface", if supported)
}

@(default_calling_convention="c", link_prefix="nri")
foreign lib {
	// if "adapterDescs == NULL", then "adapterDescNum" is set to the number of adapters
	// else "adapterDescNum" must be set to number of elements in "adapterDescs"
	// "desiredGraphicsAPIs" selects backends to probe, not adapters to return; "ALL" probes every enabled backend
	// Adapter properties can differ depending on the probed backends
	EnumerateAdapters :: proc(adapterDescs: [^]AdapterDesc, adapterDescNum: ^u32, desiredGraphicsAPIs: GraphicsAPI) -> Result ---
	CreateDevice      :: proc(deviceCreationDesc: ^DeviceCreationDesc, device: ^^Device) -> Result ---
	DestroyDevice     :: proc(device: ^Device) ---

	// It's global state for D3D, not needed for VK because validation is tied to the logical device
	ReportLiveObjects :: proc() ---

	// Reports backend-specific device lost diagnostics and returns a binary dump (if available), "device" must be in a lost state (see "DEVICE_LOST")
	ReportDeviceLostInfo :: proc(device: ^Device, deviceLostDump: ^DeviceLostDump) -> Result ---
}


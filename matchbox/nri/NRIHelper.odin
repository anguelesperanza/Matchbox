// © 2021 NVIDIA Corporation

// Goal: utilities
package NRI

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_HELPER_H :: 1

VideoMemoryInfo :: struct {
	budgetSize: u64, // the OS-provided video memory budget. If "usageSize" > "budgetSize", the application may incur stuttering or performance penalties
	usageSize:  u64, // specifies the application’s current video memory usage
}

TextureSubresourceUploadDesc :: struct {
	slices:     [^]u8,
	sliceNum:   u32,
	rowPitch:   u32,
	slicePitch: u32,
}

TextureUploadDesc :: struct {
	subresources: [^]TextureSubresourceUploadDesc, // if provided, must include ALL subresources = layerNum * mipNum
	texture:      ^Texture,
	after:        AccessLayoutStage,
	planes:       PlaneBits,
}

BufferUploadDesc :: struct {
	data:   rawptr, // if provided, must be data for the whole buffer
	buffer: ^Buffer,
	after:  AccessStage,
}

ResourceGroupDesc :: struct {
	memoryLocation:      MemoryLocation,
	textures:            [^]^Texture,
	textureNum:          u32,
	buffers:             [^]^Buffer,
	bufferNum:           u32,
	preferredMemorySize: u64,  // desired chunk size (but can be greater if a resource doesn't fit), 256 Mb if 0
	residencyPriority:   f32,  // [-1; 1]: low < 0, normal = 0, high > 0
	vma:                 bool, // memory allocation goes through "AMD Virtual Memory Allocator"
}

FormatProps :: struct {
	name:         cstring, // format name
	format:       Format,  // self
	redBits:      u8,      // R (or depth) bits
	greenBits:    u8,      // G (or stencil) bits (0 if channels < 2)
	blueBits:     u8,      // B bits (0 if channels < 3)
	alphaBits:    u8,      // A (or shared exponent) bits (0 if channels < 4)
	stride:       u8,      // block size in bytes
	blockWidth:   u8,      // 1 for plain formats, >1 for compressed
	blockHeight:  u8,      // 1 for plain formats, >1 for compressed
	isBgr:        bool,    // reversed channels (RGBA => BGRA)
	isCompressed: bool,    // block-compressed format
	isDepth:      bool,    // has depth component
	isExpShared:  bool,    // shared exponent in alpha channel
	isFloat:      bool,    // floating point
	isPacked:     bool,    // 16- or 32- bit packed
	isInteger:    bool,    // integer
	isNorm:       bool,    // [0; 1] normalized
	isSigned:     bool,    // signed
	isSrgb:       bool,    // sRGB
	isStencil:    bool,    // has stencil component
}

// Threadsafe: yes
HelperInterface :: struct {
	// Optimized memory allocation for a group of resources
	CalculateAllocationNumber: proc "c" (device: ^Device, resourceGroupDesc: ^ResourceGroupDesc) -> u32,
	AllocateAndBindMemory:     proc "c" (device: ^Device, resourceGroupDesc: ^ResourceGroupDesc, allocations: [^]^Memory) -> Result, // "allocations" must have entries >= returned by "CalculateAllocationNumber"

	// Populate resources with data (not for streaming!)
	UploadData: proc "c" (queue: ^Queue, textureUploadDescs: [^]TextureUploadDesc, textureUploadDescNum: u32, bufferUploadDescs: [^]BufferUploadDesc, bufferUploadDescNum: u32) -> Result,

	// Information about video memory
	QueryVideoMemoryInfo: proc "c" (device: ^Device, memoryLocation: MemoryLocation, videoMemoryInfo: ^VideoMemoryInfo) -> Result,
}

// A convenient way to fit pipeline layout settings into the device limits, respecting various restrictions
PipelineLayoutSettingsDesc :: struct {
	descriptorSetNum:                   u32,
	descriptorRangeNum:                 u32,
	rootConstantSize:                   u32,
	rootDescriptorNum:                  u32,
	rootSamplerNum:                     u32,
	preferRootDescriptorsOverConstants: bool,
	useDescriptorHeap:                  bool, // uses "DeviceDesc::descriptorHeap" limits and fits descriptor sets and ranges to 0

	// D3D12 only (see "NRI.hlsl" for more details)
	enableD3D12DrawParametersEmulation: bool,
	enableD3D12DrawIndexEmulation:      bool,
}

@(default_calling_convention="c", link_prefix="nri")
foreign lib {
	// Format utilities
	ConvertDXGIFormatToNRI :: proc(dxgiFormat: u32) -> Format --- // returns best-matched typed format for "TYPELESS"
	ConvertVKFormatToNRI   :: proc(vkFormat: u32) -> Format ---
	ConvertNRIFormatToDXGI :: proc(format: Format) -> u32 ---
	ConvertNRIFormatToVK   :: proc(format: Format) -> u32 ---
	GetFormatProps         :: proc(format: Format) -> [^]FormatProps ---

	// Strings
	GetGraphicsAPIString                      :: proc(graphicsAPI: GraphicsAPI) -> cstring ---
	FitPipelineLayoutSettingsIntoDeviceLimits :: proc(deviceDesc: ^DeviceDesc, pipelineLayoutSettingsDesc: ^PipelineLayoutSettingsDesc) -> PipelineLayoutSettingsDesc ---
}


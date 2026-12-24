// © 2026 NVIDIA Corporation

// Goal: wrapping native Metal objects into NRI objects
package NRI

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_WRAPPER_METAL_H :: 1

// A collection of queues of the same type
QueueFamilyMetalDesc :: struct {
	mtl4Queues: ^rawptr, // MTL4::CommandQueue*, if not provided, will be created
	queueNum:   u32,
	queueType:  QueueType,
}

DeviceCreationMetalDesc :: struct {
	mtlDevice:           rawptr, // MTL::Device*
	queueFamilies:       ^QueueFamilyMetalDesc,
	queueFamilyNum:      u32,
	callbackInterface:   CallbackInterface,
	allocationCallbacks: AllocationCallbacks,

	// Switches (disabled by default)
	enableNRIValidation:            bool,
	enableMemoryZeroInitialization: bool, // Metal memory is always zero-initialized
}

BufferMetalDesc :: struct {
	mtlBuffer: rawptr,     // MTL::Buffer*
	desc:      BufferDesc, // complete NRI metadata for the native buffer
}

TextureMetalDesc :: struct {
	mtlTexture: rawptr,      // MTL::Texture*
	desc:       TextureDesc, // complete NRI metadata for the native texture
}

FenceMetalDesc :: struct {
	mtlSharedEvent: rawptr, // MTL::SharedEvent*
}

// Threadsafe: yes
WrapperMetalInterface :: struct {
	CreateBufferMetal:  proc "c" (device: ^Device, bufferMetalDesc: ^BufferMetalDesc, buffer: ^^Buffer) -> Result,
	CreateTextureMetal: proc "c" (device: ^Device, textureMetalDesc: ^TextureMetalDesc, texture: ^^Texture) -> Result,
	CreateFenceMetal:   proc "c" (device: ^Device, fenceMetalDesc: ^FenceMetalDesc, fence: ^^Fence) -> Result,

	// Converter root signature of a pipeline layout as "metal-shaderconverter --root-signature" JSON (null-terminated, "size" includes the terminator).
	// Requires "shaderBytecodeDXIL", otherwise "size" is set to 0 if "json" is NULL, or "UNSUPPORTED" is returned
	GetRootSignatureMetal: proc "c" (pipelineLayout: ^PipelineLayout, json: cstring, size: ^u64) -> Result,
}

@(default_calling_convention="c", link_prefix="nri")
foreign lib {
	CreateDeviceFromMetalDevice :: proc(deviceDesc: ^DeviceCreationMetalDesc, device: ^^Device) -> Result ---
}


// © 2025 NVIDIA Corporation

// Goal: ImGui rendering
package NRI

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_IMGUI_H :: 1

ImDrawList    :: struct {}
ImTextureData :: struct {}
Imgui         :: struct {}

ImguiDesc :: struct {
	descriptorPoolSize: u32, // upper bound of textures used by Imgui for drawing across all threads: {number of queued frames} * {number of "CmdDrawImgui" calls} * (1 + {"drawList->AddImage*" calls})
}

CopyImguiDataDesc :: struct {
	drawLists:   [^]^ImDrawList,    // ImDrawData::CmdLists.Data
	drawListNum: u32,               // ImDrawData::CmdLists.Size
	textures:    [^]^ImTextureData, // ImDrawData::Textures->Data (same as "ImGui::GetPlatformIO().Textures.Data")
	textureNum:  u32,               // ImDrawData::Textures->Size (same as "ImGui::GetPlatformIO().Textures.Size")
}

DrawImguiDesc :: struct {
	displaySize:      Dim2_t, // ImDrawData::DisplaySize
	hdrScale:         f32,    // SDR intensity in HDR mode (1 by default)
	attachmentFormat: Format, // destination attachment (render target) format
	linearColor:      bool,   // apply de-gamma to vertex colors (needed for sRGB attachments and HDR)
}

// Read-only input for "CmdDrawImgui"
ImguiRenderData :: struct {
	imgui:             ^Imgui,       // producing instance
	drawCommands:      rawptr,       // in transient Streamer host data
	vertices:          BufferOffset, // in transient Streamer buffer
	indexBufferOffset: u64,          // in "vertices.buffer"
	drawCmdNum:        u32,
}

// Threadsafe: yes, if command buffers are externally synchronized and Streamer thread safety is enabled (or provided externally).
// Access to shared "ImTextureData" is internally synchronized.
ImguiInterface :: struct {
	CreateImgui:  proc "c" (device: ^Device, imguiDesc: ^ImguiDesc, imgui: ^^Imgui) -> Result,
	DestroyImgui: proc "c" (imgui: ^Imgui),

	// Command buffer
	// {
	// Copy
	CmdCopyImguiData: proc "c" (commandBuffer: ^CommandBuffer, streamer: ^Streamer, imgui: ^Imgui, copyImguiDataDesc: ^CopyImguiDataDesc, imguiRenderData: ^ImguiRenderData),

	// Draw (changes descriptor pool, pipeline layout and pipeline, barriers are externally controlled)
	CmdDrawImgui: proc "c" (commandBuffer: ^CommandBuffer, imguiRenderData: ^ImguiRenderData, drawImguiDesc: ^DrawImguiDesc),
}


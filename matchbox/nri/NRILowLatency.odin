// © 2024 NVIDIA Corporation

// Goal: minimizing latency between input sampling and frame presentation
package NRI

// MATCHBOX PATCH: static libraries built by development/build_nri.ps1 from NRI 06ff6f6, one folder per target.
when ODIN_OS == .Windows && ODIN_ARCH == .amd64 {
	foreign import lib {"lib/windows/NRI.lib", "lib/windows/NRI_D3D12.lib", "lib/windows/NRI_D3D11.lib", "lib/windows/NRI_VK.lib", "lib/windows/NRI_Validation.lib", "lib/windows/NRI_NONE.lib", "lib/windows/NRI_Shared.lib", "system:dxgi.lib", "system:dxguid.lib", "system:d3d12.lib", "system:d3d11.lib", "system:User32.lib"}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {"lib/android/libNRI.a", "lib/android/libNRI_VK.a", "lib/android/libNRI_Validation.a", "lib/android/libNRI_NONE.a", "lib/android/libNRI_Shared.a", "system:c++_static", "system:c++abi", "system:log", "system:dl", "system:m", "system:android"}
} else do #panic("NRI is built for Windows x64 and Android arm64 only")

NRI_LOW_LATENCY_H :: 1

// us = microseconds
LatencyMarker :: enum u8 {
	// us = microseconds
	SIMULATION_START    = 0, // Should be called:

	// us = microseconds
	SIMULATION_END      = 1, // Should be called:

	// us = microseconds
	RENDER_SUBMIT_START = 2, // Should be called:

	// us = microseconds
	RENDER_SUBMIT_END   = 3, // Should be called:

	// us = microseconds
	INPUT_SAMPLE        = 6, // Should be called:

	// us = microseconds
	MAX_NUM             = 7, // Should be called:
} // Should be called:

LatencySleepMode :: struct {
	minIntervalUs:   u32,  // minimum allowed frame interval (0 - no frame rate limit)
	lowLatencyMode:  bool, // low latency mode enablement
	lowLatencyBoost: bool, // hint to increase performance to provide additional latency savings at a cost of increased power consumption
}

LatencyReport :: struct {
	inputSampleTimeUs:        u64, // when "INPUT_SAMPLE" marker is set
	simulationStartTimeUs:    u64, // when "SIMULATION_START" marker is set
	simulationEndTimeUs:      u64, // when "SIMULATION_END" marker is set
	renderSubmitStartTimeUs:  u64, // when "RENDER_SUBMIT_START" marker is set
	renderSubmitEndTimeUs:    u64, // when "RENDER_SUBMIT_END" marker is set
	presentStartTimeUs:       u64, // right before "Present"
	presentEndTimeUs:         u64, // right after "Present"
	driverStartTimeUs:        u64, // when the first "QueueSubmitTrackable" is called
	driverEndTimeUs:          u64, // when the final "QueueSubmitTrackable" hands off from the driver
	osRenderQueueStartTimeUs: u64,
	osRenderQueueEndTimeUs:   u64,
	gpuRenderStartTimeUs:     u64, // when the first submission reaches the GPU
	gpuRenderEndTimeUs:       u64, // when the final submission finishes on the GPU
} // The time stamp written:

// Multi-swapchain is supported only by VK
// "QueueSubmitDesc::swapChain" must be used to associate work submissions with a low latency swap chain
// "presentId" must be non-zero and match the value passed to "QueueSubmit" and "QueuePresent" for the frame
// Threadsafe: yes
LowLatencyInterface :: struct {
	SetLatencySleepMode: proc "c" (swapChain: ^SwapChain, latencySleepMode: ^LatencySleepMode) -> Result,
	SetLatencyMarker:    proc "c" (swapChain: ^SwapChain, presentId: u64, latencyMarker: LatencyMarker) -> Result,
	LatencySleep:        proc "c" (swapChain: ^SwapChain, presentId: u64) -> Result, // call once before "INPUT_SAMPLE"
	GetLatencyReport:    proc "c" (swapChain: ^SwapChain, latencyReport: ^LatencyReport) -> Result,
}


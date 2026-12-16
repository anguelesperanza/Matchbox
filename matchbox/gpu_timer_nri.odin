#+build windows, linux:android

package matchbox

/*
	get_gpu_times on PC: a frame's CPU time, render_start to render_end by the clock, and its GPU time, from two timestamps the GPU
	writes as the frame's commands begin and end. The GPU's pair is copied into a read-back buffer of the frame's own slot and read when
	that slot is next used, which reuse_gpu_frame_slot already waits for, so asking never stalls: the answer is the newest frame the
	GPU has finished, MAX_GPU_FRAMES behind the one being drawn. Not by reading the queries the same frame, which would wait for the GPU
	every frame and take away the overlap the slots are there for
*/

import "core:time"

import nri "nri"

/*What the timing keeps, under mbi.gpu.timer*/
@(private)
Gpu_Timer :: struct {
	queries: ^nri.QueryPool, // two timestamps a frame slot: its start and its end; nil where the device has no timestamps
	readback: ^nri.Buffer, // where each slot's pair is copied, 16 bytes a slot
	ticks_per_second: f64,
	timed: [MAX_GPU_FRAMES]bool, // the slot's last frame wrote its pair, so the slot's next use reads it
	cpu_start: time.Tick,
	last: [2]f32, // milliseconds: the last render_start to render_end, and the newest finished frame's GPU time
}

@(private)
create_gpu_timer :: proc() {
	gpu := &mbi.gpu
	description := gpu.core.GetDeviceDesc(gpu.device)
	if !description.features.timestamp || description.other.timestampFrequencyHz == 0 do return
	if gpu.core.CreateQueryPool(gpu.device, &{queryType = .TIMESTAMP, capacity = 2 * MAX_GPU_FRAMES}, &gpu.timer.queries) != .SUCCESS {
		gpu.timer.queries = nil
		return
	}
	buffer := nri.BufferDesc{size = 16 * MAX_GPU_FRAMES}
	ensure(gpu.core.CreatePlacedBuffer(gpu.device, nil, u64(nri.MemoryLocation.HOST_READBACK), &buffer, &gpu.timer.readback) == .SUCCESS, "Create timestamp read-back buffer failed")
	gpu.timer.ticks_per_second = f64(description.other.timestampFrequencyHz)
}

@(private)
destroy_gpu_timer :: proc() {
	gpu := &mbi.gpu
	if gpu.timer.readback != nil do gpu.core.DestroyBuffer(gpu.timer.readback)
	if gpu.timer.queries != nil do gpu.core.DestroyQueryPool(gpu.timer.queries)
	gpu.timer = {}
}

/*begin_gpu_recording's, outside any pass: the frame's start timestamp. The slot's pair is reset first, as Vulkan wants before a write*/
@(private)
record_gpu_frame_start_time :: proc() {
	gpu := &mbi.gpu
	gpu.timer.cpu_start = time.tick_now()
	if gpu.timer.queries == nil do return
	slot := u32(gpu.frame_index % MAX_GPU_FRAMES)
	gpu.core.CmdResetQueries(gpu.recording.command_buffer, gpu.timer.queries, slot * 2, 2)
	gpu.core.CmdEndQuery(gpu.recording.command_buffer, gpu.timer.queries, slot * 2)
}

/*The frame's end timestamp, once its last pass has ended, and the pair copied where the slot's next use reads it*/
@(private)
record_gpu_frame_end_time :: proc(command_buffer: ^nri.CommandBuffer) {
	gpu := &mbi.gpu
	gpu.timer.last[0] = f32(time.duration_milliseconds(time.tick_since(gpu.timer.cpu_start)))
	if gpu.timer.queries == nil do return
	slot := u32(gpu.frame_index % MAX_GPU_FRAMES)
	gpu.core.CmdEndQuery(command_buffer, gpu.timer.queries, slot * 2 + 1)
	gpu.core.CmdCopyQueries(command_buffer, gpu.timer.queries, slot * 2, 2, gpu.timer.readback, u64(slot) * 16)
	gpu.timer.timed[slot] = true
}

/*reuse_gpu_frame_slot's, once the GPU is done with the slot's last frame: that frame's GPU time, if it was timed*/
@(private)
read_gpu_frame_time :: proc() {
	gpu := &mbi.gpu
	slot := gpu.frame_index % MAX_GPU_FRAMES
	if !gpu.timer.timed[slot] do return
	gpu.timer.timed[slot] = false
	pair := (^[2]u64)(gpu.core.MapBuffer(gpu.timer.readback, slot * 16, 16))
	if pair == nil do return
	start, end := pair[0], pair[1]
	gpu.core.UnmapBuffer(gpu.timer.readback)
	if end > start do gpu.timer.last[1] = f32(f64(end - start) / gpu.timer.ticks_per_second * 1000)
}

/*
	A recent frame's cost in milliseconds: {the CPU's time from render_start to render_end, the GPU's time to draw the newest frame
	it has finished}. The GPU's is a frame or two behind, so it never waits for the GPU; {0, 0} before the first frames are done, and
	the GPU's stays 0 on a device that cannot time (NRI reports no timestamps). It tells a frame bound by pixels (the GPU time falls
	when set_internal_resolution lowers them) from one bound by the game's own work
*/
get_gpu_times :: proc() -> [2]f32 {
	return mbi.gpu.timer.last
}

package matchbox

/*
	graphics_api
	============
	Which graphics API the PC draws with. Left alone, init starts D3D12, and D3D11 when D3D12 will not start (an old
	driver, or a machine without D3D12): a game that never asks still runs on the widest range of PCs.
	set_graphics_api forces one, for a game that wants Vulkan, or for checking a backend: a forced API that will not
	start stops init with a message rather than quietly falling back, since a check that silently ran on another API
	would check nothing.

	These are what NRI supports on Windows. Its other backends are Metal (Apple only) and WebGPU (not built), so they
	have no value here. The 3DS and the Vita each have one API, and ignore this.
*/

Graphics_Api :: enum {
	D3D12,
	D3D11,
	VULKAN,
}

/*Forces the PC to draw with `api`. Call it before init*/
set_graphics_api :: proc(api:Graphics_Api) {
	ensure(!mbi.is_running, "set_graphics_api is called before init: the API is chosen once, when the window opens")
	mbi.graphics_api = api
}

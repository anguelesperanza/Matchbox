package matchbox

/*
	target
	======
	Determines what target backend is built
*/


VITA :: #config(MATCHBOX_VITA, false)

/*
	The PC's move from D3D11 to NRI (docs/nri_port_plan.md), one phase at a time. Off, the PC draws through D3D11 as it
	always has; `-define:MATCHBOX_NRI=true` builds the NRI path instead (gpu_windows.odin), which can only clear and
	present until the draw path arrives (N4). It goes when the port is done (N7): NRI becomes the only path
*/
NRI :: #config(MATCHBOX_NRI, false)

#assert(!(VITA && ODIN_MICROARCH_STRING == "mpcore"), "Vita build with the 3DS microarch")
#assert(!(!VITA && ODIN_MICROARCH_STRING == "cortex-a9"), "3DS build with the Vita microarch: pass -define:MATCHBOX_VITA=true")

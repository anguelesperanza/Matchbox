#+build freestanding
package physics_check

import mb "../../matchbox"

/*The consoles' own clocks: Matchbox tells the time once a frame, and a step is timed inside one*/
when mb.VITA {
	foreign import kernel "system:SceLibKernel_stub"
	foreign kernel {
		sceKernelGetProcessTimeWide :: proc "c" () -> u64 ---
	}

	read_microseconds :: proc() -> u64 {
		return sceKernelGetProcessTimeWide()
	}
} else {
	foreign import ctru "system:ctru"
	foreign ctru {
		svcGetSystemTick :: proc "c" () -> u64 ---
	}

	/*The tick runs at 268 MHz whichever speed the processor is at*/
	read_microseconds :: proc() -> u64 {
		return svcGetSystemTick() * 1000 / 268111
	}
}

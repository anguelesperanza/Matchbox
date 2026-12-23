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

	set_fast_clock :: proc(fast:bool) -> int {
		return 1
	}
} else {
	foreign import ctru "system:ctru"
	foreign ctru {
		svcGetSystemTick :: proc "c" () -> u64 ---
		osSetSpeedupEnable :: proc "c" (enable:bool) ---
		APT_CheckNew3DS :: proc "c" (is_new:^bool) -> i32 ---
	}

	/*The tick runs at 268 MHz whichever speed the processor is at*/
	read_microseconds :: proc() -> u64 {
		return svcGetSystemTick() * 1000 / 268111
	}

	/*A New 3DS runs at 268 MHz, as an old one, until a program asks for its 804*/
	set_fast_clock :: proc(fast:bool) -> int {
		osSetSpeedupEnable(fast)
		is_new:bool
		APT_CheckNew3DS(&is_new)
		return 2 if is_new else 1
	}
}

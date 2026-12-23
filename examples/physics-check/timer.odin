#+build !freestanding
package physics_check

import "core:time"

read_microseconds :: proc() -> u64 {
	return u64(time.tick_now()._nsec / 1000)
}

/*How many processor speeds there are to measure; only a New 3DS has two*/
set_fast_clock :: proc(fast:bool) -> int {
	return 1
}

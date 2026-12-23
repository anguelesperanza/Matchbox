#+build !freestanding
package physics_check

import "core:time"

read_microseconds :: proc() -> u64 {
	return u64(time.tick_now()._nsec / 1000)
}

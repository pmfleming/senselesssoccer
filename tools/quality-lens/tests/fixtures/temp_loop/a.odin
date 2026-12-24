package temp_loop

import "core:fmt"
import "core:strings"

running: bool

label :: proc(n: int) -> string {
	return fmt.tprintf("%d", n)
}

draw :: proc(n: int) {
	fmt.println(label(n))
}

main :: proc() {
	for running { // want: odin.memory.temp-allocator-in-main-loop
		draw(1)
	}
	for !running && draw_one() { // want: odin.memory.temp-allocator-in-main-loop
		_ = strings.clone("x", context.temp_allocator)
	}
	for i := 0; i < 3; i += 1 do draw(i) // bounded
	n := 3
	for n > 0 { // counts down
		draw(n)
		n -= 1
	}
	for running { // allocates nothing
		n += 1
	}
}

draw_one :: proc() -> bool {
	return true
}

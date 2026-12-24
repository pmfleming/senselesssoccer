package temp_loop_clean

import "base:runtime"
import "core:fmt"

running: bool

end_frame :: proc() {
	free_all(context.temp_allocator)
}

main :: proc() {
	for running {
		fmt.println(fmt.tprint(1))
		free_all(context.temp_allocator)
	}
	for running {
		fmt.println(fmt.tprint(1))
		end_frame()
	}
	for running {
		runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
		fmt.println(fmt.tprint(1))
	}
	for running {
		for running do fmt.println(fmt.tprint(1)) // the outer loop frees
		free_all(context.temp_allocator)
	}
}

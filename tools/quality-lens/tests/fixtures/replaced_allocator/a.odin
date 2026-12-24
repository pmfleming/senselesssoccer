package replaced_allocator

import "core:mem/virtual"

Command :: struct {
	run: proc(n: int) -> int,
}

through_a_table :: proc(n: int) -> int {
	scratch := make([]int, n)
	return scratch[0]
}

@(rodata)
COMMANDS := [?]Command{{run = through_a_table}}

main :: proc() {
	arena: virtual.Arena
	context.allocator = virtual.arena_allocator(&arena)
	work()
	virtual.arena_destroy(&arena)
}

work :: proc() {
	scratch := make([]int, 4)
	scratch[0] = 1
}

// Nothing that installs an allocator calls this.
separate :: proc() -> int {
	scratch := make([]int, 4) // want: odin.memory.unfreed-local
	return scratch[0]
}

// Passing on the caller's allocator leaves the duty to free.
passed_on :: proc(allocator := context.allocator) -> int {
	context.allocator = allocator
	scratch := make([]int, 4) // want: odin.memory.unfreed-local
	return scratch[0]
}

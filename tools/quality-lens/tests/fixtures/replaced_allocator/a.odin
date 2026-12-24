package replaced_allocator

import "core:mem/virtual"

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

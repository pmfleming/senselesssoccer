package source_fixture

// Read by the tests of `oplens advise`, never compiled into anything.

import "core:fmt"

Game :: struct { cells: []int, names: [dynamic]string }

run :: proc(g: ^Game) {
	start := make([]int, 10) // before the loop: fine
	defer delete(start)
	for {
		tick(g)
		resize(g)
		text := fmt.tprintf("%d", len(g.cells))
		scratch := make([]u8, len(text), context.temp_allocator) // fine
		_ = scratch
		each := new(int) // every frame
		free(each)
		free_all(context.temp_allocator)
	}
}

tick :: proc(g: ^Game) {
	if len(g.cells) != 5 {
		g.cells = make([]int, 5) // guarded
	}
}

resize :: proc(g: ^Game) {
	if len(g.cells) == 5 do return
	g.cells = make([]int, 5) // guarded too
}

leaky :: proc(g: ^Game) {
	for do append(&g.names, fmt.tprint("x"))
}

unrelated :: proc() -> []int {
	return make([]int, 3) // not on the frame's path
}

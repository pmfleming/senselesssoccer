package globals

import "core:fmt"

Kind :: enum {
	A,
	B,
}

NAMES := [Kind]string { // want: odin.state.global-never-written
	.A = "a",
	.B = "b",
}

OFFSETS := [][2]int{{0, -1}, {1, 0}} // want: odin.state.global-never-written

@(rodata)
FIXED := [2]int{1, 2}

counter: int // want: odin.state.mutable-global
table := [2]int{1, 2} // want: odin.state.mutable-global
shared := [2]int{1, 2} // want: odin.state.mutable-global
by_reference := [2]int{1, 2} // want: odin.state.mutable-global
seeded := seed() // set at start-up, @(rodata) is impossible
unset: int
LIMIT :: 3

@(private = "file")
hidden := [2]int{3, 4} // want: odin.state.global-never-written

seed :: proc "contextless" () -> int {
	return 4
}

fill :: proc(values: []int) {
	values[0] = 1
}

main :: proc() {
	counter += 1
	table[0] = counter
	fill(shared[:])
	for &value in by_reference do value += 1
	pointer := &by_reference
	pointer[0] = 1
	fmt.println(NAMES[.A], OFFSETS[0], FIXED[counter], seeded, unset, hidden[1], LIMIT)
	NAMES := 3 // a local of the same name
	NAMES += 1
}

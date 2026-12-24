package defer_result

import "core:os"

State :: struct {
	failure: string,
	items:   [dynamic]int,
}

counter: int // want: odin.state.mutable-global

count :: proc() {
	counter += 1
}

inner_scope :: proc() -> (x: int) {
	for i in 0 ..< 3 {
		if x > 0 do return
		defer {
			count()
			x = i
		}
	}
	return
}

in_block :: proc() -> (x: int, ok: bool) {
	defer {
		count()
		x = 9 // want: odin.reliability.defer-changes-result
	}
	return 1, true
}

conditional :: proc(path: string) -> (state: State) {
	err := os.remove(path)
	defer if err != nil do state.failure = "lost" // want: odin.reliability.defer-changes-result
	return
}

element :: proc() -> (values: [2]int) {
	defer {
		values[0] = 9 // want: odin.reliability.defer-changes-result
	}
	return
}

through_reference :: proc(out: ^State) -> (made: ^State, values: []int) {
	made, values = out, out.items[:]
	defer {
		made.failure = "kept"
		values[0] = 1
		out.failure = "kept"
	}
	return
}

local :: proc(input: int) -> (x: int) {
	count := input
	defer {
		count += 1
		x := 3 // another variable
		x += count
	}
	x = 1
	return
}

undo_on_error :: proc() -> (x: int, err: os.Error) {
	defer if err != nil do os.exit(x) // only reads
	err = os.remove("x")
	return
}

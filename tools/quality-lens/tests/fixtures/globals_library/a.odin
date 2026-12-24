package globals_library

// Another program could write to this one.
TABLE := [2]int{1, 2}

@(private)
PRIVATE_TABLE := [2]int{1, 2} // want: odin.state.global-never-written

get :: proc(i: int) -> int {
	return TABLE[i] + PRIVATE_TABLE[i]
}

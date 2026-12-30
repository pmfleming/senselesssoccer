package main

import "core:testing"

self_test :: proc() -> bool {
	w := World{limit = 5}
	step(&w)
	return w.score == 1
}

@(test)
counts_up :: proc(t: ^testing.T) {
	w := World{limit = only_tested}
	step(&w)
	testing.expect_value(t, w.score, 1)
}

@(test)
counts_up_again :: proc(t: ^testing.T) {
	w := World{limit = 7}
	w.score = 3
	step(&w)
	testing.expect_value(t, w.score, 4)
}

@(test)
starts_over :: proc(t: ^testing.T) {
	w := World{score = 9, limit = 8}
	step(&w)
	testing.expect_value(t, w.score, 0)
}

@(test)
only_runs :: proc(t: ^testing.T) {
	w := World{limit = 5}
	step(&w)
}

when false {
	@(test)
	never_built :: proc(t: ^testing.T) {
		testing.expect_value(t, 1, 2)
	}
}

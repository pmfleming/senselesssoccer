package test_check

import "core:log"
import "core:testing"

helper :: proc(t: ^testing.T) {
	testing.expect(t, true)
}

unrelated :: proc() {}

@(test)
nothing :: proc(t: ^testing.T) { // want: odin.test.no-check
	unrelated()
}

@(test)
direct :: proc(t: ^testing.T) {
	testing.expect_value(t, 1, 1)
}

@(test)
through_helper :: proc(t: ^testing.T) {
	helper(t)
}

@(test)
through_log :: proc(t: ^testing.T) {
	if false do log.error("bad")
}

@(test)
through_assert :: proc(t: ^testing.T) {
	assert(true)
}

package gates_good

import "core:testing"

double :: proc(x: int) -> int {
	return x * 2
}

@(test)
doubles :: proc(t: ^testing.T) {
	testing.expect_value(t, double(2), 4)
}

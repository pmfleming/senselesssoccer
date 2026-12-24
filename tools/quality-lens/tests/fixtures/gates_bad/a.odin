package gates_bad

import "core:testing"

unused :: proc() {
}

shadow :: proc(x: int) -> int {
	x := x
	{   x := 2; _ = x }
	return x
}

@(test)
fails :: proc(t: ^testing.T) {
	leaked := new(int)
	testing.expect_value(t, shadow(leaked^), 4)
}

main :: proc() {
}

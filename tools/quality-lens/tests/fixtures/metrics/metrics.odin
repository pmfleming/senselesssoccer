package metrics

straight :: proc() -> int {
	return 1
}

branches :: proc(a, b: bool, c: int) -> int {
	if a && b { // +1 if, +1 &&
		return 1
	} else if a || b { // +1 else if, +1 ||
		return 2
	} else { // +1 cognitive only
		return 3
	}
}

nested :: proc(values: []int) -> (sum: int) {
	for v in values { // cognitive 1
		if v > 0 { // cognitive 2
			for i := 0; i < v; i += 1 { // cognitive 3
				sum += i
			}
		}
	}
	return
}

choices :: proc(n: int) -> int {
	switch n { // cognitive 1
	case 0, 1: return 0
	case 2: return n if n > 0 else 1 // cognitive 2, one deeper than the switch
	case:
	}
	return 2
}

outer :: proc() {
	inner :: proc(x: int) {
		if x > 0 do return
	}
	inner(1)
}

compile_time :: proc() -> int {
	when ODIN_DEBUG {
		return 1
	} else {
		return 2
	}
}

arrow :: proc(v: ^Vtable) {
	v->run(1 if v == nil else 2)
}

Vtable :: struct {
	run: proc(self: ^Vtable, x: int),
}

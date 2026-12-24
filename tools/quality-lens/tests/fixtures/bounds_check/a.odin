package bounds_check

whole :: proc(a: []int, i: int) -> int #no_bounds_check { // want: odin.safety.bounds-check-disabled
	return a[i]
}

part :: proc(a: []int, i: int) -> (sum: int) {
	#no_bounds_check { // want: odin.safety.bounds-check-disabled
		sum += a[i]
	}
	#bounds_check {
		sum += a[i]
	}
	return sum + a[0]
}

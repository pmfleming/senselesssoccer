package unimplemented_fixture

later :: proc() {
	unimplemented() // want: odin.reliability.unimplemented
}

checked :: proc(x: int) {
	assert(x > 0)
	if x > 5 do panic("too large")
}

Thing :: struct {
	unimplemented: proc(),
}

field :: proc(t: Thing) {
	t.unimplemented()
}

elsewhere :: proc() {
	when ODIN_OS == .Windows do unimplemented()
}

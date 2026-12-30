package main

foreign import libc "system:c"

foreign libc {
	time :: proc "c" (out: ^i64) -> i64 ---
}

now :: proc() -> i64 {
	return time(nil)
}

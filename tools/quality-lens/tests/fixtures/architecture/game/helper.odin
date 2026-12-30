package main

luck :: proc() -> int {
	return int(now() % 6)
}

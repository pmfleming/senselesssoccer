package main

import "core:fmt"

draw :: proc(w: ^World) {
	fmt.println(w.score)
}

main :: proc() {
	w: World
	step(&w)
}

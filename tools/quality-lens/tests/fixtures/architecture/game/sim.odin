package main

import "../ui" // want: architecture.sim-pure
import "../util"
import "core:os" // want: architecture.sim-pure

World :: struct {
	score: int,
}

step :: proc(w: ^World) {
	w.score = util.double(w.score)
	draw(w) // want: architecture.sim-pure
	ui.show()
	w.score += luck() // want: architecture.sim-pure
	_ = len(os.args)
}

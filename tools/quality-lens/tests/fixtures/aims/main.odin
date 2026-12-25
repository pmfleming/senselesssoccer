package main

import "core:os"

main :: proc() {
	if len(os.args) > 1 do os.exit(0 if self_test() else 1)
	world := World{limit = 3}
	step(&world)
	if world.score > 100 do tune(&world)
}

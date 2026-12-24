package exit_defer

import "core:fmt"
import "core:os"

close_window :: proc() {}

main :: proc() {
	if len(os.args) > 5 do os.exit(1) // nothing pending yet
	defer close_window()
	list := make([]int, 3)
	defer delete(list)
	for a in os.args {
		if a == "x" do os.exit(1) // want: odin.reliability.exit-skips-defer
	}
	{
		defer fmt.println("inner")
	}
	switch len(os.args) {
	case 1:
		defer fmt.println("case")
		if list[0] > 0 {
			os.exit(2) // want: odin.reliability.exit-skips-defer
		}
	}
}

only_memory :: proc() {
	list := make([]int, 3)
	defer delete(list)
	if list[0] > 0 do os.exit(1)
}

closed_scope :: proc(bad: bool) {
	{
		defer close_window()
	}
	if bad do os.exit(1)
}

exit :: proc(code: int) {}

own_exit :: proc(bad: bool) {
	defer close_window()
	if bad do exit(1)
}

package loop_fixture

// A stand-in game loop with known behaviour, used by the tests and by the
// check that disabled probes leave no trace.
//   loop FRAMES [spin-us] [alloc-every] [slow-every] [digest-salt]

import oplens "../../probe"
import "core:os"
import "core:strconv"
import "core:time"

arg :: proc(i, fallback: int) -> int {
	return strconv.parse_int(os.args[i]) or_else fallback if len(os.args) > i else fallback
}

spin :: proc(us: int) {
	start := time.tick_now()
	for time.tick_since(start) < time.Duration(us) * time.Microsecond {}
}

main :: proc() {
	oplens.begin()
	defer oplens.finish()
	counted := oplens.counted(context.allocator)
	context.allocator = counted if os.get_env("UNCOUNTED", context.allocator) == "" else context.allocator
	context.temp_allocator = oplens.counted_temp(context.temp_allocator)

	frames, us, alloc_every, slow_every := arg(1, 100), arg(2, 50), arg(3, 0), arg(4, 0)
	world := u64(arg(5, 0))
	oplens.note("grid", "80x24")
	for i in 0 ..< frames {
		oplens.frame()
		oplens.phase(.Wait)
		spin(100)
		oplens.phase(.Simulate)
		world = world * 6364136223846793005 + 1
		oplens.steps(1)
		oplens.phase(.Draw)
		spin(us * 20 if slow_every > 0 && i % slow_every == slow_every - 1 else us)
		if alloc_every > 0 && i % alloc_every == 0 do free(new([100]u8))
		_ = make([]u8, 10, context.temp_allocator)
		if os.get_env("UNCOUNTED", context.temp_allocator) == "" do oplens.dropped(0)
		oplens.phase(.Write)
		oplens.output(1000)
		oplens.delivered()
		free_all(context.temp_allocator)
	}
	oplens.digest(&world)
	if world == 12345 do os.exit(9)
}

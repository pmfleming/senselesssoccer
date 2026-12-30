/*
Probes for interactive Odin programs, read by the `oplens` command.

Everything here is compiled out unless the program is built with
`-define:OPLENS=true`. A build with probes stays silent unless the
environment names a log file in OPLENS_LOG, which `oplens` does.

	main :: proc() {
		oplens.begin()
		defer oplens.finish()
		context.allocator = oplens.counted(context.allocator)
		context.temp_allocator = oplens.counted_temp(context.temp_allocator)

		for running {
			oplens.frame()           // ends the previous frame, starts the next
			oplens.phase(.Wait);     wait_for_tick()
			oplens.phase(.Input);    read_input()
			oplens.phase(.Simulate); step(&game); oplens.steps(1)
			oplens.phase(.Draw);     draw(&game)
			oplens.phase(.Write);    oplens.output(len(buf)); flush()
		}
	}

Nothing is written, formatted or allocated between `begin` and `finish`: each
frame fills one record in a block reserved by `begin`. All calls belong on the
thread that runs the loop; only the allocation counters accept other threads.
*/
package oplens

import "base:runtime"

ENABLED :: #config(OPLENS, false)
MAX_FRAMES :: #config(OPLENS_MAX_FRAMES, 120_000)

LOG_VERSION :: 2

// Time is charged to exactly one phase at a time, so phases add up to the
// frame. Wait and Consume are idle time and do not count as work.
Phase :: enum u8 {
	Other,
	Wait,    // sleeping until the next tick is due
	Input,
	Simulate,
	Draw,
	Encode,
	Write,   // handing output to the kernel or graphics driver
	Consume, // waiting for the terminal to confirm that it read the output
}

// One completed frame, as written to the log.
Frame :: struct {
	start:       i64, // ns since begin
	phases:      [Phase]i64, // ns
	delivered:   i64, // ns from the start of work until all output was accepted, -1 unknown
	steps:       i64, // simulation steps
	dropped:     i64, // frames the program chose not to draw
	output:      i64, // bytes
	heap_allocs: i64, // allocations and growing resizes
	heap_bytes:  i64,
	temp_allocs: i64,
	temp_bytes:  i64,
	preempted:   i64, // involuntary context switches of this thread
	faults:      i64, // minor page faults of this thread
}

when ENABLED {
	begin :: proc() { _begin() }
	finish :: proc() { _finish() }

	frame :: proc() {
		state.heap.bypassed ||= context.allocator.data != &state.heap
		state.temp.bypassed ||= context.temp_allocator.data != &state.temp
		_frame()
	}
	phase :: proc "contextless" (p: Phase) { _phase(p) }
	steps :: proc "contextless" (n: int) { if state.on do state.current.steps += i64(n) }
	// Frames that were not drawn. Also call it with 0: a program that never calls it has not
	// said that none were.
	dropped :: proc "contextless" (n: int) { if state.on { state.current.dropped += i64(n); state.tells_dropped = true } }

	// Call when a frame's output is complete, before writing it.
	output :: proc "contextless" (bytes: int) { _output(bytes) }
	// Call whenever the queue of output became empty. Extra calls are harmless.
	delivered :: proc "contextless" () { _delivered() }

	// Adds state to the digest that proves two builds computed the same thing.
	// Padding bytes would make it unstable: pass fields, not padded structs.
	digest :: proc "contextless" (value: ^$T) { _digest(([^]u8)(value)[:size_of(T)]) }

	// A fact about the run, for example the size of the window.
	note :: proc(key, value: string) { _note(key, value) }

	counted :: proc(backing: runtime.Allocator) -> runtime.Allocator { return _counted(backing, &state.heap) }
	counted_temp :: proc(backing: runtime.Allocator) -> runtime.Allocator { return _counted(backing, &state.temp) }
} else {
	begin :: #force_inline proc "contextless" () {}
	finish :: #force_inline proc "contextless" () {}
	frame :: #force_inline proc "contextless" () {}
	phase :: #force_inline proc "contextless" (p: Phase) {}
	steps :: #force_inline proc "contextless" (n: int) {}
	dropped :: #force_inline proc "contextless" (n: int) {}
	output :: #force_inline proc "contextless" (bytes: int) {}
	delivered :: #force_inline proc "contextless" () {}
	digest :: #force_inline proc "contextless" (value: ^$T) {}
	note :: #force_inline proc "contextless" (key, value: string) {}
	counted :: #force_inline proc "contextless" (backing: runtime.Allocator) -> runtime.Allocator { return backing }
	counted_temp :: #force_inline proc "contextless" (backing: runtime.Allocator) -> runtime.Allocator { return backing }
}

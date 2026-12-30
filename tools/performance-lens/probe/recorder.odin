package oplens

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"

// The recording half of the package. Unused, and so not compiled, unless
// ENABLED.

MAX_SITES :: 64

// A place in the source that allocated during a frame after the warm-up.
@(private)
Site :: struct {
	loc:    runtime.Source_Code_Location,
	allocs: i64,
	bytes:  i64,
}

@(private)
Counter :: struct {
	backing: runtime.Allocator,
	bypassed: bool, // some frame began with another allocator in its context
	allocs:  i64,
	bytes:   i64,
	sites:   [MAX_SITES]Site,
}

@(private)
Usage :: struct { preempted, faults: i64 }

@(private)
state: struct {
	on:          bool,
	path:        string,
	origin:      i64,
	mark:        i64, // when the current phase started
	in_phase:    Phase,
	in_frame:    bool,
	work_start:  i64, // when the current frame stopped waiting, -1 before that
	current:     Frame,
	usage:       Usage,
	frames:      []Frame,
	count:       int,
	lost:        int,
	warmup:      int,
	awaiting:    int, // frame whose output is still queued, -1 none
	awaiting_at: i64, // when that frame's work started
	hash:        u64,
	hashed:      bool,
	tells_dropped: bool,
	heap, temp:  Counter,
	notes:       strings.Builder,
}

@(private)
_begin :: proc() {
	path, found := os.lookup_env("OPLENS_LOG", runtime.heap_allocator())
	if !found || path == "" do return
	state.path = path
	if v, ok := os.lookup_env("OPLENS_WARMUP", runtime.heap_allocator()); ok do state.warmup = strconv.parse_int(v) or_else 0
	frames, err := make([]Frame, MAX_FRAMES, runtime.heap_allocator())
	if err != nil do return
	// Touch every page now, so that recording causes no page faults later.
	for i := 0; i < len(frames); i += 4096 / size_of(Frame) do intrinsics.volatile_store(&frames[i].start, 0)
	state.frames = frames
	state.notes = strings.builder_make(runtime.heap_allocator())
	state.hash = 0xcbf29ce484222325
	state.awaiting = -1
	state.origin = _clock()
	state.on = true
}

@(private)
_now :: #force_inline proc "contextless" () -> i64 {
	return _clock() - state.origin
}

// core:time enters the kernel for every reading; libc does not, and costs a
// tenth as much.
@(private)
_clock :: #force_inline proc "contextless" () -> i64 {
	t: posix.timespec
	posix.clock_gettime(.MONOTONIC, &t)
	return i64(t.tv_sec) * 1e9 + i64(t.tv_nsec)
}

@(private)
_usage :: proc "contextless" () -> Usage {
	RUSAGE_THREAD :: 1
	u: struct { user, system: [2]i64, maxrss, ixrss, idrss, isrss, minflt, majflt, nswap, inblock, oublock, msgsnd, msgrcv, nsignals, nvcsw, nivcsw: i64 }
	intrinsics.syscall(linux.SYS_getrusage, RUSAGE_THREAD, uintptr(&u))
	return {u.nivcsw, u.minflt}
}

@(private)
_frame :: proc "contextless" () {
	if !state.on do return
	_close()
	state.current = {start = _now(), delivered = -1}
	state.usage = _usage()
	state.work_start = -1
	state.in_frame = true
	intrinsics.atomic_store(&state.heap.allocs, 0); intrinsics.atomic_store(&state.heap.bytes, 0)
	intrinsics.atomic_store(&state.temp.allocs, 0); intrinsics.atomic_store(&state.temp.bytes, 0)
	state.in_phase = .Other
	state.mark = _now()
}

// Store the frame in progress.
@(private)
_close :: proc "contextless" () {
	if !state.in_frame do return
	now := _now()
	f := &state.current
	f.phases[state.in_phase] += now - state.mark
	u := _usage()
	f.preempted, f.faults = u.preempted - state.usage.preempted, u.faults - state.usage.faults
	f.heap_allocs, f.heap_bytes = intrinsics.atomic_load(&state.heap.allocs), intrinsics.atomic_load(&state.heap.bytes)
	f.temp_allocs, f.temp_bytes = intrinsics.atomic_load(&state.temp.allocs), intrinsics.atomic_load(&state.temp.bytes)
	if state.count < len(state.frames) {
		state.frames[state.count] = f^
		state.count += 1
	} else {
		state.lost += 1
	}
	state.in_frame = false
}

@(private)
_phase :: proc "contextless" (p: Phase) {
	if !state.on || !state.in_frame do return
	now := _now()
	state.current.phases[state.in_phase] += now - state.mark
	state.in_phase, state.mark = p, now
	if state.work_start < 0 && p != .Wait do state.work_start = now
}

@(private)
_output :: proc "contextless" (bytes: int) {
	if !state.on || !state.in_frame do return
	state.current.output += i64(bytes)
	state.awaiting = state.count
	state.awaiting_at = state.work_start if state.work_start >= 0 else state.current.start
}

@(private)
_delivered :: proc "contextless" () {
	if !state.on || state.awaiting < 0 do return
	took := _now() - state.awaiting_at
	if state.awaiting == state.count do state.current.delivered = took
	else if state.awaiting < state.count do state.frames[state.awaiting].delivered = took
	state.awaiting = -1
}

@(private)
_digest :: proc "contextless" (bytes: []u8) {
	if !state.on do return
	h := state.hash
	for b in bytes do h = (h ~ u64(b)) * 0x100000001b3 // FNV-1a
	state.hash, state.hashed = h, true
}

@(private)
_note :: proc(key, value: string) {
	if state.on do fmt.sbprintf(&state.notes, "note\t%s\t%s\n", key, value)
}

@(private)
_counted :: proc(backing: runtime.Allocator, c: ^Counter) -> runtime.Allocator {
	if !state.on do return backing
	c.backing = backing
	return {_counting_proc, c}
}

@(private)
_counting_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	c := (^Counter)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > old_size || mode == .Alloc || mode == .Alloc_Non_Zeroed {
			intrinsics.atomic_add(&c.allocs, 1)
			intrinsics.atomic_add(&c.bytes, i64(size))
			if state.in_frame && state.count >= state.warmup do _site(c, loc, i64(size))
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old, old_size, loc)
}

// The last entry collects what does not fit. Approximate if several threads
// allocate at once; the counters above stay exact.
@(private)
_site :: proc "contextless" (c: ^Counter, loc: runtime.Source_Code_Location, bytes: i64) {
	for &s, i in c.sites {
		if s.allocs == 0 do s.loc = loc
		if i == MAX_SITES - 1 || (s.loc.line == loc.line && s.loc.column == loc.column && s.loc.file_path == loc.file_path) {
			s.allocs += 1
			s.bytes += bytes
			return
		}
	}
}

@(private)
_finish :: proc() {
	if !state.on do return
	_close()
	state.on = false
	context.allocator = runtime.heap_allocator()

	b := strings.builder_make(0, 256 * (state.count + 16))
	fmt.sbprintf(&b, "oplens-log\t%d\n", LOG_VERSION)
	strings.write_string(&b, strings.to_string(state.notes))
	// An unoptimised build measured by accident is the commonest false result.
	fmt.sbprintf(&b, "note\tbuild\t%v%s%s\n", ODIN_OPTIMIZATION_MODE, ", debug" if ODIN_DEBUG else "", ", no bounds checks" if ODIN_NO_BOUNDS_CHECK else "")
	fmt.sbprintf(&b, "cost\t%d\n", _cost())
	// Time spent runnable but not running, for the whole process.
	if stat, err := os.read_entire_file("/proc/self/schedstat", context.allocator); err == nil {
		fmt.sbprintf(&b, "schedstat\t%s\n", strings.trim_space(string(stat)))
	}
	for f in state.frames[:state.count] {
		fmt.sbprintf(&b, "f\t%d", f.start)
		for v in f.phases do fmt.sbprintf(&b, "\t%d", v)
		for v in ([?]i64{f.delivered, f.steps, f.dropped, f.output, f.heap_allocs, f.heap_bytes, f.temp_allocs, f.temp_bytes, f.preempted, f.faults}) do fmt.sbprintf(&b, "\t%d", v)
		strings.write_byte(&b, '\n')
	}
	for c, i in ([2]^Counter{&state.heap, &state.temp}) {
		kind := "heap" if i == 0 else "temp"
		// Nothing counted is not the same as nothing allocated.
		if !c.bypassed do fmt.sbprintf(&b, "counted\t%s\n", kind)
		for s, n in c.sites do if s.allocs > 0 {
			fmt.sbprintf(&b, "site\t%s\t%d\t%d\t%s\t%d\t%s\n", kind, s.allocs, s.bytes, "(other places)" if n == MAX_SITES - 1 else s.loc.file_path, s.loc.line, s.loc.procedure)
		}
	}
	if state.tells_dropped do strings.write_string(&b, "counted\tdropped\n")
	if state.hashed do fmt.sbprintf(&b, "digest\t%016x\n", state.hash)
	// Without this line the log is incomplete and will not be used.
	fmt.sbprintf(&b, "end\t%d\t%d\n", state.count, state.lost)
	_ = os.write_entire_file(state.path, b.buf[:])
}

// What one frame with seven phase changes costs in this build, in ns.
@(private)
_cost :: proc() -> i64 {
	saved := state
	defer state = saved
	state.on = true
	state.count = 0
	@(static) scratch: [1]Frame
	state.frames = scratch[:]
	N :: 1000
	start := _clock()
	for _ in 0 ..< N {
		_frame()
		for p in Phase do _phase(p)
	}
	return (_clock() - start) / N
}

package main

import probe "../../probe"
import "core:fmt"
import "core:slice"
import "core:strconv"
import "core:strings"

// Reading the log written by the probe package, and turning one run's frames
// into named numbers.

Site :: struct {
	kind:   string, // "heap" or "temp"
	allocs: i64,
	bytes:  i64,
	place:  string, // file:line
	procedure: string,
}

Log :: struct {
	frames: []probe.Frame,
	notes:  map[string]string,
	sites:  []Site,
	counted: map[string]bool, // "heap", "temp" and "dropped", if the program had them counted
	digest: string,
	cost_ns: i64, // what the probes themselves add to a frame
	run_delay_ns: i64, // time the process was ready to run but had no processor
}

@(private = "file")
integers :: proc(fields: []string, into: []i64) -> bool {
	if len(fields) != len(into) do return false
	for s, i in fields do into[i] = strconv.parse_i64(s) or_return
	return true
}

parse_log :: proc(text: string) -> (log: Log, problem: string) {
	frames: [dynamic]probe.Frame
	sites: [dynamic]Site
	complete := false
	text := text
	number := 0
	for line in strings.split_lines_iterator(&text) {
		number += 1
		f := strings.split(line, "\t")
		bad := false
		if number == 1 {
			if len(f) != 2 || f[0] != "oplens-log" do return log, "not a probe log"
			if f[1] != fmt.tprint(probe.LOG_VERSION) do return log, fmt.tprintf("probe log version %s, expected %d: rebuild the program with this version of the probe package", f[1], probe.LOG_VERSION)
			continue
		}
		if complete do return log, "text after the end of the probe log"
		switch f[0] {
		case "f":
			v: [11 + len(probe.Phase)]i64
			if bad = !integers(f[1:], v[:]); bad do break
			r := probe.Frame{start = v[0]}
			for p in probe.Phase do r.phases[p] = v[1 + int(p)]
			t := v[1 + len(probe.Phase):]
			r.delivered, r.steps, r.dropped, r.output, r.heap_allocs = t[0], t[1], t[2], t[3], t[4]
			r.heap_bytes, r.temp_allocs, r.temp_bytes, r.preempted, r.faults = t[5], t[6], t[7], t[8], t[9]
			append(&frames, r)
		case "note":
			if bad = len(f) != 3; !bad do log.notes[f[1]] = f[2]
		case "cost":
			v: [1]i64
			bad = !integers(f[1:], v[:])
			log.cost_ns = v[0]
		case "schedstat":
			v: [3]i64
			bad = len(f) != 2 || !integers(strings.fields(f[1]), v[:])
			log.run_delay_ns = v[1]
		case "site":
			v: [3]i64
			if bad = len(f) != 7 || !integers({f[2], f[3], f[5]}, v[:]); bad do break
			append(&sites, Site{f[1], v[0], v[1], fmt.aprintf("%s:%d", f[4], v[2]), f[6]})
		case "counted":
			if bad = len(f) != 2; !bad do log.counted[f[1]] = true
		case "digest":
			if bad = len(f) != 2; !bad do log.digest = f[1]
		case "end":
			v: [2]i64
			if bad = !integers(f[1:], v[:]); bad do break
			if v[1] > 0 do return log, fmt.tprintf("%d frames did not fit in the probe's memory: run shorter, or build with -define:OPLENS_MAX_FRAMES", v[1])
			if int(v[0]) != len(frames) do return log, "frames are missing from the probe log"
			complete = true
		case: bad = true
		}
		if bad do return log, fmt.tprintf("probe log line %d is damaged", number)
	}
	if !complete do return log, "the probe log has no end: the program did not reach oplens.finish()"
	log.frames, log.sites = frames[:], sites[:]
	return log, ""
}

// Nearest-rank percentile of sorted values: always a value that occurred.
percentile :: proc(sorted: []f64, p: f64) -> f64 {
	rank := int(p / 100 * f64(len(sorted)) + 0.999999)
	return sorted[clamp(rank, 1, len(sorted)) - 1]
}

// A 99th percentile with fewer than five values above it is only the maximum
// under another name.
P95_MIN :: 100
P99_MIN :: 500

add_spread :: proc(m: ^map[string]f64, name, unit: string, values: []f64) {
	if len(values) == 0 do return
	slice.sort(values)
	m[fmt.aprintf("%s.p50%s", name, unit)] = percentile(values, 50)
	if len(values) >= P95_MIN do m[fmt.aprintf("%s.p95%s", name, unit)] = percentile(values, 95)
	if len(values) >= P99_MIN do m[fmt.aprintf("%s.p99%s", name, unit)] = percentile(values, 99)
	m[fmt.aprintf("%s.max%s", name, unit)] = values[len(values) - 1]
}

phase_name :: proc(p: probe.Phase) -> string {
	return strings.to_lower(fmt.tprint(p))
}

MS :: 1e6

// One of the frames that took longest, with what is known of the reason.
Slow_Frame :: struct {
	frame:     int, // counted from the start of the program
	work_ms:   f64,
	phases:    map[string]f64, // ms
	steps, preempted, faults, heap_allocs: i64,
}

@(private = "file")
work_of :: proc(f: probe.Frame) -> (ns: i64) {
	for p in probe.Phase do if p != .Wait && p != .Consume do ns += f.phases[p]
	return
}

slowest_frames :: proc(log: Log, warmup: int) -> []Slow_Frame {
	order := make([]int, len(log.frames) - warmup - 1)
	for &n, i in order do n = warmup + i
	context.user_ptr = raw_data(log.frames)
	slice.stable_sort_by(order, proc(a, b: int) -> bool {
		frames := ([^]probe.Frame)(context.user_ptr)
		return work_of(frames[a]) > work_of(frames[b])
	})
	out := make([]Slow_Frame, min(3, len(order)))
	for &s, i in out {
		f := log.frames[order[i]]
		s = {frame = order[i], work_ms = f64(work_of(f)) / MS, steps = f.steps, preempted = f.preempted, faults = f.faults, heap_allocs = f.heap_allocs}
		for p in probe.Phase do if p != .Wait && p != .Consume && f.phases[p] > 0 do s.phases[phase_name(p)] = f64(f.phases[p]) / MS
	}
	return out
}

// Frames up to `warmup` are start-up, and the last one runs into shutdown;
// neither counts.
measure_frames :: proc(log: Log, warmup: int, deadline_ms: f64) -> (m: map[string]f64, problem: string) {
	if len(log.frames) < warmup + 2 {
		return m, fmt.tprintf("only %d frames, %d of them warm-up", len(log.frames), warmup)
	}
	frames := log.frames[warmup:len(log.frames) - 1]
	work, delivery, interval, output, temp: [dynamic]f64
	phases: [probe.Phase][dynamic]f64
	missed, missed_preempted, late, catch_up, allocating, unconfirmed: int
	total: probe.Frame
	heap_most: i64
	previous_wake: i64 = -1

	for f in frames {
		busy := work_of(f)
		for p in probe.Phase {
			append(&phases[p], f64(f.phases[p]) / MS)
			total.phases[p] += f.phases[p]
		}
		append(&work, f64(busy) / MS)
		if f.delivered >= 0 do append(&delivery, f64(f.delivered) / MS)
		if f64(max(busy, f.delivered)) / MS > deadline_ms {
			missed += 1
			if f.preempted > 0 do missed_preempted += 1
		}
		wake := f.start + f.phases[.Wait]
		if previous_wake >= 0 {
			gap := f64(wake - previous_wake) / MS
			append(&interval, gap)
			if gap > deadline_ms * 1.5 do late += 1
		}
		previous_wake = wake
		if f.steps > 1 do catch_up += int(f.steps) - 1
		if f.output > 0 do append(&output, f64(f.output))
		if f.output > 0 && f.delivered < 0 do unconfirmed += 1
		if f.heap_allocs > 0 do allocating += 1
		append(&temp, f64(f.temp_bytes))
		heap_most = max(heap_most, f.heap_allocs)
		total.steps += f.steps
		total.dropped += f.dropped
		total.heap_allocs += f.heap_allocs
		total.heap_bytes += f.heap_bytes
		total.preempted += f.preempted
		total.faults += f.faults
	}

	m["frames.count"] = f64(len(frames))
	add_spread(&m, "work", "_ms", work[:])
	// Output of which nobody knows when it left may have been late.
	if unconfirmed == 0 {
		add_spread(&m, "delivery", "_ms", delivery[:])
		m["frames.missed"] = f64(missed)
		m["frames.missed_preempted"] = f64(missed_preempted)
	}
	add_spread(&m, "interval", "_ms", interval[:])
	for p in probe.Phase do if total.phases[p] > 0 do add_spread(&m, fmt.tprintf("phase.%s", phase_name(p)), "_ms", phases[p][:])
	add_spread(&m, "output", "_bytes", output[:])
	if log.counted["temp"] do add_spread(&m, "temp", "_bytes", temp[:])
	m["frames.late"] = f64(late)
	if log.counted["dropped"] do m["frames.dropped"] = f64(total.dropped)
	m["steps.catch_up"] = f64(catch_up)
	if log.counted["heap"] {
		m["heap.allocs"] = f64(total.heap_allocs)
		m["heap.bytes"] = f64(total.heap_bytes)
		m["heap.frames"] = f64(allocating)
		m["heap.most_per_frame"] = f64(heap_most)
	}
	m["os.preempted"] = f64(total.preempted)
	m["os.faults_per_frame"] = f64(total.faults) / f64(len(frames))
	m["os.run_delay_ms"] = f64(log.run_delay_ns) / MS
	m["probe.cost_ms"] = f64(log.cost_ns) / MS
	if total.steps > 0 && total.phases[.Simulate] > 0 {
		m["sim.steps"] = f64(total.steps)
		m["sim.ticks_per_second"] = f64(total.steps) * 1e9 / f64(total.phases[.Simulate])
		m["sim.ns_per_tick"] = f64(total.phases[.Simulate]) / f64(total.steps)
	}
	return m, ""
}

// Every name that a metric can have.
is_metric :: proc(name: string) -> bool {
	SINGLE :: []string {
		"frames.count", "frames.missed", "frames.missed_preempted", "frames.late", "frames.dropped", "steps.catch_up",
		"heap.allocs", "heap.bytes", "heap.frames", "heap.most_per_frame",
		"os.preempted", "os.faults_per_frame", "os.run_delay_ms", "probe.cost_ms",
		"sim.steps", "sim.ticks_per_second", "sim.ns_per_tick", "pty.bytes", "pty.frames", "pty.shared_images",
	}
	if slice.contains(SINGLE, name) do return true
	SPREAD :: [][2]string{{"work", "_ms"}, {"delivery", "_ms"}, {"interval", "_ms"}, {"latency", "_ms"}, {"output", "_bytes"}, {"temp", "_bytes"}, {"pty.frame", "_bytes"}, {"pty.interval", "_ms"}}
	dot := strings.last_index_byte(name, '.')
	if dot < 0 do return false
	quantity, unit := name[:dot], ""
	for s in SPREAD do if s[0] == quantity do unit = s[1]
	for p in probe.Phase do if strings.has_prefix(quantity, "phase.") && quantity[len("phase."):] == phase_name(p) do unit = "_ms"
	for at in ([]string{"p50", "p95", "p99", "max"}) do if unit != "" && name[dot + 1:] == fmt.tprintf("%s%s", at, unit) do return true
	return false
}

// The likely reason why a metric is missing.
why_missing :: proc(metric: string) -> string {
	switch {
	case strings.contains(metric, ".p99"): return "not measured (a p99 needs 500 values)"
	case strings.contains(metric, ".p95"): return "not measured (a p95 needs 100 values)"
	case strings.has_prefix(metric, "heap."): return "not measured: the program does not use oplens.counted"
	case strings.has_prefix(metric, "delivery.") || strings.has_prefix(metric, "frames.missed"): return "not measured: the program did not say of all output when it was delivered"
	case metric == "frames.dropped": return "not measured: the program never calls oplens.dropped"
	case strings.has_prefix(metric, "temp."): return "not measured: the program does not use oplens.counted_temp"
	}
	return "not measured"
}

// Whether other programs on the machine can change a number.
is_timing :: proc(metric: string) -> bool {
	for part in ([]string{"_ms", "missed", "late", "dropped", "catch_up", "ticks_per_second", "ns_per_tick", "preempted"}) {
		if strings.contains(metric, part) do return true
	}
	return false
}

package main

import probe "../../probe"
import "core:strings"
import "core:testing"

expect :: testing.expect_value

// n frames of 1 ms draw work at 50 Hz, every `slow`th taking 25 ms.
@(private = "file")
frames :: proc(n: int, slow := 0) -> Log {
	out: [dynamic]probe.Frame
	for i in 0 ..< n {
		f := probe.Frame{start = i64(i) * 20e6, delivered = -1, steps = 1}
		f.phases[.Draw] = 25e6 if slow > 0 && i % slow == slow - 1 else 1e6
		f.phases[.Wait] = 20e6 - f.phases[.Draw]
		append(&out, f)
	}
	log: Log
	log.frames, log.counted["heap"] = out[:], true
	return log
}

@(test)
percentiles_are_observed_values :: proc(t: ^testing.T) {
	expect(t, percentile({1, 2, 3, 4}, 50), 2)
	expect(t, percentile({1, 2, 3, 4}, 99), 4)
	expect(t, percentile({7}, 50), 7)
}

@(test)
frames_become_metrics :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	log := frames(1101, 100)
	log.frames[5].heap_allocs = 9 // warm-up, must not count
	log.frames[1100].heap_allocs = 9 // shutdown, must not count
	log.frames[500].heap_allocs = 2
	log.frames[600].delivered = 21e6 // late output is a miss even if the work was short
	log.frames[700].steps = 3
	m, problem := measure_frames(log, 100, 20)
	expect(t, problem, "")
	expect(t, m["frames.count"], 1000)
	expect(t, m["work.p50_ms"], 1)
	expect(t, m["work.max_ms"], 25)
	expect(t, m["frames.missed"], 11)
	expect(t, m["heap.allocs"], 2)
	expect(t, m["heap.frames"], 1)
	expect(t, m["steps.catch_up"], 2)
	expect(t, "phase.encode.p50_ms" in m, false)
	expect(t, "temp.p50_bytes" in m, false) // never counted
	expect(t, "frames.dropped" in m, false)
	expect(t, "phase.draw.p99_ms" in m, true)
	for name in m do testing.expectf(t, is_metric(name), "%s cannot be given a limit", name)

	log.frames[900].phases[.Simulate], log.frames[900].faults = 70e6, 5
	log.frames[1100].phases[.Draw] = 90e6 // shutdown
	slow := slowest_frames(log, 100)
	expect(t, len(slow), 3)
	expect(t, slow[0].frame, 900)
	expect(t, slow[0].work_ms, 71)
	expect(t, slow[0].phases["simulate"], 70)
	expect(t, slow[0].faults, 5)
	expect(t, slow[1].frame, 199)
	log.frames[900].phases[.Simulate] = 0

	log.frames[800].output = 10 // and never delivered
	m, _ = measure_frames(log, 100, 20)
	expect(t, "frames.missed" in m, false)
	expect(t, m["work.max_ms"], 25)
}

@(test)
no_p99_from_few_frames :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	m, _ := measure_frames(frames(200), 10, 20)
	expect(t, "work.p50_ms" in m, true)
	expect(t, "work.p95_ms" in m, true)
	expect(t, "work.p99_ms" in m, false)
}

@(test)
damaged_logs_are_refused :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	frame := "f\t1\t0\t0\t0\t0\t0\t0\t0\t0\t-1\t1\t0\t5\t0\t0\t0\t0\t0\t0\n"
	good := strings.concatenate({"oplens-log\t2\ncost\t5\n", frame, "digest\tabc\nend\t1\t0\n"})
	log, problem := parse_log(good)
	expect(t, problem, "")
	expect(t, len(log.frames), 1)
	expect(t, log.frames[0].output, 5)
	expect(t, log.digest, "abc")
	for text in ([]string{
		"",
		"oplens-log\t1\nend\t0\t0\n",
		strings.concatenate({"oplens-log\t2\n", frame}), // killed before finish
		strings.concatenate({"oplens-log\t2\n", frame, "end\t2\t0\n"}), // a frame lost
		strings.concatenate({"oplens-log\t2\n", frame, "end\t1\t3\n"}), // ran out of records
		strings.concatenate({"oplens-log\t2\nf\t1\t2\n", "end\t1\t0\n"}),
	}) {
		_, p := parse_log(text)
		testing.expectf(t, p != "", "accepted %q", text)
	}
}

@(private = "file")
launches :: proc(metric: string, values: ..f64) -> Result {
	out: [dynamic]Launch
	for v in values {
		l: Launch
		l.metrics[metric] = v
		append(&out, l)
	}
	return {launches = out[:]}
}

@(test)
timings_need_agreement :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	g := Gate{metric = "work.p99_ms", max = 10}
	expect(t, judge_gate(g, launches(g.metric, 5, 6, 7), 3).outcome, Outcome.Pass)
	expect(t, judge_gate(g, launches(g.metric, 5, 6, 11), 3).outcome, Outcome.Inconclusive)
	expect(t, judge_gate(g, launches(g.metric, 12, 13, 11), 3).outcome, Outcome.Fail)
	expect(t, judge_gate(g, launches(g.metric, 5), 1).outcome, Outcome.Inconclusive)
	expect(t, judge_gate(g, launches(g.metric, 5, 5), 3).outcome, Outcome.Incomplete)

	busy := launches(g.metric, 12, 13, 11)
	busy.launches[1].noisy = "busy"
	expect(t, judge_gate(g, busy, 3).outcome, Outcome.Inconclusive)
	busy = launches(g.metric, 5, 6, 7)
	busy.launches[1].noisy = "busy"
	expect(t, judge_gate(g, busy, 3).outcome, Outcome.Pass)
	busy.launches[2].notes["build"] = "Speed, debug"
	expect(t, judge_gate(g, busy, 3).outcome, Outcome.Pass)
	busy.launches[2].notes["build"] = "Minimal"
	expect(t, judge_gate(g, busy, 3).outcome, Outcome.Incomplete)
}

@(test)
counts_fail_on_one_launch :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	g := Gate{metric = "heap.allocs", max = 0}
	expect(t, judge_gate(g, launches(g.metric, 0, 0, 1), 3).outcome, Outcome.Fail)
	expect(t, judge_gate(g, launches(g.metric, 0), 1).outcome, Outcome.Pass)
	expect(t, judge_gate(g, launches("other", 0), 1).outcome, Outcome.Incomplete)
	floor := Gate{metric = "sim.ticks_per_second", min = 100}
	expect(t, judge_gate(floor, launches(floor.metric, 90, 91, 92), 3).outcome, Outcome.Fail)
	expect(t, judge_gate(floor, launches(floor.metric, 190, 191, 192), 3).outcome, Outcome.Pass)
}

@(test)
a_changed_simulation_is_rejected :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	r := Result{launches = make([]Launch, 2)}
	r.launches[0].digest, r.launches[1].digest = "a", "a"
	g := Gate{metric = "digest", equals = "a"}
	expect(t, judge_gate(g, r, 2).outcome, Outcome.Pass)
	g.equals = "b"
	expect(t, judge_gate(g, r, 2).outcome, Outcome.Fail)
	g.equals = ""
	expect(t, judge_gate(g, r, 2).outcome, Outcome.Incomplete)
	r.launches[1].digest = "b"
	expect(t, judge_gate(g, r, 2).outcome, Outcome.Fail)
}

@(test)
not_run_is_not_a_pass :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	c := Config{promises = {{id = "p", gates = {{scenario = "s", metric = "heap.allocs", max = 0}}}}}
	p := judge(c, nil)
	expect(t, p[0].outcome, Outcome.Not_Run)
	expect(t, exit_code(p), 4)
	expect(t, exit_code(nil), 4)
}

@(test)
configuration_mistakes_are_reported :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	base :: `{schema: 1, deadline_ms: 20, /* comment */ scenarios: {s: {kind: "Pty", command: ["x"]%s}}, promises: [{id: "p", gates: [{scenario: "%s", metric: "work.p99_ms"%s}]}]}`
	fill :: proc(parts: [3]string) -> []u8 {
		s := base
		for p in parts do s, _ = strings.replace(s, "%s", p, 1)
		return transmute([]u8)s
	}
	c, problem := parse_config(fill({"", "s", ", max: 10"}))
	expect(t, problem, "")
	expect(t, c.scenarios["s"].launches, 5)
	expect(t, c.scenarios["s"].kind, Kind.Pty)
	expect(t, c.promises[0].gates[0].max.? or_else 0, 10)
	for mistake in ([][3]string{{", launchs: 3", "s", ", max: 10"}, {"", "other", ", max: 10"}, {"", "s", ""}, {"", "s", ", maximum: 10"}, {"", "s", ", max: NaN"}, {"", "s", ", min: 3, max: 2"}, {"", "s", ", max: 10, optional: true"}, {`, digest: "output"`, "s", ", max: 10"}}) {
		_, p := parse_config(fill(mistake))
		testing.expectf(t, p != "", "accepted %v", mistake)
	}
	for name in ([]string{"work.p99", "work.p90_ms", "phase.drew.p50_ms", "phase.p50_ms", "latency.p95_bytes", "heap", ""}) do testing.expectf(t, !is_metric(name), "%q is no metric", name)
}

@(test)
rplens_receives_a_complete_stream :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	l := Launch{digest = "abc"}
	l.metrics["work.p99_ms"] = 1.5
	l.metrics["phase.draw.p50_ms"] = 0.5
	lines := strings.split(strings.trim_space(rplens_events(l, 42, 1)), "\n")
	if !testing.expect_value(t, len(lines), 4) do return
	expect(t, lines[0], `{"event":"header","schema_version":1,"process_id":42,"clock":"process_monotonic_ns"}`)
	testing.expect(t, strings.contains(lines[1], `"metric":"frame.phase.draw.p50_ms"`))
	testing.expect(t, strings.contains(lines[2], `"value":1.5`) && strings.contains(lines[2], `"unit":"ms"`))
	testing.expect(t, strings.contains(lines[3], `"event_count":3`) && strings.contains(lines[3], sha256(transmute([]u8)string("abc"))))
}

@(test)
drift_is_more_than_spread :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	drift :: proc(metric: string, before, after: []f64, least := false) -> (moved, worse: bool) {
		g := Gate{scenario = "s", metric = metric, max = 0}
		if least do g.max, g.min = nil, 0
		c := Config{promises = {{id = "p", gates = {g}}}}
		old, new: map[string]Result
		old["s"], new["s"] = launches(metric, ..before), launches(metric, ..after)
		drifts, unknown := find_drift(c, old, new)
		if len(unknown) > 0 || len(drifts) == 0 do return
		return true, drifts[0].worse
	}
	Case :: struct { metric: string, before, after: []f64, least, moved, worse: bool }
	for c in ([]Case{
		{"work.p99_ms", {1, 1.1, 1.2}, {1.15, 1.3, 1.4}, false, false, false}, // overlap
		{"work.p99_ms", {1, 1.1, 1.2}, {1.3, 1.4, 1.5}, false, true, true},
		{"work.p99_ms", {1.3, 1.4, 1.5}, {1, 1.1, 1.2}, false, true, false},
		{"work.p99_ms", {1, 1, 1}, {1.01, 1.01, 1.01}, false, false, false}, // too little to matter
		{"work.p99_ms", {1, 1}, {2, 2}, false, false, false}, // too few launches
		{"heap.allocs", {0}, {1}, false, true, true},
		{"sim.ticks_per_second", {100, 101, 102}, {50, 51, 52}, true, true, true},
	}) {
		moved, worse := drift(c.metric, c.before, c.after, c.least)
		testing.expectf(t, moved == c.moved && worse == c.worse, "%v: %v %v", c, moved, worse)
	}
	expect(t, incomparable({cpu = "a"}, {cpu = "a"}), "")
	testing.expect(t, incomparable({cpu = "a", governor = "x"}, {cpu = "a", governor = "y"}) != "")
}

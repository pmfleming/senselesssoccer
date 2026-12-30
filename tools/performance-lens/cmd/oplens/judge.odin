package main

import "core:fmt"
import "core:strings"

// What the evidence says about each promise.

EVIDENCE_SCHEMA :: 1

// From best to worst; a promise is as good as its worst gate.
Outcome :: enum {
	Pass,
	Inconclusive, // measured, but the runs disagree or the machine was too busy
	Not_Run,      // left out, or not possible on this machine
	Incomplete,   // tried, but the evidence is missing or damaged
	Fail,
}

Conditions :: struct {
	load_before:  f64, // one-minute load average
	cpu_pressure: f64, // percent of the launch in which some task waited for a processor
	control_ms:   f64, // time for a fixed calculation, best of several
}

Launch :: struct {
	problem:    string, // why this launch is not evidence
	unprobed:   string, // why only what is seen from outside was measured
	conditions: Conditions,
	noisy:      string, // why its timings may be too high
	digest:     string,
	metrics:    map[string]f64,
	notes:      map[string]string,
	sites:      []Site,
	slowest:    []Slow_Frame,
	raw:        string, // directory with the log and output, relative to the run
}

Result :: struct {
	not_run:    string, // why nothing was launched
	settings:   string, // hash of what the scenario measured
	command:    []string,
	executable_sha256: string,
	launches:   []Launch,
}

Verdict :: struct {
	gate:    Gate,
	outcome: Outcome,
	reason:  string,
	low, high: f64, // over the launches
	seen:    int,
}

Judged_Promise :: struct {
	id, says: string,
	outcome:  Outcome,
	verdicts: []Verdict,
}

// Timings need agreement between launches; one run proves nothing.
MIN_TIMED_LAUNCHES :: 3

// Unknown when the program has no probes.
is_unoptimised :: proc(l: Launch) -> bool {
	build := l.notes["build"]
	return build != "" && !strings.has_prefix(build, "Speed") && !strings.has_prefix(build, "Aggressive")
}

judge_gate :: proc(g: Gate, r: Result, planned: int) -> (v: Verdict) {
	v.gate = g
	if r.not_run != "" do return {gate = g, outcome = .Not_Run, reason = r.not_run}
	if len(r.launches) < planned do return {gate = g, outcome = .Incomplete, reason = fmt.tprintf("%d of %d launches", len(r.launches), planned)}
	for l in r.launches do if l.problem != "" do return {gate = g, outcome = .Incomplete, reason = l.problem}

	if g.metric == "digest" {
		for l in r.launches {
			if l.digest == "" do return {gate = g, outcome = .Incomplete, reason = "the program reported no digest"}
			if l.digest != r.launches[0].digest do return {gate = g, outcome = .Fail, reason = "launches computed different results", seen = len(r.launches)}
		}
		v.seen = len(r.launches)
		got := r.launches[0].digest
		if g.equals == "" do return {gate = g, outcome = .Incomplete, seen = v.seen, reason = fmt.tprintf("no accepted digest in the configuration; this build gives %s", got)}
		if got != g.equals do return {gate = g, outcome = .Fail, seen = v.seen, reason = fmt.tprintf("result changed: %s", got)}
		v.reason = "same result in every launch"
		return
	}

	if is_timing(g.metric) do for l in r.launches do if is_unoptimised(l) do return {gate = g, outcome = .Incomplete, reason = fmt.tprintf("an %s build says nothing about the speed of the released program: build with -o:speed", l.notes["build"])}
	over, quiet, quiet_over: int
	noise := ""
	for l in r.launches {
		value, found := l.metrics[g.metric]
		if !found do return {gate = g, outcome = .Incomplete, reason = l.unprobed if l.unprobed != "" else why_missing(g.metric)}
		if v.seen == 0 do v.low, v.high = value, value
		v.low, v.high = min(v.low, value), max(v.high, value)
		v.seen += 1
		bad := false
		if limit, ok := g.max.?; ok && value > limit do bad = true
		if limit, ok := g.min.?; ok && value < limit do bad = true
		if bad do over += 1
		if l.noisy == "" {
			quiet += 1
			if bad do quiet_over += 1
		} else do noise = l.noisy
	}

	if !is_timing(g.metric) {
		if over > 0 do return {gate = g, outcome = .Fail, low = v.low, high = v.high, seen = v.seen, reason = fmt.tprintf("over the limit in %d of %d launches", over, v.seen)}
		return
	}
	// Other programs can only make this one slower, so a pass on a busy
	// machine stands, while a failure needs quiet launches.
	switch {
	case v.seen < MIN_TIMED_LAUNCHES:
		v.outcome, v.reason = .Inconclusive, fmt.tprintf("a timing needs %d launches", MIN_TIMED_LAUNCHES)
	case over == 0:
	case quiet >= MIN_TIMED_LAUNCHES && quiet_over == quiet:
		v.outcome, v.reason = .Fail, fmt.tprintf("over the limit in all %d quiet launches", quiet)
	case quiet < MIN_TIMED_LAUNCHES:
		v.outcome, v.reason = .Inconclusive, fmt.tprintf("over the limit in %d of %d launches, on a busy machine: %s", over, v.seen, noise)
	case:
		v.outcome, v.reason = .Inconclusive, fmt.tprintf("over the limit in %d of %d launches", over, v.seen)
	}
	return
}

judge :: proc(c: Config, results: map[string]Result) -> []Judged_Promise {
	out: [dynamic]Judged_Promise
	for p in c.promises {
		j := Judged_Promise{id = p.id, says = p.says}
		verdicts: [dynamic]Verdict
		for g in p.gates {
			r, found := results[g.scenario]
			if !found do r.not_run = NOT_SELECTED
			v := judge_gate(g, r, c.scenarios[g.scenario].launches)
			append(&verdicts, v)
			if !g.optional do j.outcome = max(j.outcome, v.outcome)
		}
		j.verdicts = verdicts[:]
		append(&out, j)
	}
	return out[:]
}

NOT_SELECTED :: "not selected"
EXIT_ERROR :: 1

exit_code :: proc(promises: []Judged_Promise) -> int {
	worst := Outcome.Pass
	for p in promises do worst = max(worst, p.outcome)
	if len(promises) == 0 do return 4
	switch worst {
	case .Pass: return 0
	case .Fail: return 2
	case .Inconclusive: return 3
	case .Not_Run, .Incomplete: return 4
	}
	return EXIT_ERROR
}

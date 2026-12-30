package main

import "core:fmt"
import "core:slice"

// What changed between two runs, for the metrics that promises are about. A
// budget says whether the program is good enough; this says where it moves.
// It is a coarse look: comparing two builds in random pairs is rplens' work.

Drift :: struct {
	scenario, metric: string,
	before, after:    [2]f64, // over the launches
	worse:            bool,
}

// By less than this, timings differ from one build to the next for reasons
// that nobody chose, such as where the code lies in memory.
MIN_TIMING_DRIFT :: 0.05

// The range over the launches, of timings only over those on a quiet machine.
@(private = "file")
range_of :: proc(r: Result, metric: string) -> (range: [2]f64, ok: bool) {
	seen := 0
	for l in r.launches {
		value, found := l.metrics[metric]
		if l.problem != "" || !found do return
		if is_timing(metric) && (l.noisy != "" || is_unoptimised(l)) do continue
		range = {value, value} if seen == 0 else {min(range[0], value), max(range[1], value)}
		seen += 1
	}
	return range, seen >= (MIN_TIMED_LAUNCHES if is_timing(metric) else 1)
}

// Runs on different machines say nothing about the program.
incomparable :: proc(before, after: Host) -> string {
	switch {
	case before.cpu != after.cpu || before.threads != after.threads: return "the machines differ"
	case before.kernel != after.kernel: return "the kernels differ"
	case before.governor != after.governor: return "the processor's governor differs"
	case before.on_mains != after.on_mains: return "one was measured on battery"
	}
	return ""
}

find_drift :: proc(c: Config, before, after: map[string]Result) -> (drifts: []Drift, unknown: []string) {
	out: [dynamic]Drift
	missing: [dynamic]string
	seen: map[[2]string]bool
	for p in c.promises do for g in p.gates {
		key := [2]string{g.scenario, g.metric}
		if g.metric == "digest" || seen[key] do continue
		seen[key] = true
		old, new := before[g.scenario], after[g.scenario]
		a, had := range_of(old, g.metric)
		b, has := range_of(new, g.metric)
		if !had || !has || old.settings != new.settings {
			append(&missing, fmt.aprintf("%s %s", g.scenario, g.metric))
			continue
		}
		// Launches of one build differ, so only ranges that lie apart count.
		up, down := b[0] > a[1], b[1] < a[0]
		if !up && !down do continue
		if is_timing(g.metric) && abs((b[0] + b[1]) - (a[0] + a[1])) < MIN_TIMING_DRIFT * (a[0] + a[1]) do continue
		append(&out, Drift{g.scenario, g.metric, a, b, up if g.max != nil else down})
	}
	slice.stable_sort_by(out[:], proc(a, b: Drift) -> bool { return a.worse && !b.worse })
	return out[:], missing[:]
}

// Returns whether something got worse.
report_drift :: proc(c: Config, before, after: Evidence) -> (worse: bool) {
	fmt.printfln("\nSince %s", before.created)
	if why := incomparable(before.host, after.host); why != "" {
		fmt.printfln("  not comparable: %s", why)
		return
	}
	drifts, unknown := find_drift(c, before.results, after.results)
	for d in drifts {
		worse ||= d.worse
		fmt.printfln("  %-7s %s %s  %s -> %s", "WORSE" if d.worse else "better", d.scenario, d.metric, spread(d.before[0], d.before[1]), spread(d.after[0], d.after[1]))
	}
	if len(drifts) == 0 do fmt.println("  nothing moved beyond the spread of the launches")
	for name in unknown do fmt.printfln("  unknown %s: not measured in both, or with other settings", name)
	return
}

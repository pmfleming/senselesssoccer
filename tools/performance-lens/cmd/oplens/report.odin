package main

import "core:fmt"
import "core:slice"
import "core:strings"

// The summary on the terminal.

OUTCOME_NAMES := [Outcome]string{
	.Pass = "pass", .Fail = "FAIL", .Inconclusive = "inconclusive", .Not_Run = "not run", .Incomplete = "incomplete",
}

number :: proc(v: f64) -> string {
	if v == f64(i64(v)) do return fmt.tprintf("%d", i64(v))
	switch {
	case abs(v) >= 1000: return fmt.tprintf("%.0f", v)
	case abs(v) >= 10: return fmt.tprintf("%.1f", v)
	case: return fmt.tprintf("%.3f", v)
	}
}

spread :: proc(low, high: f64) -> string {
	return number(low) if low == high else fmt.tprintf("%s .. %s", number(low), number(high))
}

limit :: proc(g: Gate) -> string {
	b := strings.builder_make(context.temp_allocator)
	if v, ok := g.max.?; ok do fmt.sbprintf(&b, "max %s ", number(v))
	if v, ok := g.min.?; ok do fmt.sbprintf(&b, "min %s ", number(v))
	return strings.trim_space(strings.to_string(b))
}

report :: proc(e: Evidence, all_metrics: bool) {
	fmt.printfln("%s   %s   deadline %s ms", e.project, e.created, number(e.deadline_ms))
	fmt.printfln("%s, %d threads, governor %s, on mains: %s", e.host.cpu, e.host.threads, e.host.governor, e.host.on_mains)

	ids, _ := slice.map_keys(e.results)
	slice.sort(ids)
	for id in ids {
		r := e.results[id]
		fmt.printf("\n%s", id)
		if r.not_run != "" { fmt.printfln(": not run, %s", r.not_run); continue }
		noisy, broken := 0, 0
		pressure, load := [2]f64{max(f64), 0}, [2]f64{max(f64), 0}
		values: map[string][dynamic]f64
		for l in r.launches {
			if l.noisy != "" do noisy += 1
			if l.problem != "" do broken += 1
			pressure = {min(pressure[0], l.conditions.cpu_pressure), max(pressure[1], l.conditions.cpu_pressure)}
			load = {min(load[0], l.conditions.load_before), max(load[1], l.conditions.load_before)}
			for k, v in l.metrics {
				if k not_in values do values[k] = {}
				append(&values[k], v)
			}
		}
		fmt.printfln("   %d launches (%d on a busy machine, %d unusable), load %s, processor stalls %s%%", len(r.launches), noisy, broken, spread(load[0], load[1]), spread(pressure[0], pressure[1]))
		if len(r.launches) == 0 do continue
		first := r.launches[0]
		if len(first.notes) > 0 {
			names, _ := slice.map_keys(first.notes)
			slice.sort(names)
			for k in names do fmt.printf("  %s: %s", k, first.notes[k])
			fmt.println()
			if is_unoptimised(first) do fmt.println("  WARNING: not an -o:speed build, so these times say little about the released program")
		}
		for l, i in r.launches do if l.problem != "" do fmt.printfln("  launch %d: %s", i + 1, l.problem)
		if first.unprobed != "" do fmt.printfln("  seen from outside only: %s", first.unprobed)
		table(values, all_metrics)
		slowest(r.launches)
		// Launches may differ, so the places come from the one that allocated most.
		most := worst_launch(r.launches, "heap.allocs")
		shown := 0
		for s in r.launches[most].sites {
			// The probe also saw the last frame, in which the program shuts down.
			if s.kind == "heap" && r.launches[most].metrics["heap.allocs"] == 0 do continue
			if shown == 8 { fmt.println("  ... and more places, see evidence.json"); break }
			shown += 1
			fmt.printfln("  allocates (%s) %6d x, %9d bytes  %s  %s", s.kind, s.allocs, s.bytes, s.place, s.procedure)
		}
	}

	fmt.println()
	for p in e.promises {
		fmt.printfln("[%s] %s: %s", OUTCOME_NAMES[p.outcome], p.id, p.says)
		unselected := 0
		for v in p.verdicts {
			g := v.gate
			if v.reason == NOT_SELECTED { unselected += 1; continue }
			fmt.printf("    %-13s %s %s", OUTCOME_NAMES[v.outcome], g.scenario, g.metric)
			if v.seen > 0 && g.metric != "digest" do fmt.printf("  %s", spread(v.low, v.high))
			fmt.printf("  %s", limit(g))
			if v.reason != "" do fmt.printf("  (%s)", v.reason)
			if g.optional do fmt.print("  [optional]")
			fmt.println()
		}
		if unselected > 0 do fmt.printfln("    %d gates not selected", unselected)
	}
	if e.partial do fmt.println("PARTIAL: some scenarios were not selected")
}

@(private = "file")
worst_launch :: proc(launches: []Launch, metric: string) -> (worst: int) {
	for l, i in launches do if l.metrics[metric] > launches[worst].metrics[metric] do worst = i
	return
}

@(private = "file")
slowest :: proc(launches: []Launch) {
	n := worst_launch(launches, "work.max_ms")
	for s, i in launches[n].slowest {
		if i == 0 do fmt.printfln("  slowest frames, launch %d", n + 1)
		names, _ := slice.map_keys(s.phases, context.temp_allocator)
		slice.sort(names)
		fmt.printf("    #%-6d %s ms:", s.frame, number(s.work_ms))
		for name in names do if s.phases[name] >= 0.01 do fmt.printf(" %s %s", name, number(s.phases[name]))
		fmt.printfln("; %d steps, preempted %d, faults %d, heap %d", s.steps, s.preempted, s.faults, s.heap_allocs)
	}
}

@(private = "file")
cell :: proc(values: [dynamic]f64) -> string {
	if len(values) == 0 do return "-"
	v := values[:]
	slice.sort(v)
	middle := number(percentile(v, 50))
	if v[0] == v[len(v) - 1] do return middle
	return fmt.tprintf("%s (%s)", middle, spread(v[0], v[len(v) - 1]))
}

// Quantities with percentiles get one row each; single numbers follow.
@(private = "file")
table :: proc(values: map[string][dynamic]f64, all: bool) {
	keys, _ := slice.map_keys(values)
	slice.sort(keys)
	fmt.printfln("  %-20s %-24s %-24s %-24s %s", "", "p50", "p95", "p99", "max")
	singles: [dynamic]string
	for k in keys {
		if strings.contains(k, ".max_") {
			name, unit := k[:strings.index(k, ".max_")], k[strings.index(k, ".max_") + 5:]
			// A phase that never reaches 10 us is noise in the summary.
			if !all && (name == "phase.wait" || slice.max(values[k][:]) == 0 || unit == "ms" && slice.max(values[k][:]) < 0.01) do continue
			fmt.printfln("  %-20s %-24s %-24s %-24s %s", fmt.tprintf("%s %s", name, unit), cell(values[fmt.tprintf("%s.p50_%s", name, unit)]), cell(values[fmt.tprintf("%s.p95_%s", name, unit)]), cell(values[fmt.tprintf("%s.p99_%s", name, unit)]), cell(values[k]))
		} else if !strings.contains(k, ".p50_") && !strings.contains(k, ".p95_") && !strings.contains(k, ".p99_") do append(&singles, k)
	}
	ALWAYS :: "frames.count frames.missed frames.dropped heap.allocs sim.ticks_per_second"
	DETAIL :: "probe.cost_ms sim.steps sim.ns_per_tick heap.most_per_frame heap.frames os.preempted os.faults_per_frame os.run_delay_ms"
	for k in singles {
		if !all && (strings.contains(DETAIL, k) || slice.max(values[k][:]) == 0 && !strings.contains(ALWAYS, k)) do continue
		fmt.printfln("  %-28s %s", k, cell(values[k]))
	}
}

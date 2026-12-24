package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"

// Comparing two builds is the work of rplens (the Rust Performance Lens): it
// launches both in random pairs, demands equal results and puts an interval
// on the difference. This command is what rplens launches: it measures one
// scenario once and reports the numbers as rplens probe events.

@(private = "file")
Header :: struct { event: string, schema_version: int, process_id: int, clock: string }
@(private = "file")
Counter :: struct { event, metric, unit: string, value: f64, operation, trigger: Maybe(string) }
@(private = "file")
Finish :: struct { event, endpoint: string, work_units: f64, output_digest: string, event_count, dropped: int }

RPLENS_ENDPOINT :: "oplens.launch"

// "work.p99_ms" is in ms, "output.max_bytes" in bytes.
metric_unit :: proc(metric: string) -> string {
	switch {
	case strings.has_suffix(metric, "_ms"): return "ms"
	case strings.has_suffix(metric, "bytes"): return "bytes"
	case metric == "sim.ns_per_tick": return "ns"
	case metric == "sim.ticks_per_second": return "ticks_per_second"
	}
	return "count"
}

rplens_events :: proc(l: Launch, pid: int, units: f64) -> string {
	b := strings.builder_make()
	count := 0
	line :: proc(b: ^strings.Builder, count: ^int, v: any) {
		text, err := json.marshal(v)
		assert(err == nil)
		strings.write_string(b, string(text))
		strings.write_byte(b, '\n')
		count^ += 1
	}
	line(&b, &count, Header{"header", 1, pid, "process_monotonic_ns"})
	names, _ := slice.map_keys(l.metrics)
	slice.sort(names)
	for name in names {
		// rplens keeps names that start with "phase." for itself.
		sent := fmt.aprintf("frame.%s", name) if strings.has_prefix(name, "phase.") else name
		line(&b, &count, Counter{event = "counter", metric = sent, unit = metric_unit(name), value = l.metrics[name]})
	}
	line(&b, &count, Finish{"finish", RPLENS_ENDPOINT, units, sha256(transmute([]u8)l.digest), count, 0})
	return strings.to_string(b)
}

command_bridge :: proc(o: Options) -> int {
	c := must_load(o)
	if len(o.scenarios) != 1 do fatal("bridge needs one --scenario")
	id := o.scenarios[0]
	s := c.scenarios[id]
	if s.digest == .None do fatal("scenario %s declares no digest, so a comparison could not tell whether both builds did the same", id)
	target := os.get_env("RPLENS_PROBE_DIR", context.allocator)
	if target == "" do fatal("RPLENS_PROBE_DIR is not set: this command is meant to be launched by rplens")
	if why := unavailable(c, s); why != "" do fatal("%s", why)
	name := o.exe if o.exe != "" else s.command[0]
	program := find_program(name, c.root)
	if program == "" do fatal("%s not found", name)

	dir := fmt.aprintf("%s/bridge-%d-%d", c.output, time.time_to_unix(time.now()), os.get_pid())
	dir, _ = filepath.clean(dir, context.allocator)
	l := launch(c, id, s, program, dir, 0)
	if l.problem != "" do fatal("%s", l.problem)
	if l.digest == "" do fatal("the program reported no digest")
	path := fmt.aprintf("%s/%d.jsonl", target, os.get_pid())
	if err := os.write_entire_file(path, rplens_events(l, os.get_pid(), 1)); err != nil do fatal("cannot write %s", path)
	fmt.println(l.digest)
	return 0
}

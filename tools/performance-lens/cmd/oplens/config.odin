package main

import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:reflect"
import "core:slice"
import "core:strings"

// The configuration is JSON5, so it may contain comments.

CONFIG_SCHEMA :: 1

Kind :: enum {
	Headless, // no terminal at all
	Pty,      // a simulated terminal that answers queries and reads instantly
	Latency,  // Pty, with scripted input
	Terminal, // inside a real terminal
	Replay,   // output captured from a simulated terminal, played into a real one
}

Digest_Source :: enum { None, Probe, Output }

Scenario :: struct {
	kind:          Kind,
	about:         string,
	command:       []string,
	env:           map[string]string,
	launches:      int, // 5
	warmup_frames: int,
	timeout_ms:    int, // 60000
	digest:        Digest_Source, // what proves that two runs did the same
	cols, rows:    int, // 120 x 40
	cell_w, cell_h: int, // 8 x 16
	run_ms:        int, // after this long, send `quit`; 0: the program ends by itself
	quit:          string,
	read_bytes_per_ms: int, // Pty and Latency: how fast the simulated terminal reads; 0: at once

	// Latency: `send` makes `expect` appear in the output, `reset` removes it.
	send, expect, reset: string,
	samples:       int, // 100

	deadline_ms:   f64, // the configuration's, if 0
	interval_ms:   f64, // Replay: time between frames; the deadline if 0
}

Gate :: struct {
	scenario: string,
	metric:   string,
	max, min: Maybe(f64),
	equals:   string, // for the metric "digest"
	optional: bool, // reported, but does not decide the result
	why:      string,
}

Promise :: struct {
	id:    string,
	says:  string, // what the player notices
	gates: []Gate,
}

Quiet :: struct {
	max_cpu_pressure: f64, // percent of the run in which some task waited for a processor
	max_slowdown:     f64, // percent by which a fixed calculation may exceed its best time
}

Config :: struct {
	schema:       int,
	project:      string,
	root:         string, // relative to the configuration; commands run here
	output:       string, // relative to root
	deadline_ms:  f64,
	quiet:        Quiet,
	terminal:     []string, // command that runs its arguments in a real terminal
	terminal_needs: []string, // programs that command cannot do without
	scenarios:    map[string]Scenario,
	promises:     []Promise,
}

// json.unmarshal ignores keys and names of an enum that it does not know. A
// misspelt budget must not quietly disappear.
unknown_key :: proc(v: json.Value, type: ^reflect.Type_Info, path: string) -> string {
	ti := reflect.type_info_base(type)
	#partial switch value in v {
	case json.Object:
		#partial switch info in ti.variant {
		case reflect.Type_Info_Struct:
			for key, child in value {
				field := reflect.struct_field_by_name(ti.id, key)
				if field.type == nil do return fmt.tprintf("%s.%s", path, key)
				if bad := unknown_key(child, field.type, fmt.tprintf("%s.%s", path, key)); bad != "" do return bad
			}
		case reflect.Type_Info_Map:
			for key, child in value do if bad := unknown_key(child, info.value, fmt.tprintf("%s.%s", path, key)); bad != "" do return bad
		}
	case json.String:
		if info, is_enum := ti.variant.(reflect.Type_Info_Enum); is_enum && !slice.contains(info.names, value) do return fmt.tprintf("%s: %q, expected one of %s", path, value, strings.join(info.names, ", ", context.temp_allocator))
	case json.Array:
		if info, ok := ti.variant.(reflect.Type_Info_Slice); ok {
			for child, i in value do if bad := unknown_key(child, info.elem, fmt.tprintf("%s[%d]", path, i)); bad != "" do return bad
		}
	}
	return ""
}

// JSON5 can write NaN, which is neither above nor below any limit.
@(private = "file")
is_finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

parse_config :: proc(text: []u8) -> (c: Config, problem: string) {
	value, err := json.parse(text, .JSON5)
	if err != nil do return c, fmt.tprintf("not valid JSON5: %v", err)
	if bad := unknown_key(value, type_info_of(Config), ""); bad != "" do return c, fmt.tprintf("unknown setting %s", bad[1:])
	if e := json.unmarshal(text, &c, .JSON5); e != nil do return c, fmt.tprintf("cannot read a setting: %v", e)

	if c.schema != CONFIG_SCHEMA do return c, fmt.tprintf("schema must be %d", CONFIG_SCHEMA)
	if c.deadline_ms <= 0 || !is_finite(c.deadline_ms) do return c, "deadline_ms must be above 0"
	if len(c.scenarios) == 0 do return c, "no scenarios"
	if c.output == "" do c.output = ".oplens"
	if !is_finite(c.quiet.max_cpu_pressure) || !is_finite(c.quiet.max_slowdown) do return c, "quiet must hold numbers"
	if c.quiet.max_cpu_pressure == 0 do c.quiet.max_cpu_pressure = 10
	if c.quiet.max_slowdown == 0 do c.quiet.max_slowdown = 25
	for id, &s in c.scenarios {
		if strings.contains_any(id, "/ .") || id == "" do return c, fmt.tprintf("scenario name %q may not contain spaces, dots or slashes", id)
		if len(s.command) == 0 do return c, fmt.tprintf("scenario %s has no command", id)
		if s.launches == 0 do s.launches = 5
		if s.timeout_ms == 0 do s.timeout_ms = 60_000
		if s.cols == 0 do s.cols = 120
		if s.rows == 0 do s.rows = 40
		if s.cell_w == 0 do s.cell_w = 8
		if s.cell_h == 0 do s.cell_h = 16
		if s.samples == 0 do s.samples = 100
		if s.deadline_ms == 0 do s.deadline_ms = c.deadline_ms
		if s.interval_ms == 0 do s.interval_ms = s.deadline_ms
		if !is_finite(s.deadline_ms) || !is_finite(s.interval_ms) || s.deadline_ms < 0 || s.interval_ms < 0 || s.launches < 0 || s.warmup_frames < 0 || s.timeout_ms < 0 || s.run_ms < 0 || s.read_bytes_per_ms < 0 do return c, fmt.tprintf("scenario %s has a negative or endless number", id)
		if s.run_ms > 0 && s.run_ms >= s.timeout_ms do return c, fmt.tprintf("scenario %s: run_ms must be below timeout_ms", id)
		if s.kind == .Latency && (s.send == "" || s.expect == "" || s.reset == "") do return c, fmt.tprintf("scenario %s needs send, expect and reset", id)
	}
	seen: map[string]bool
	for p in c.promises {
		if p.id == "" || seen[p.id] do return c, fmt.tprintf("promise id %q is empty or used twice", p.id)
		seen[p.id] = true
		decides := false
		for g in p.gates {
			decides ||= !g.optional
			low, high := g.min.? or_else min(f64), g.max.? or_else max(f64)
			if !is_finite(low) || !is_finite(high) || low > high do return c, fmt.tprintf("gate %s %s has limits that nothing or everything meets", g.scenario, g.metric)
			if g.scenario not_in c.scenarios do return c, fmt.tprintf("promise %s names an unknown scenario %q", p.id, g.scenario)
			if g.metric != "digest" && !is_metric(g.metric) do return c, fmt.tprintf("promise %s: there is no metric %q", p.id, g.metric)
			if g.metric != "digest" && g.max == nil && g.min == nil do return c, fmt.tprintf("gate %s %s has neither max nor min", g.scenario, g.metric)
		}
		if !decides do return c, fmt.tprintf("promise %s has no gate that decides it", p.id)
	}
	return c, ""
}

load_config :: proc(path: string) -> (c: Config, problem: string) {
	text, err := os.read_entire_file(path, context.allocator)
	if err != nil do return c, fmt.tprintf("cannot read %s: %v", path, err)
	c, problem = parse_config(text)
	if problem != "" do return c, fmt.tprintf("%s: %s", path, problem)
	if !filepath.is_abs(c.root) {
		absolute, _ := filepath.abs(path, context.allocator)
		c.root, _ = filepath.join({filepath.dir(absolute), c.root})
	}
	if !os.is_dir(c.root) do return c, fmt.tprintf("root %s is not a directory", c.root)
	if !filepath.is_abs(c.output) do c.output, _ = filepath.join({c.root, c.output})
	return c, ""
}

package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Carrying out scenarios and collecting their evidence.

Evidence :: struct {
	schema:       int,
	lens:         string, // hash of the oplens executable
	created:      string,
	project:      string,
	config:       string,
	config_sha256: string,
	deadline_ms:  f64,
	partial:      bool, // some scenarios were not selected
	host:         Host,
	results:      map[string]Result,
	promises:     []Judged_Promise,
}

run_headless :: proc(s: Scenario, program, root, dir: string, env: map[string]string) -> (problem: string) {
	open :: proc(path: string, flags: posix.O_Flags) -> posix.FD {
		return posix.open(strings.clone_to_cstring(path), flags + {.CLOEXEC}, {.IRUSR, .IWUSR})
	}
	in_ := open("/dev/null", {})
	out := open(fmt.tprintf("%s/stdout.txt", dir), {.WRONLY, .CREAT, .TRUNC})
	err := open(fmt.tprintf("%s/stderr.txt", dir), {.WRONLY, .CREAT, .TRUNC})
	defer for fd in ([]posix.FD{in_, out, err}) do posix.close(fd)
	p, started := start_process(program, s.command, root, env, {in_, out, err})
	if !started do return "cannot start a process"
	begun := time.tick_now()
	for !poll_process(&p) {
		if time.tick_since(begun) > time.Duration(s.timeout_ms) * time.Millisecond {
			stop_process(&p)
			return fmt.aprintf("still running after %d ms", s.timeout_ms)
		}
		time.sleep(2 * time.Millisecond)
	}
	return exit_problem(p)
}

// One launch of a scenario, in its own directory below `run_dir`.
launch :: proc(c: Config, id: string, s: Scenario, program, run_dir: string, n: int) -> (l: Launch) {
	l.raw = fmt.aprintf("%s-%d", id, n + 1)
	dir := fmt.aprintf("%s/%s", run_dir, l.raw)
	if err := os.make_directory_all(dir); err != nil do return {problem = fmt.aprintf("cannot create %s: %v", dir, err)}
	log_path := fmt.aprintf("%s/log.tsv", dir)
	env: map[string]string
	for k, v in s.env do env[k] = v
	env["OPLENS_LOG"] = log_path
	env["OPLENS_WARMUP"] = fmt.aprint(s.warmup_frames)

	l.conditions.load_before = load_average()
	control := control_ms()
	output_digest: string
	stalled, begun := cpu_stall_us(), time.tick_now()
	switch s.kind {
	case .Headless: l.problem = run_headless(s, program, c.root, dir, env)
	case .Pty, .Latency:
		screen: Screen
		screen, l.problem = run_pty(s, program, c.root, dir, env, &l)
		if len(screen.frame_bytes) > 0 do output_digest = fmt.aprintf("%016x", screen.hash)
	case .Terminal:
		l.problem = run_in_terminal(c, s, slice.concatenate([][]string{{program}, s.command[1:]}), dir, env)
	case .Replay: l.problem = run_replay(c, s, program, dir, env, &l)
	}
	elapsed := time.duration_microseconds(time.tick_since(begun))
	l.conditions.cpu_pressure = 100 * f64(cpu_stall_us() - stalled) / max(elapsed, 1)
	l.conditions.control_ms = max(control, control_ms())
	if l.problem != "" do return

	if s.digest == .Output do l.digest = output_digest
	if !os.exists(log_path) {
		NONE :: "no probe log: the program was built without -define:OPLENS=true, or never calls oplens.begin()"
		// What was seen from outside is true all the same, so a released build can be measured.
		if s.kind == .Pty || s.kind == .Latency do l.unprobed = NONE
		else do l.problem = NONE
		return
	}
	log: Log
	log, l.problem = parse_log(read_text(log_path))
	if l.problem != "" do return
	metrics: map[string]f64
	metrics, l.problem = measure_frames(log, s.warmup_frames, s.deadline_ms)
	if l.problem == "" do l.slowest = slowest_frames(log, s.warmup_frames)
	for k, v in l.metrics do metrics[k] = v
	if s.kind == .Headless do delete_key(&metrics, "steps.catch_up") // frames are batches there
	l.metrics, l.notes, l.sites = metrics, log.notes, log.sites
	if s.digest == .Probe do l.digest = log.digest
	return
}

// Of everything in a scenario that changes what its numbers mean.
settings_hash :: proc(s: Scenario) -> string {
	s := s
	s.about, s.launches, s.timeout_ms = "", 0, 0
	text, err := json.marshal(s, {sort_maps_by_key = true})
	assert(err == nil)
	return sha256(text)
}

// Launches take turns between scenarios, so that a busy moment on the machine
// does not fall on one scenario alone.
measure :: proc(c: Config, config_path: string, selected: []string, run_dir: string) -> (e: Evidence) {
	e.schema, e.project, e.deadline_ms = EVIDENCE_SCHEMA, c.project, c.deadline_ms
	e.lens = sha256_file("/proc/self/exe")
	e.config, e.config_sha256 = config_path, sha256_file(config_path)
	e.created, _ = time.time_to_rfc3339(time.now(), 0, false)
	e.host = read_host()

	ids, _ := slice.map_keys(c.scenarios)
	slice.sort(ids)
	programs: map[string]string
	launches: map[string][]Launch
	rounds := 0
	live := bool(posix.isatty(2))
	for id in ids {
		if len(selected) > 0 && !slice.contains(selected, id) { e.partial = true; continue }
		s := c.scenarios[id]
		r := Result{command = s.command, settings = settings_hash(s)}
		program := find_program(s.command[0], c.root)
		if program == "" do r.not_run = fmt.aprintf("%s not found: build it first", s.command[0])
		else if why := unavailable(c, s); why != "" do r.not_run = why
		else {
			r.executable_sha256 = sha256_file(program)
			programs[id] = program
			launches[id] = make([]Launch, s.launches)
			rounds = max(rounds, s.launches)
		}
		e.results[id] = r
	}
	for n in 0 ..< rounds do for id in ids {
		if id not_in programs || n >= len(launches[id]) do continue
		if live do fmt.eprintf("\r\e[K%s %d/%d", id, n + 1, len(launches[id]))
		launches[id][n] = launch(c, id, c.scenarios[id], programs[id], run_dir, n)
	}
	if live do fmt.eprint("\r\e[K")

	fastest := max(f64)
	for _, list in launches do for l in list do fastest = min(fastest, l.conditions.control_ms)
	for id, list in launches {
		for &l in list {
			slower := 100 * (l.conditions.control_ms / fastest - 1)
			switch {
			case l.conditions.cpu_pressure > c.quiet.max_cpu_pressure:
				l.noisy = fmt.aprintf("tasks waited for a processor %.0f%% of the time", l.conditions.cpu_pressure)
			case slower > c.quiet.max_slowdown:
				l.noisy = fmt.aprintf("a fixed calculation ran %.0f%% slower than its best", slower)
			}
		}
		r := &e.results[id]
		r.launches = list
		if sha256_file(programs[id]) != r.executable_sha256 {
			for &l in list do l.problem = "the program changed while it was being measured"
		}
	}
	e.promises = judge(c, e.results)
	return
}

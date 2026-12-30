package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"

HELP :: `oplens: speed review for interactive Odin programs

  oplens measure --config FILE [--scenario NAME]... [--out DIR] [--all]
      Launch the scenarios, keep the evidence, judge the promises.
  oplens check RUN_DIR --config FILE [--all]
      Judge evidence that was collected earlier against the configuration.
  oplens bridge --config FILE --scenario NAME [--exe FILE]
      Measure once and report to rplens, which compares two builds.
  oplens advise --config FILE
      Point out heap allocation in the source on the per-frame path. Advice
      only: always exits with 0 if the source could be read.
  oplens doctor --config FILE
      Say what can be measured on this machine, without measuring.

  --all shows every metric instead of the most useful ones.

Exit codes
  0  every promise holds
  1  usage or configuration error; nothing was judged
  2  a promise is broken
  3  inconclusive: the launches disagree, or the machine was too busy to say
  4  evidence is missing: something was not run, not selected, or failed to run`

fatal :: proc(text: string, args: ..any) -> ! {
	fmt.eprintf("oplens: ")
	fmt.eprintfln(text, ..args)
	os.exit(EXIT_ERROR)
}

Options :: struct {
	config, out, exe: string,
	scenarios:   [dynamic]string,
	all:         bool,
	rest:        [dynamic]string,
}

parse_options :: proc(args: []string) -> (o: Options) {
	for i := 0; i < len(args); i += 1 {
		value :: proc(args: []string, i: ^int) -> string {
			if i^ + 1 >= len(args) do fatal("%s needs a value", args[i^])
			i^ += 1
			return args[i^]
		}
		switch args[i] {
		case "--config": o.config = value(args, &i)
		case "--exe": o.exe = value(args, &i)
		case "--out": o.out = value(args, &i)
		case "--scenario": append(&o.scenarios, value(args, &i))
		case "--all": o.all = true
		case:
			if strings.has_prefix(args[i], "--") do fatal("unknown option %s", args[i])
			append(&o.rest, args[i])
		}
	}
	return
}

must_load :: proc(o: Options) -> Config {
	if o.config == "" do fatal("--config is needed")
	c, problem := load_config(o.config)
	if problem != "" do fatal("%s", problem)
	for s in o.scenarios do if s not_in c.scenarios do fatal("unknown scenario %s", s)
	return c
}

write_evidence :: proc(e: Evidence, dir: string) {
	text, err := json.marshal(e, {pretty = true, sort_maps_by_key = true, use_enum_names = true})
	if err != nil do fatal("cannot encode the evidence: %v", err)
	if werr := os.write_entire_file(fmt.tprintf("%s/evidence.json", dir), text); werr != nil do fatal("cannot write the evidence: %v", werr)
}

command_measure :: proc(o: Options) -> int {
	c := must_load(o)
	dir := o.out
	if dir == "" do dir = fmt.aprintf("%s/%d-%d", c.output, time.time_to_unix(time.now()), os.get_pid())
	if !filepath.is_abs(dir) {
		here, _ := os.get_working_directory(context.allocator)
		dir, _ = filepath.join({here, dir})
	}
	if os.exists(dir) do fatal("%s exists already", dir)
	if err := os.make_directory_all(dir); err != nil do fatal("cannot create %s: %v", dir, err)
	e := measure(c, o.config, o.scenarios[:], dir)
	write_evidence(e, dir)
	report(e, o.all)
	fmt.printfln("evidence: %s", dir)
	return exit_code(e.promises)
}

command_check :: proc(o: Options) -> int {
	if len(o.rest) != 1 do fatal("check needs the directory of one run")
	c := must_load(o)
	text, err := os.read_entire_file(fmt.tprintf("%s/evidence.json", o.rest[0]), context.allocator)
	if err != nil do fatal("cannot read the evidence: %v", err)
	e: Evidence
	if uerr := json.unmarshal(text, &e); uerr != nil do fatal("cannot understand the evidence: %v", uerr)
	if e.schema != EVIDENCE_SCHEMA do fatal("evidence schema %d, expected %d", e.schema, EVIDENCE_SCHEMA)
	for id, &r in e.results {
		s, known := c.scenarios[id]
		if known && r.settings != settings_hash(s) do r.not_run = "the scenario was measured with other settings, so measure it again"
	}
	e.promises = judge(c, e.results)
	report(e, o.all)
	return exit_code(e.promises)
}

command_advise :: proc(o: Options) -> int {
	c := must_load(o)
	if len(c.advise.packages) == 0 do fatal("the configuration names no packages to read under advise")
	for p in c.advise.packages {
		advice, problem := advise(fmt.tprintf("%s/%s", c.root, p), c.advise.loops, c.advise.hot)
		if problem != "" do fatal("%s", problem)
		fmt.printfln("%s: %d places to look at", p, len(advice))
		for a in advice do fmt.printfln("  %s:%d  %s: %s%s", a.file, a.line, a.procedure, a.text, " (conditional)" if a.guarded else "")
	}
	return 0
}

command_doctor :: proc(o: Options) -> int {
	c := must_load(o)
	missing := 0
	for id, s in c.scenarios {
		status := "ready"
		if find_program(s.command[0], c.root) == "" do status = fmt.tprintf("%s not found: build it first", s.command[0])
		else if why := unavailable(c, s); why != "" do status = why
		if status != "ready" do missing += 1
		fmt.printfln("%-20s %-9v %s", id, s.kind, status)
	}
	h := read_host()
	if h.on_mains == "no" do fmt.println("on battery: the clock speed will vary")
	if h.governor == "powersave" || h.governor == "schedutil" do fmt.printfln("governor %s: short frames may run at a low clock speed, as they would for a player", h.governor)
	return 0 if missing == 0 else 4
}

main :: proc() {
	if len(os.args) < 2 { fmt.println(HELP); os.exit(EXIT_ERROR) }
	o := parse_options(os.args[2:])
	switch os.args[1] {
	case "measure": os.exit(command_measure(o))
	case "check": os.exit(command_check(o))
	case "bridge": os.exit(command_bridge(o))
	case "replay": os.exit(command_replay(o)) // runs inside the terminal
	case "advise": os.exit(command_advise(o))
	case "doctor": os.exit(command_doctor(o))
	case "help", "--help", "-h": fmt.println(HELP)
	case: fatal("unknown command %s; see oplens help", os.args[1])
	}
}

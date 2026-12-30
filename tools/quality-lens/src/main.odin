package main

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"

HELP :: `oqlens: code-quality evidence for Odin projects

Usage: oqlens <command> [options]

  verify     run the gates: odinfmt, odin check, vet, tests, sanitized tests
  measure    the four headings: complexity, structure, reduction, tests
  findings   static and architecture rules
  check      all of the above, for CI
  compare    what changed under the four headings: oqlens compare BEFORE AFTER,
             each a report of measure or check, a git revision, or . for the files as they are
  baseline   accept the current findings by writing the baseline file
  rules      list the rules, or explain one: oqlens rules <id>
  version    print the version

Options
  --config FILE     default: oqlens.json5 in this directory or a parent
  --root DIR        measure this directory instead of the config's project_root
  --baseline FILE   accepted findings; overrides the config
  --out DIR         write <command>.json there; overrides the config's output_dir
  --all             also list informational and accepted findings
  --fail-if-worse   compare: exit 1 when a heading got plainly worse, 3 when one is unknown

Exit codes: 0 pass, 1 failed gate or new finding, 2 usage or config error,
3 evidence is missing. The measured project is only read.`

Options :: struct {
	command, config, root, baseline, out: string,
	operands:                             [dynamic]string, // a rule, or the two sides of a comparison
	all, fail_if_worse:                   bool,
}

main :: proc() {
	os.exit(run())
}

run :: proc() -> int {
	// Everything lives until the command ends.
	arena: virtual.Arena
	if err := virtual.arena_init_growing(&arena); err != nil do return fail("out of memory: %v", err)
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)

	options, problem := parse_options(os.args[1:])
	if problem != "" do return fail("%s\n\n%s", problem, HELP)
	switch options.command {
	case "help":
		fmt.println(HELP)
		return lens.EXIT_PASS
	case "version":
		fmt.println("oqlens", lens.TOOL_VERSION)
		return lens.EXIT_PASS
	case "rules":
		return print_rules(options.operands[:])
	case "compare":
		if len(options.operands) != 2 do return fail("compare needs two reports or revisions")
	}
	return analyse(options)
}

fail :: proc(format: string, args: ..any) -> int {
	fmt.eprint("oqlens: ")
	fmt.eprintfln(format, ..args)
	return lens.EXIT_USAGE
}

parse_options :: proc(args: []string) -> (options: Options, problem: string) {
	if len(args) == 0 do return {command = "help"}, ""
	options.command = args[0]
	if options.command == "--help" || options.command == "-h" do options.command = "help"
	commands := [?]string{"help", "version", "rules", "verify", "measure", "findings", "check", "baseline", "compare"}
	if !slice.contains(commands[:], options.command) do return options, fmt.aprintf("unknown command %q", options.command)
	for i := 1; i < len(args); i += 1 {
		target: ^string
		switch args[i] {
		case "--config": target = &options.config
		case "--root": target = &options.root
		case "--baseline": target = &options.baseline
		case "--out": target = &options.out
		case "--all":
			options.all = true
			continue
		case "--fail-if-worse":
			options.fail_if_worse = true
			continue
		case "--help", "-h":
			options.command = "help"
			return
		case:
			if (options.command != "rules" && options.command != "compare") || strings.has_prefix(args[i], "-") do return options, fmt.aprintf("unknown option %q", args[i])
			append(&options.operands, args[i])
			continue
		}
		if i + 1 >= len(args) do return options, fmt.aprintf("%s needs a value", args[i])
		i += 1
		target^ = args[i]
	}
	return
}

analyse :: proc(options: Options) -> int {
	config, config_path, problem := resolve_config(options)
	if problem != "" do return fail("%s", problem)

	runner: lens.Runner
	if err := lens.runner_init(&runner, time.Duration(config.timeout_seconds) * time.Second); err != nil {
		return fail("cannot create a temporary directory: %v", err)
	}
	defer lens.runner_destroy(&runner)
	if options.command == "compare" do return compare(options, config, &runner)

	project, load_problem := lens.load_project(config.project_root, config, &runner)
	if load_problem != "" do return fail("%s", load_problem)

	sections: lens.Sections
	switch options.command {
	case "verify": sections = {.Gates}
	case "measure": sections = {.Measurements}
	case "findings": sections = {.Findings}
	case "check": sections = {.Gates, .Measurements, .Findings}
	case "baseline": sections = {.Measurements, .Findings}
	}
	if options.command == "baseline" && config.baseline == "" do return fail("name the baseline file with --baseline or in the config")
	accepted: lens.Baseline
	if options.command != "baseline" && options.command != "verify" && config.baseline != "" {
		accepted, problem = lens.load_baseline(config.baseline)
		if problem != "" do return fail("%s", problem)
	}

	report := lens.analyse(project, options.command, sections)
	report.project.config = config_path
	if options.command == "baseline" {
		if problem = lens.write_baseline(config.baseline, report.findings); problem != "" do return fail("%s", problem)
		fmt.printfln("%d findings accepted in %s", len(report.findings), config.baseline)
		for gap in report.gaps do fmt.printfln("  not covered, evidence is missing: %s: %s", gap.scope, gap.reason)
		return lens.EXIT_PASS
	}
	if accepted.schema != "" {
		report.baseline.path = config.baseline
		report.baseline.accepted, report.baseline.stale = lens.apply_baseline(accepted, report.findings)
	}
	lens.decide(&report, config)
	lens.print_report(&report, options.all)
	if problem = save(config, options.command, report); problem != "" do return fail("%s", problem)
	return report.decision.exit_code
}

save :: proc(config: lens.Config, name: string, value: any) -> (problem: string) {
	if config.output_dir == "" do return ""
	if err := os.make_directory_all(config.output_dir); err != nil && !os.is_directory(config.output_dir) {
		return fmt.aprintf("cannot create %s: %v", config.output_dir, err)
	}
	path := fmt.aprintf("%s/%s.json", config.output_dir, name)
	if problem = lens.write_json(path, value); problem == "" do fmt.printfln("\nReport: %s", path)
	return
}

// Both sides are measured with the same config unless they are reports.
compare :: proc(options: Options, config: lens.Config, runner: ^lens.Runner) -> int {
	reports: [2]lens.Report
	for side, i in options.operands {
		problem: string
		if os.is_file(side) {
			reports[i], problem = lens.load_report(side)
		} else {
			root := config.project_root
			if side != "." do root, problem = lens.checkout_revision(runner, root, side)
			project: ^lens.Project
			if problem == "" do project, problem = lens.load_project(root, config, runner)
			if problem == "" do reports[i] = lens.analyse(project, "measure", {.Measurements})
		}
		if problem != "" do return fail("%s", problem)
		for gap in reports[i].gaps do fmt.printfln("Missing evidence in %s: %s: %s", side, gap.scope, gap.reason)
	}
	comparison := lens.compare_reports(&reports[0], &reports[1], options.operands[0], options.operands[1])
	lens.print_comparison(&comparison)
	if problem := save(config, "compare", comparison); problem != "" do return fail("%s", problem)
	return lens.comparison_exit_code(&comparison) if options.fail_if_worse else lens.EXIT_PASS
}

// Paths in the config are relative to the config file, paths on the command
// line to the working directory.
resolve_config :: proc(options: Options) -> (config: lens.Config, path, problem: string) {
	working_directory, err := os.get_working_directory(context.allocator)
	if err != nil do return config, "", fmt.aprintf("cannot tell the working directory: %v", err)
	absolute :: proc(base, path: string) -> string {
		return path if path == "" || os.is_absolute_path(path) else fmt.aprintf("%s/%s", base, path)
	}
	if options.config != "" {
		path = absolute(working_directory, options.config)
	} else if found, ok := lens.find_config(working_directory); ok {
		path = found
	}
	if path == "" {
		config = lens.default_config()
		config.project_root = working_directory
	} else {
		config, problem = lens.load_config(path)
		if problem != "" do return
		base := path[:strings.last_index_byte(path, '/')]
		config.project_root = absolute(base, config.project_root)
		config.output_dir = absolute(base, config.output_dir)
		config.baseline = absolute(base, config.baseline)
	}
	if options.root != "" do config.project_root = absolute(working_directory, options.root)
	if options.out != "" do config.output_dir = absolute(working_directory, options.out)
	if options.baseline != "" do config.baseline = absolute(working_directory, options.baseline)
	return
}

print_rules :: proc(operands: []string) -> int {
	topic := operands[0] if len(operands) > 0 else ""
	for rule in lens.RULES {
		if topic == "" {
			fmt.printfln("%-7s %-45s %s", rule.level, rule.id, rule.summary)
		} else if rule.id == topic {
			fmt.printfln("%s (%s)\n\n%s\n\nWhy: %s\n\nLimits: %s\n\nSource: %s", rule.id, rule.level, rule.summary, rule.rationale, rule.limits, rule.source)
			return lens.EXIT_PASS
		}
	}
	return lens.EXIT_PASS if topic == "" else fail("unknown rule %q", topic)
}

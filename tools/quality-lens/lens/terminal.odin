package lens

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"

// Prints what a reader needs to act on. `all` also lists accepted and
// informational findings instead of counting them.
print_report :: proc(report: ^Report, all: bool) {
	fmt.printfln("oqlens %s: %s (%d packages, %d files, %d procedures)", report.command, report.project.root, report.project.packages, report.project.files, report.project.procedures)
	if slice.contains(report.sections, "gates") do print_gates(report.gates)
	if slice.contains(report.sections, "measurements") do print_measurements(&report.measurements)
	print_findings(report, all)
	if len(report.gaps) > 0 {
		fmt.println("\nMissing evidence")
		for gap in report.gaps do fmt.printfln("  %s: %s", gap.scope, gap.reason)
	}
	if len(report.idle_patterns) > 0 do fmt.printfln("\nPatterns of the config that match no file: %s", strings.join(report.idle_patterns, ", "))
	if report.baseline.path != "" {
		fmt.printfln("\nBaseline: %d findings accepted, %d entries no longer found", report.baseline.accepted, report.baseline.stale)
	}
	fmt.printfln("\n%s (exit code %d)", strings.to_upper(report.decision.status), report.decision.exit_code)
	for reason, i in report.decision.reasons {
		if i == 10 {
			fmt.printfln("  and %d more", len(report.decision.reasons) - i)
			break
		}
		fmt.printfln("  %s", reason)
	}
}

@(private = "file")
print_gates :: proc(gates: []Gate_Result) {
	fmt.println("\nGates")
	for gate in gates {
		status := gate.status
		switch status {
		case "pass": status = "pass   "
		case "fail": status = "FAIL   "
		case "not_run": status = "not run"
		}
		optional := "" if gate.required || gate.status == "not_run" else " (optional)"
		fmt.printfln("  %s  %-14s %s%s%s%s", status, gate.gate, gate.package_path, optional, ": " if gate.reason != "" else "", gate.reason)
		if gate.status == "pass" do continue
		for detail, i in gate.details {
			if i == 5 {
				fmt.printfln("             and %d more in the JSON report", len(gate.details) - i)
				break
			}
			fmt.printfln("             %s", detail)
		}
	}
}

// The four headings, each with its numbers and then where to look.
@(private = "file")
print_measurements :: proc(m: ^Measurements) {
	for aim in AIMS {
		fmt.printfln("\n== %s", aim[1])
		for metric in m.aims {
			if metric.aim != aim[0] do continue
			at := fmt.aprintf("  %s", metric.at) if metric.at != "" else ""
			fmt.printfln("  %10s  %s%s", number(metric.value) if metric.known else "unknown", metric.label, at)
		}
		switch aim[0] {
		case "complexity": print_complexity(m)
		case "structure": print_structure(m)
		case "reduction": print_reduction(m)
		case "tests": print_tests(m)
		}
	}
}

@(private = "file")
number :: proc(value: f64) -> string {
	return fmt.aprintf("%.0f" if value == math.trunc(value) else "%.1f", value)
}

// Says when a list is cut short; returns whether it is.
@(private = "file")
cut :: proc(index, limit, total: int) -> bool {
	if index == limit do fmt.printfln("    and %d more in the JSON report", total - limit)
	return index == limit
}

@(private = "file")
print_complexity :: proc(m: ^Measurements) {
	project := make([dynamic]Procedure_Measurement)
	for procedure in m.procedures do if procedure.class == "project" do append(&project, procedure)
	slice.stable_sort_by(project[:], proc(a, b: Procedure_Measurement) -> bool {return a.effort > b.effort})
	fmt.printfln("  Most effort\n    %8s %9s %10s %7s %10s %6s", "effort", "cognitive", "cyclomatic", "nesting", "statements", "params")
	for procedure, i in project {
		if cut(i, 10, len(project)) do break
		fmt.printfln("    %8.0f %9d %10d %7d %10d %6d  %s:%d %s", procedure.effort, procedure.cognitive, procedure.cyclomatic, procedure.nesting, procedure.statements, procedure.parameters, procedure.file, procedure.line, procedure.procedure)
	}
	slice.stable_sort_by(project[:], proc(a, b: Procedure_Measurement) -> bool {return a.cognitive > b.cognitive})
	fmt.printfln("  Most cognitive complexity, and the lines that add most to it")
	for procedure, i in project {
		if cut(i, 10, len(project)) do break
		places := make([dynamic]string)
		for cost in procedure.costs do append(&places, fmt.aprintf("line %d +%d", cost.line, cost.added))
		fmt.printfln("    %8d  %s:%d %s: %s", procedure.cognitive, procedure.file, procedure.line, procedure.procedure, strings.join(places[:], ", "))
	}
}

@(private = "file")
print_structure :: proc(m: ^Measurements) {
	files := make([dynamic]File_Coupling)
	for file in m.coupling.files do if file.class != "test" do append(&files, file)
	slice.stable_sort_by(files[:], proc(a, b: File_Coupling) -> bool {return a.locality < b.locality})
	fmt.printfln("  Files, least local first\n    %8s %8s %5s %9s %7s %5s", "locality", "leverage", "uses", "data only", "used by", "own %")
	for file, i in files {
		if cut(i, 10, len(files)) do break
		fmt.printfln("    %8.1f %8.0f %5d %9d %7d %5.0f  %s%s", file.locality, file.leverage, len(file.uses), file.data_only, len(file.used_by), file.own_percent, file.file, "" if file.known else " (no type information)")
	}
	if len(m.coupling.types) > 0 do fmt.println("  Widely shared types")
	for type, i in m.coupling.types {
		if cut(i, 5, len(m.coupling.types)) do break
		fmt.printfln("    %s (%s:%d): %d members, named by %d procedures in %d files, which use %d each (median)", type.name, type.file, type.line, type.members, type.procedures, type.files, type.median_used)
	}
	for cycle, i in m.coupling.cycles {
		if cut(i, 5, len(m.coupling.cycles)) do break
		fmt.printfln("  Files that depend on each other: %s", strings.join(cycle, ", "))
	}
}

@(private = "file")
print_reduction :: proc(m: ^Measurements) {
	if len(m.usage.unused) > 0 || m.usage.undecided > 0 do fmt.printfln("  Not used by the product (%d more could not be decided, %d lines are switched off by `when`)", m.usage.undecided, m.usage.inactive_lines)
	for item, i in m.usage.unused {
		if cut(i, 15, len(m.usage.unused)) do break
		fmt.printfln("    %s:%d %s %s: %s", item.file, item.line, item.kind, item.name, unused_text(item.status))
	}
	print_copies(&m.clones)
	fmt.println("  Escape hatches in product code")
	for kind in ESCAPE_KINDS {
		count := count_escapes(m.escapes, kind[0], "project")
		if count > 0 do fmt.printfln("    %5d  %s: %s", count, kind[0], kind[1])
	}
}

@(private = "file")
print_copies :: proc(clones: ^Clone_Report) {
	for group, i in clones.groups {
		if i == 0 do fmt.printfln("  Copies (%.1f%% of lines)", clones.percent)
		if cut(i, 5, len(clones.groups)) do break
		places := make([dynamic]string)
		for instance in group.instances do append(&places, fmt.aprintf("%s:%d-%d", instance.file, instance.start_line, instance.end_line))
		fmt.printfln("    %d tokens: %s", group.tokens, strings.join(places[:], ", "))
	}
}

@(private = "file")
print_tests :: proc(m: ^Measurements) {
	c := &m.coverage
	fmt.printfln("  Coverage: %s%s%s", c.status, ", " if c.reason != "" else "", c.reason)
	if c.status == "not_run" do return
	if c.estimated > 0 do fmt.printfln("    %d of the units are estimated: no test program contains their procedures", c.estimated)
	if c.unknown_procedures > 0 do fmt.printfln("    %d procedures are left out because nothing is known about them", c.unknown_procedures)
	missed := make([dynamic]Procedure_Coverage)
	for procedure in c.procedures do if procedure.class == "project" && procedure.covered < procedure.units do append(&missed, procedure)
	slice.stable_sort_by(missed[:], proc(a, b: Procedure_Coverage) -> bool {return a.units - a.covered > b.units - b.covered})
	if len(missed) > 0 do fmt.println("  Largest gaps")
	for procedure, i in missed {
		if cut(i, 10, len(missed)) do break
		fmt.printfln("    %4d of %4d not run  %s:%d %s", procedure.units - procedure.covered, procedure.units, procedure.file, procedure.line, procedure.procedure)
	}
	tests := slice.clone(c.tests)
	slice.stable_sort_by(tests, proc(a, b: Test_Coverage) -> bool {return a.own < b.own})
	if len(tests) > 0 do fmt.printfln("  Tests, those that add least first\n    %6s %8s %8s", "lines", "units", "alone")
	for test, i in tests {
		if cut(i, 20, len(tests)) do break
		note := ""
		if !test.checks do note = ": checks nothing"
		else if test.removable do note = fmt.aprintf(": %s, though its checks may matter", fmt.aprintf("%s runs all of it", test.within) if test.within != "" else "others run all of it")
		fmt.printfln("    %6d %8d %8d  %s%s", test.lines, test.covered, test.own, test.name, note)
	}
	print_copies(&m.test_clones)
	whole := 0
	for test in c.tests do if test.whole do whole += 1
	if whole > 0 do fmt.printfln("  %d runs test everything at once, so what each of their checks adds is not known", whole)
}

print_comparison :: proc(c: ^Comparison) {
	fmt.printfln("oqlens compare: %s -> %s", c.before, c.after)
	for caution in c.cautions do fmt.printfln("  Caution: %s", caution)
	for a in c.aims {
		fmt.printfln("\n== %s: %s", a.title, strings.to_upper(a.direction))
		for caution in a.cautions do fmt.printfln("  Caution: %s", caution)
		for metric in a.metrics {
			before, after := number(metric.before), number(metric.after)
			if metric.direction == "unknown" do before, after = "?", "?"
			fmt.printfln("  %-7s %10s -> %-10s %s", metric.direction, before, after, metric.label)
		}
		if len(a.moved) > 0 do fmt.println("  What moved")
		for text, i in a.moved {
			if cut(i, 10, len(a.moved)) do break
			fmt.printfln("    %s", text)
		}
	}
}

@(private = "file")
print_findings :: proc(report: ^Report, all: bool) {
	hidden := make(map[string]int)
	groups := [?][2]string{{"static", "Findings"}, {"signal", "Signals (measurements above a limit; a reason to look, not a defect)"}}
	for group in groups {
		printed := 0
		for finding in report.findings {
			if finding.kind != group[0] do continue
			if !all && (finding.level == "info" || finding.status != "new") {
				hidden[finding.rule] += 1
				continue
			}
			if printed == 0 do fmt.printfln("\n%s", group[1])
			printed += 1
			accepted := " (baseline)" if finding.status == "baseline" else ""
			in_test := " (test code)" if finding.class == "test" else ""
			fmt.printfln("  %-7s %s:%d:%d %s%s%s\n          %s", finding.level, finding.file, finding.line, finding.column, finding.rule, in_test, accepted, finding.message)
		}
	}
	if len(hidden) > 0 {
		fmt.println("\nNot listed (informational or in the baseline; --all shows them)")
		rules := make([dynamic]string)
		for rule in hidden do append(&rules, rule)
		slice.sort(rules[:])
		for rule in rules do fmt.printfln("  %5d  %s", hidden[rule], rule)
	}
	incomplete := 0
	for rule in report.rules {
		if rule.status == "evaluated" || rule.status == "off" do continue
		if incomplete == 0 do fmt.println("\nRules not fully evaluated")
		incomplete += 1
		fmt.printfln("  %s: %s, %d of %d files (%s)", rule.id, rule.status, rule.files_evaluated, rule.files_total, rule.reason)
	}
}

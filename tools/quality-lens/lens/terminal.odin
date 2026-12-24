package lens

import "core:fmt"
import "core:slice"
import "core:strings"

// Prints what a reader needs to act on. `all` also lists accepted and
// informational findings instead of counting them.
print_report :: proc(report: ^Report, all: bool) {
	fmt.printfln("oqlens %s: %s (%d packages, %d files, %d procedures)", report.command, report.project.root, report.project.packages, report.project.files, report.project.procedures)
	if slice.contains(report.sections, "gates") do print_gates(report.gates)
	if slice.contains(report.sections, "measurements") do print_measurements(report)
	print_findings(report, all)
	if len(report.gaps) > 0 {
		fmt.println("\nMissing evidence")
		for gap in report.gaps do fmt.printfln("  %s: %s", gap.scope, gap.reason)
	}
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

@(private = "file")
print_measurements :: proc(report: ^Report) {
	m := &report.measurements
	project := make([dynamic]Procedure_Measurement)
	for procedure in m.procedures do if procedure.class == "project" do append(&project, procedure)
	slice.stable_sort_by(project[:], proc(a, b: Procedure_Measurement) -> bool {return a.cognitive > b.cognitive})
	fmt.printfln("\nMost complex procedures (of %d)", len(project))
	fmt.printfln("  %9s %10s %7s %10s %6s", "cognitive", "cyclomatic", "nesting", "statements", "params")
	for procedure, i in project {
		if i == 10 || procedure.cognitive == 0 do break
		fmt.printfln("  %9d %10d %7d %10d %6d  %s:%d %s", procedure.cognitive, procedure.cyclomatic, procedure.nesting, procedure.statements, procedure.parameters, procedure.file, procedure.line, procedure.procedure)
	}

	fmt.printfln("\nDuplicate code: %.1f%% (%d of %d source lines, %d groups)", m.clones.percent, m.clones.duplicated_lines, m.clones.source_lines, len(m.clones.groups))
	for group, i in m.clones.groups {
		if i == 5 {
			fmt.printfln("  and %d more groups", len(m.clones.groups) - i)
			break
		}
		places := make([dynamic]string)
		for instance in group.instances do append(&places, fmt.aprintf("%s:%d-%d", instance.file, instance.start_line, instance.end_line))
		fmt.printfln("  %d tokens: %s", group.tokens, strings.join(places[:], ", "))
	}

	fmt.println("\nCoupling")
	for pkg in m.coupling.packages {
		if len(m.coupling.packages) > 20 do break
		fmt.printfln("  package %s: uses %d project and %d external packages, used by %d", pkg.package_path, len(pkg.uses), len(pkg.external), len(pkg.used_by))
	}
	if len(m.coupling.packages) > 20 do fmt.printfln("  %d packages, listed in the JSON report", len(m.coupling.packages))
	for cycle, i in m.coupling.cycles {
		if i == 5 {
			fmt.printfln("  and %d more cycles", len(m.coupling.cycles) - i)
			break
		}
		fmt.printfln("  files that depend on each other: %s", strings.join(cycle, ", "))
	}

	fmt.printfln("\nHotspots (complexity x commits): %s%s%s", m.churn.status, ", " if m.churn.reason != "" else "", m.churn.reason)
	for hotspot, i in m.hotspots {
		if i == 10 do break
		fmt.printfln("  %6d  %s:%d %s (%d x %d)", hotspot.score, hotspot.file, hotspot.line, hotspot.procedure, hotspot.cognitive, hotspot.commits)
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

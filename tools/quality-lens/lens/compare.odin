package lens

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"

COMPARISON_SCHEMA :: "oqlens.comparison/1"

// Two reports side by side, under the four headings. The headings are not
// combined: whether a gain in one is worth a loss in another is for the reader.
Comparison :: struct {
	schema:   string `json:"schema"`,
	before:   string `json:"before"`,
	after:    string `json:"after"`,
	cautions: []string `json:"cautions"`, // about the comparison as a whole
	aims:     []Aim_Comparison `json:"aims"`,
}

Aim_Comparison :: struct {
	aim:       string `json:"aim"`,
	title:     string `json:"title"`,
	direction: string `json:"direction"`, // "better", "worse", "mixed", "same" or "unknown"
	metrics:   []Metric_Change `json:"metrics"`,
	moved:     []string `json:"moved"`, // what changed, largest first
	cautions:  []string `json:"cautions"`, // why an improvement may not be one
}

Metric_Change :: struct {
	id:        string `json:"id"`,
	label:     string `json:"label"`,
	before:    f64 `json:"before"`,
	after:     f64 `json:"after"`,
	direction: string `json:"direction"`, // as above, or "" for a number that only gives context
	at:        string `json:"at"`,
}

load_report :: proc(path: string) -> (report: Report, problem: string) {
	if problem = read_json(path, &report, &report.schema, REPORT_SCHEMA); problem != "" do return
	if len(report.measurements.aims) == 0 do return report, fmt.aprintf("%s has no measurements; use the report of `measure` or `check`", path)
	return
}

// Checks out a revision into the runner's temporary directory. The repository
// itself is only read. `root` is where the project lies in the copy.
checkout_revision :: proc(r: ^Runner, project_root, revision: string) -> (root, problem: string) {
	where_ := run_command(r, {"git", "-C", project_root, "rev-parse", "--show-toplevel", "--show-prefix"})
	if where_.status != .Exited || where_.exit_code != 0 do return "", fmt.aprintf("%s is not in a git repository", project_root)
	top := first_line(where_.stdout)
	prefix := first_line(where_.stdout[len(top):])
	commit := run_command(r, {"git", "-C", project_root, "rev-parse", "--verify", "--quiet", "--end-of-options", fmt.aprintf("%s^{{commit}}", revision)})
	if commit.status != .Exited || commit.exit_code != 0 do return "", fmt.aprintf("%q is neither a report nor a revision", revision)
	copy := temp_path(r, ".git")
	for command in ([?][]string{{"git", "clone", "--quiet", "--shared", "--no-checkout", top, copy}, {"git", "-C", copy, "checkout", "--quiet", "--detach", first_line(commit.stdout)}}) {
		result := run_command(r, command)
		if result.status != .Exited || result.exit_code != 0 do return "", fmt.aprintf("cannot check out %s: %s", revision, result.reason if result.reason != "" else first_line(result.stderr))
	}
	root = os.clean_path(fmt.aprintf("%s/%s", copy, prefix), context.allocator) or_else copy
	return
}

compare_reports :: proc(before, after: ^Report, before_name, after_name: string) -> (c: Comparison) {
	c = {schema = COMPARISON_SCHEMA, before = before_name, after = after_name}
	general := make([dynamic]string)
	if before.toolchain != after.toolchain do append(&general, fmt.aprintf("different compilers: %s and %s", before.toolchain, after.toolchain))
	for setting in after.settings do if !slice.contains(before.settings, setting) {
		append(&general, fmt.aprintf("measured with other settings, so numbers may not mean the same: now %s", setting))
	}
	c.cautions = general[:]
	c.aims = make([]Aim_Comparison, len(AIMS))
	unreadable: [2]bool
	for report, i in ([2]^Report{before, after}) do for file in report.measurements.files do unreadable[i] ||= !file.parsed
	for aim, i in AIMS {
		a := &c.aims[i]
		a.aim, a.title = aim[0], aim[1]
		a.metrics = compare_metrics(aim[0], before.measurements.aims, after.measurements.aims)
		// What was not measured looks as if it had gone.
		if slice.contains(unreadable[:], true) do continue
		switch aim[0] {
		case "complexity": a.moved = moved_procedures(&before.measurements, &after.measurements)
		case "structure": a.moved = moved_files(&before.measurements, &after.measurements)
		case "reduction": a.moved = moved_reductions(&before.measurements, &after.measurements)
		case "tests": a.moved = moved_coverage(&before.measurements, &after.measurements)
		}
	}
	add_cautions(&c, before, after)
	for &a in c.aims do a.direction = heading_direction(&a)
	return
}

@(private = "file")
compare_metrics :: proc(aim: string, before, after: []Aim_Metric) -> []Metric_Change {
	changes := make([dynamic]Metric_Change)
	for new in after do if new.aim == aim {
		for old in before do if old.id == new.id {
			change := Metric_Change{new.id, new.label, old.value, new.value, "same", new.at}
			switch {
			case !old.known || !new.known: change.direction = "unknown"
			case new.better == "": change.direction = ""
			case math.abs(new.value - old.value) < 1e-6:
			case: change.direction = "better" if (new.value < old.value) == (new.better == "lower") else "worse"
			}
			append(&changes, change)
		}
	}
	return changes[:]
}

// An improvement with a caution is never plainly better.
@(private = "file")
heading_direction :: proc(a: ^Aim_Comparison) -> string {
	seen := make(map[string]bool)
	for metric in a.metrics do seen[metric.direction] = true
	switch {
	case seen["better"] && (seen["worse"] || len(a.cautions) > 0): return "mixed"
	case seen["worse"]: return "worse"
	case seen["unknown"]: return "unknown"
	case seen["better"]: return "better"
	}
	return "same"
}

// A mixed heading is for a person to weigh, so it does not fail.
comparison_exit_code :: proc(c: ^Comparison) -> int {
	code := EXIT_PASS
	for a in c.aims {
		if a.direction == "worse" do return EXIT_FAIL
		if a.direction == "unknown" do code = EXIT_INCOMPLETE
	}
	return code
}

@(private = "file")
change_of :: proc(c: ^Comparison, id: string) -> (before, after: f64, direction: string) {
	for a in c.aims do for metric in a.metrics do if metric.id == id do return metric.before, metric.after, metric.direction
	return 0, 0, "unknown"
}

// Ways in which a number can improve while the code does not.
@(private = "file")
add_cautions :: proc(c: ^Comparison, before, after: ^Report) {
	cautions: [len(AIMS)][dynamic]string
	improved :: proc(c: ^Comparison, id: string) -> bool {
		_, _, direction := change_of(c, id)
		return direction == "better"
	}

	old_decisions, new_decisions, _ := change_of(c, "decisions")
	eased := false
	for id in ([?]string{"cognitive", "cyclomatic", "effort"}) do for part in ([?]string{"worst", "over", "total"}) do eased ||= improved(c, fmt.aprintf("%s.%s", id, part))
	old_procedures, new_procedures, _ := change_of(c, "procedures")
	if eased && new_decisions >= old_decisions && new_procedures > old_procedures {
		append(&cautions[0], fmt.aprintf("complexity was spread, not removed: %.0f procedures became %.0f and still take %.0f decisions (before: %.0f)", old_procedures, new_procedures, new_decisions, old_decisions))
	}

	old_files, new_files, _ := change_of(c, "files")
	if new_files < old_files && (improved(c, "locality.mean") || improved(c, "links") || improved(c, "own_references")) {
		append(&cautions[1], fmt.aprintf("%.0f files became %.0f, which removes links whether or not the code got less entangled", old_files, new_files))
	}

	_, _, tokens := change_of(c, "tokens.product")
	if improved(c, "lines.product") && tokens != "better" do append(&cautions[2], "fewer product lines but not less code: the layout got denser, or debug tools grew")
	reclassified := reclassified_procedures(&before.measurements, &after.measurements)
	if len(reclassified) > 0 do append(&cautions[2], fmt.aprintf("%d procedures no longer count as product code, first %s", len(reclassified), reclassified[0]))

	old_covered, new_covered, coverage := change_of(c, "coverage")
	if improved(c, "test.lines") {
		switch coverage {
		case "worse": append(&cautions[3], fmt.aprintf("tests shrank and coverage fell with them: %.1f%% became %.1f%%", old_covered, new_covered))
		case "unknown": append(&cautions[3], "tests shrank and it is not known what that did to coverage")
		}
		_, _, test_tokens := change_of(c, "test.tokens")
		if test_tokens != "better" do append(&cautions[3], "fewer test lines but not less test code: the layout got denser")
	}
	_, _, missed := change_of(c, "coverage.missed")
	if coverage == "better" && missed != "better" do append(&cautions[3], "the share rose with the code that was added; no less code than before is left untested")
	if improved(c, "coverage") && before.measurements.coverage.unit != after.measurements.coverage.unit do append(&cautions[3], "coverage was counted in other units")
	for &list, i in cautions do c.aims[i].cautions = list[:]
}

@(private = "file")
reclassified_procedures :: proc(before, after: ^Measurements) -> []string {
	names := make([dynamic]string)
	for pair in pair_procedures(before, after) {
		if pair.old != nil && pair.new != nil && pair.old.class == "project" && pair.new.class != "project" do append(&names, pair.new.procedure)
	}
	return names[:]
}

@(private = "file")
Procedure_Pair :: struct {
	old, new: ^Procedure_Measurement, // nil when it is new or gone
}

// Matches procedures by file and name, then those that moved to another file
// by name alone.
@(private = "file")
pair_procedures :: proc(before, after: ^Measurements) -> []Procedure_Pair {
	pairs := make([dynamic]Procedure_Pair)
	taken := make(map[^Procedure_Measurement]bool)
	for same_file in ([2]bool{true, false}) {
		for &new in after.procedures {
			if taken[&new] do continue
			for &old in before.procedures {
				if taken[&old] || old.procedure != new.procedure || (same_file && old.file != new.file) do continue
				taken[&old], taken[&new] = true, true
				append(&pairs, Procedure_Pair{&old, &new})
				break
			}
		}
	}
	for &new in after.procedures do if !taken[&new] do append(&pairs, Procedure_Pair{nil, &new})
	for &old in before.procedures do if !taken[&old] do append(&pairs, Procedure_Pair{&old, nil})
	return pairs[:]
}

@(private = "file")
Moved :: struct {
	weight: f64,
	text:   string,
}

@(private = "file")
ordered :: proc(moved: []Moved) -> []string {
	slice.stable_sort_by(moved, proc(a, b: Moved) -> bool {return a.weight > b.weight})
	texts := make([]string, len(moved))
	for m, i in moved do texts[i] = m.text
	return texts
}

@(private = "file")
moved_procedures :: proc(before, after: ^Measurements) -> []string {
	moved := make([dynamic]Moved)
	for pair in pair_procedures(before, after) {
		one := pair.new if pair.new != nil else pair.old
		if one.class != "project" do continue
		old, new: Procedure_Measurement
		note := ""
		if pair.old != nil do old = pair.old^
		else do note = "new, "
		if pair.new != nil do new = pair.new^
		else do note = "gone, "
		if old.cognitive == new.cognitive && old.cyclomatic == new.cyclomatic && old.effort == new.effort do continue
		append(&moved, Moved{math.abs(new.effort - old.effort), fmt.aprintf("%s %s: %scognitive %d -> %d, cyclomatic %d -> %d, effort %.0f -> %.0f", one.file, one.procedure, note, old.cognitive, new.cognitive, old.cyclomatic, new.cyclomatic, old.effort, new.effort)})
	}
	return ordered(moved[:])
}

@(private = "file")
moved_files :: proc(before, after: ^Measurements) -> []string {
	moved := make([dynamic]Moved)
	for new in after.coupling.files do if new.class == "project" {
		found := false
		for old in before.coupling.files do if old.file == new.file {
			found = true
			if old.locality == new.locality && old.leverage == new.leverage && len(old.uses) == len(new.uses) do continue
			append(&moved, Moved{math.abs(new.locality - old.locality) + f64(math.abs(len(new.uses) - len(old.uses))), fmt.aprintf("%s: locality %.1f -> %.1f, uses %d -> %d files, used by %d -> %d", new.file, old.locality, new.locality, len(old.uses), len(new.uses), len(old.used_by), len(new.used_by))})
		}
		if !found do append(&moved, Moved{0, fmt.aprintf("%s: new, locality %.1f", new.file, new.locality)})
	}
	for old in before.coupling.files do if old.class == "project" {
		found := false
		for new in after.coupling.files do found ||= new.file == old.file
		if !found do append(&moved, Moved{0, fmt.aprintf("%s: gone", old.file)})
	}
	return ordered(moved[:])
}

@(private = "file")
moved_reductions :: proc(before, after: ^Measurements) -> []string {
	moved := make([dynamic]Moved)
	listed :: proc(list: []Unused_Declaration, item: Unused_Declaration) -> bool {
		for other in list do if other.name == item.name && other.status == item.status do return true
		return false
	}
	for item in after.usage.unused do if !listed(before.usage.unused, item) {
		append(&moved, Moved{f64(item.lines + 1), fmt.aprintf("%s %s in %s is now %s", item.kind, item.name, item.file, unused_text(item.status))})
	}
	for item in before.usage.unused do if !listed(after.usage.unused, item) {
		append(&moved, Moved{f64(item.lines + 1), fmt.aprintf("%s %s in %s is no longer %s", item.kind, item.name, item.file, unused_text(item.status))})
	}
	for kind in ESCAPE_KINDS {
		old, new := count_escapes(before.escapes, kind[0], "project"), count_escapes(after.escapes, kind[0], "project")
		if old != new do append(&moved, Moved{f64(math.abs(new - old)), fmt.aprintf("escape hatch %s: %d -> %d", kind[0], old, new)})
	}
	return ordered(moved[:])
}

@(private = "file")
moved_coverage :: proc(before, after: ^Measurements) -> []string {
	moved := make([dynamic]Moved)
	for new in after.coverage.procedures do for old in before.coverage.procedures {
		if old.procedure != new.procedure || old.file != new.file do continue
		was, is := percent(old.covered, old.units), percent(new.covered, new.units)
		if was != is do append(&moved, Moved{math.abs(f64(new.covered - old.covered)), fmt.aprintf("%s %s: %.0f%% -> %.0f%% covered", new.file, new.procedure, was, is)})
		break
	}
	named :: proc(tests: []Test_Coverage, name: string) -> bool {
		for test in tests do if test.name == name do return true
		return false
	}
	for test in before.coverage.tests do if !named(after.coverage.tests, test.name) do append(&moved, Moved{f64(test.own), fmt.aprintf("test %s is gone; it alone ran %d units", test.name, test.own)})
	for test in after.coverage.tests do if !named(before.coverage.tests, test.name) do append(&moved, Moved{f64(test.own), fmt.aprintf("test %s is new; it alone runs %d units", test.name, test.own)})
	return ordered(moved[:])
}

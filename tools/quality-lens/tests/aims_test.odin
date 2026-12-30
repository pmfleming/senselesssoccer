package tests

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

// Lines marked `// is: status` or `// escape: kind` in a fixture, as "file:line text".
@(private = "file")
marked :: proc(project: ^lens.Project, mark: string) -> []string {
	found := make([dynamic]string)
	for file in project.files do for line, i in strings.split_lines(file.src) {
		if at := strings.index(line, mark); at >= 0 do append(&found, fmt.aprintf("%s:%d %s", file.path, i + 1, line[at + len(mark):]))
	}
	slice.sort(found[:])
	return found[:]
}

@(private = "file")
expect_same :: proc(t: ^testing.T, got, want: []string) {
	slice.sort(got)
	for g in got do testing.expectf(t, slice.contains(want, g), "unexpected %s", g)
	for w in want do testing.expectf(t, slice.contains(got, w), "missed %s", w)
}

@(test)
four_aims_of_a_project :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	config := fixture_config()
	config.test_files = {"*_test.odin"}
	config.debug_files = {"tool.odin", "tols.odin"}
	project := load_fixture(t, &runner, "aims", config)
	defer lens.runner_destroy(&runner)
	report := lens.analyse(project, "measure", {.Measurements})
	m := &report.measurements

	unused, escapes: [dynamic]string
	for item in m.usage.unused do append(&unused, fmt.aprintf("%s:%d %s", item.file, item.line, item.status))
	for escape in m.escapes do append(&escapes, fmt.aprintf("%s:%d %s", escape.file, escape.line, escape.kind))
	expect_same(t, unused[:], marked(project, "// is: "))
	expect_same(t, escapes[:], marked(project, "// escape: "))
	testing.expect_value(t, m.usage.undecided, 8) // World._pad, Kind.One, Kind.Two and what Colour and Place hold

	expect_same(t, lens.idle_patterns(project), {`debug_files "tols.odin"`})

	// Counted by hand: a line with code and a comment is a code line.
	testing.expect_value(t, m.volume.debug, lens.Volume{code = 4, comment = 0, blank = 1, tokens = 22})
	testing.expect_value(t, m.volume.project.comment, 4)

	for file in m.coupling.files {
		testing.expectf(t, file.class == "test" || !slice.contains(file.used_by, "sim_test.odin"), "a test counts as a user of %s", file.file)
		if file.file != "main.odin" do continue
		// It uses World and step, self_test, and tune. Of its references to
		// declarations of the project none is its own.
		testing.expect_value(t, len(file.uses), 3)
		testing.expect_value(t, file.data_only, 0)
		testing.expect_value(t, file.own_percent, 0)
		testing.expect_value(t, file.locality, 100)
	}

	c := &m.coverage
	if c.status == "not_run" do return // kcov is missing; the report says so
	testing.expect_value(t, c.status, "complete")
	testing.expect_value(t, c.unit, "statement")
	for procedure in c.procedures do switch procedure.procedure {
	case "step":
		// Its first lines hold several statements; only what follows the 50 never ran.
		testing.expect(t, procedure.built)
		testing.expectf(t, slice.equal(procedure.missed, []int{35}), "missed %v", procedure.missed)
		testing.expect_value(t, procedure.units - procedure.covered, 2)
	case "main", "dead":
		testing.expect(t, !procedure.built)
		testing.expect_value(t, procedure.covered, 0)
	}
	testing.expect_value(t, len(c.tests), 4) // the fifth is never built
	own, removable: map[string]int
	for test in c.tests do own[test.name], removable[test.name] = test.own, int(test.removable)
	testing.expect_value(t, own["main.starts_over"], 1) // score = 0
	testing.expect_value(t, own["main.counts_up"], 0)
	testing.expect_value(t, removable["main.counts_up_again"], 1) // the longer of the two that agree
	testing.expect_value(t, removable["main.counts_up"], 0)
	testing.expect_value(t, removable["main.only_runs"], 1) // short, but it checks nothing
	for test in c.tests {
		testing.expect_value(t, test.checks, test.name != "main.only_runs")
		if test.name == "main.counts_up_again" do testing.expect(t, test.within != "")
	}
}

@(test)
reuse_follows_the_rust_formulas :: proc(t: ^testing.T) {
	testing.expect_value(t, lens.measure_reuse(5, 12, false), lens.Reuse{100, 100})
	testing.expect_value(t, lens.measure_reuse(7, 14, false), lens.Reuse{100 - 2 * 3 - 2 * 0.75, 100})
	testing.expect_value(t, lens.measure_reuse(9, 3, true), lens.Reuse{97, 30})
}

@(private = "file")
report_of :: proc(procedures: []lens.Procedure_Measurement, volume: lens.Volume_Report, covered, units: int) -> (report: lens.Report) {
	m := &report.measurements
	m.procedures, m.volume, m.usage.known = procedures, volume, true
	m.coverage = {status = "complete", unit = "statement", covered = covered, units = units}
	project := lens.Project{config = lens.default_config()}
	m.aims = lens.summarise_aims(&project, m)
	return
}

@(test)
comparison_sees_through_cheap_gains :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	Row :: lens.Procedure_Measurement
	directions :: proc(before, after: ^lens.Report) -> (directions: [4]string, cautions: [4]int, code: int) {
		comparison := lens.compare_reports(before, after, "a", "b")
		for aim, i in comparison.aims do directions[i], cautions[i] = aim.direction, len(aim.cautions)
		code = lens.comparison_exit_code(&comparison)
		return
	}
	whole := Row{file = "a.odin", procedure = "work", class = "project", cyclomatic = 21, cognitive = 24, effort = 90_000}
	before := report_of({whole}, {project = {code = 100, tokens = 900}, test = {code = 40, tokens = 300}}, 80, 100)

	// Cut in two, laid out on fewer lines, and half the tests deleted.
	first, second := whole, whole
	first.cyclomatic, first.cognitive, first.effort = 11, 10, 30_000
	second.procedure, second.cyclomatic, second.cognitive, second.effort = "rest", 11, 9, 30_000
	gamed := report_of({first, second}, {project = {code = 70, tokens = 910}, test = {code = 20, tokens = 150}}, 60, 100)
	got, cautions, code := directions(&before, &gamed)
	testing.expect_value(t, code, lens.EXIT_PASS)
	testing.expect_value(t, got, [4]string{"mixed", "same", "mixed", "mixed"})
	testing.expect_value(t, cautions, [4]int{1, 0, 1, 1})

	// Really simpler, with fewer tests that cover as much.
	first.cyclomatic, first.cognitive = 8, 6
	honest := report_of({first}, {project = {code = 70, tokens = 600}, test = {code = 20, tokens = 150}}, 80, 100)
	got, cautions, _ = directions(&before, &honest)
	testing.expect_value(t, got, [4]string{"better", "same", "better", "better"})
	testing.expect_value(t, cautions, [4]int{})

	_, _, code = directions(&honest, &before)
	testing.expect_value(t, code, lens.EXIT_FAIL)

	// Missing evidence is neither good nor bad.
	honest.measurements.coverage.status = "not_run"
	project := lens.Project{config = lens.default_config()}
	honest.measurements.aims = lens.summarise_aims(&project, &honest.measurements)
	got, cautions, _ = directions(&before, &honest)
	testing.expect_value(t, got[3], "mixed")
	before.measurements.volume.test = honest.measurements.volume.test
	before.measurements.aims = lens.summarise_aims(&project, &before.measurements)
	_, _, code = directions(&before, &honest)
	testing.expect_value(t, code, lens.EXIT_INCOMPLETE)
	testing.expect_value(t, cautions[3], 1)
}

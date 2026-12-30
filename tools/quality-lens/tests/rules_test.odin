package tests

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

RULE_FIXTURES := []string {
	"discarded_error",
	"unfreed_local",
	"replaced_allocator",
	"temp_loop",
	"temp_loop_clean",
	"transmute_slice",
	"bounds_check",
	"exit_defer",
	"unimplemented",
	"unimplemented_own",
	"defer_result",
	"globals",
	"globals_library",
	"partial_switch",
	"test_check",
}

// Fixtures mark the lines that must be reported with `// want: rule-id`.
// Every other line must stay silent, for every rule at once.
wanted_findings :: proc(project: ^lens.Project) -> []string {
	wants := make([dynamic]string)
	for file in project.files {
		for line, i in strings.split_lines(file.src) {
			at := strings.index(line, "// want: ")
			if at < 0 do continue
			for rule in strings.fields(line[at + len("// want: "):]) {
				append(&wants, fmt.aprintf("%s:%d %s", file.path, i + 1, rule))
			}
		}
	}
	slice.sort(wants[:])
	return wants[:]
}

@(test)
rules_fire_only_where_wanted :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)

	fired := make(map[string]bool)
	for name in RULE_FIXTURES {
		runner: lens.Runner
		project := load_fixture(t, &runner, name, fixture_config())
		defer lens.runner_destroy(&runner)
		lens.load_semantics(project)
		testing.expectf(t, len(project.gaps) == 0, "%s has gaps: %v", name, project.gaps[:])

		findings := make([dynamic]lens.Finding)
		results := make([dynamic]lens.Rule_Result)
		lens.run_rules(project, &findings, &results)
		got := make([dynamic]string)
		for finding in findings {
			append(&got, fmt.aprintf("%s:%d %s", finding.file, finding.line, finding.rule))
			fired[finding.rule] = true
		}
		slice.sort(got[:])
		wants := wanted_findings(project)
		for want in wants do testing.expectf(t, slice.contains(got[:], want), "%s: missed %s", name, want)
		for have in got do testing.expectf(t, slice.contains(wants, have), "%s: false positive %s", name, have)
		testing.expectf(t, len(got) == len(wants), "%s: %d findings, want %d", name, len(got), len(wants))
	}
	for rule in lens.RULES do testing.expectf(t, fired[rule.id], "no fixture makes %s fire", rule.id)
}

@(test)
rules_abstain_without_types :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "discarded_error", fixture_config())
	defer lens.runner_destroy(&runner)

	// load_semantics was not called, as when `odin` is missing.
	findings := make([dynamic]lens.Finding)
	results := make([dynamic]lens.Rule_Result)
	lens.run_rules(project, &findings, &results)
	for result, i in results {
		want := "evaluated" if lens.RULES[i].needs == .Syntax else "not_evaluated"
		testing.expectf(t, result.status == want, "%s is %s, want %s", result.id, result.status, want)
	}
}

@(test)
leak_rule_says_when_it_gives_up :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "replaced_allocator", fixture_config())
	defer lens.runner_destroy(&runner)
	lens.load_semantics(project)
	findings := make([dynamic]lens.Finding)
	results := make([dynamic]lens.Rule_Result)
	lens.run_rules(project, &findings, &results)
	for result in results {
		if result.id != "odin.memory.unfreed-local" do continue
		testing.expect_value(t, result.status, "partial")
		testing.expect(t, strings.contains(result.reason, "skipped 3 procedures"))
	}
}

@(test)
fingerprints_ignore_moved_lines :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	a := []lens.Finding{{rule = "r", file = "f", line = 10, message = "skips the defer on line 8"}, {rule = "r", file = "f", line = 20, message = "same"}, {rule = "r", file = "f", line = 21, message = "same"}}
	b := []lens.Finding{{rule = "r", file = "f", line = 14, message = "skips the defer on line 12"}, {rule = "r", file = "f", line = 24, message = "same"}, {rule = "r", file = "f", line = 25, message = "same"}}
	lens.finish_findings(a)
	lens.finish_findings(b)
	for i in 0 ..< len(a) do testing.expect_value(t, a[i].fingerprint, b[i].fingerprint)
	testing.expect(t, a[1].fingerprint != a[2].fingerprint)

	// Another procedure is another problem, even when only a digit differs.
	c := []lens.Finding{{rule = "r", file = "f", message = "save1 is dropped"}, {rule = "r", file = "f", message = "save2 is dropped"}}
	first := c[:1]
	second := c[1:]
	lens.finish_findings(first)
	lens.finish_findings(second)
	testing.expect(t, first[0].fingerprint != second[0].fingerprint)
}

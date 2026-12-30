package tests

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strings"
import "core:testing"

@(private = "file")
run_architecture :: proc(t: ^testing.T, runner: ^lens.Runner, rule: lens.Architecture_Rule, packages: []string = nil) -> (^lens.Project, []lens.Finding, []lens.Rule_Result) {
	config := fixture_config()
	rules := make([]lens.Architecture_Rule, 1)
	rules[0] = rule
	config.architecture = rules
	config.packages = packages
	project := load_fixture(t, runner, "architecture", config)
	lens.load_semantics(project)
	findings := make([dynamic]lens.Finding)
	results := make([dynamic]lens.Rule_Result)
	lens.run_architecture_rules(project, lens.collect_imports(project), lens.collect_file_uses(project), &findings, &results)
	return project, findings[:], results[:]
}

@(test)
simulation_must_stay_pure :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	rule := lens.Architecture_Rule {
		id           = "sim-pure",
		files        = []string{"game/sim.odin"},
		deny_imports = []string{"core:os", "core:sys/**", "system:**"},
		deny_files   = []string{"game/draw.odin"},
		level        = "error",
	}
	project, findings, results := run_architecture(t, &runner, rule)
	defer lens.runner_destroy(&runner)

	testing.expect_value(t, len(findings), 4)
	testing.expect_value(t, results[0].status, "evaluated")
	messages := [?]string{"imports ui, which reaches core:sys/posix (in ui)", "imports core:os", "uses draw from game/draw.odin", "reaches game/helper.odin -> game/clock.odin, which imports system:c"}
	for message, i in messages {
		if i < len(findings) do testing.expect_value(t, findings[i].message, message)
	}
	wants := wanted_findings(project)
	for finding in findings {
		line := fmt.aprintf("%s:%d %s", finding.file, finding.line, finding.rule)
		testing.expectf(t, slice.contains(wants, line), "false positive %s", line)
	}
	testing.expect_value(t, len(wants), len(findings))
}

@(test)
rule_about_nothing_does_not_pass :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	rule := lens.Architecture_Rule{id = "typo", files = []string{"game/simm.odin"}, deny_imports = []string{"core:os"}, level = "error"}
	_, findings, results := run_architecture(t, &runner, rule)
	defer lens.runner_destroy(&runner)
	testing.expect_value(t, len(findings), 0)
	testing.expect_value(t, results[0].status, "not_evaluated")
}

@(test)
rule_says_what_it_cannot_follow :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	rule := lens.Architecture_Rule{id = "pure", files = []string{"game/sim.odin"}, deny_imports = []string{"core:sys/**"}, level = "error"}
	_, _, results := run_architecture(t, &runner, rule, {"game"})
	defer lens.runner_destroy(&runner)
	testing.expect_value(t, results[0].status, "partial") // ui reaches core:sys, but only game is measured
}

@(test)
coupling_between_files_and_packages :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "architecture", fixture_config())
	defer lens.runner_destroy(&runner)
	lens.load_semantics(project)
	report := lens.measure_coupling(project, lens.collect_imports(project), lens.collect_file_uses(project), lens.index_usage(project))

	testing.expect_value(t, len(report.packages), 3)
	game := report.packages[0]
	testing.expect_value(t, game.package_path, "game")
	testing.expect_value(t, strings.join(game.uses, " "), "ui util")
	testing.expect_value(t, strings.join(game.external, " "), "core:fmt core:os system:c")
	testing.expect_value(t, strings.join(report.packages[1].used_by, " "), "game")
	testing.expect_value(t, len(report.cycles), 1)
	testing.expect_value(t, strings.join(report.cycles[0], " "), "game/draw.odin game/sim.odin")
}

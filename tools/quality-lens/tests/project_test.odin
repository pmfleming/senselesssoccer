package tests

import "../lens"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "core:time"

FIXTURES :: #directory + "/fixtures"

// Fixtures live under tests/, so their files would all count as test code.
fixture_config :: proc() -> lens.Config {
	config := lens.default_config()
	config.test_files = nil
	return config
}

load_fixture :: proc(t: ^testing.T, runner: ^lens.Runner, name: string, config: lens.Config) -> ^lens.Project {
	err := lens.runner_init(runner, 60 * time.Second)
	testing.expect_value(t, err, nil)
	project, problem := lens.load_project(strings.concatenate({FIXTURES, "/", name}), config, runner)
	testing.expect_value(t, problem, "")
	return project
}

@(test)
procedure_metrics :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "metrics", fixture_config())
	defer lens.runner_destroy(&runner)
	lens.measure_procedures(project)

	Case :: struct {
		name:                                                 string,
		cyclomatic, cognitive, nesting, parameters, statements: int,
	}
	cases := [?]Case {
		{"straight", 1, 0, 0, 0, 1},
		{"branches", 5, 5, 1, 3, 5},
		{"nested", 4, 6, 3, 1, 7},
		{"choices", 4, 3, 1, 1, 4},
		{"outer", 1, 0, 0, 0, 2},
		{"outer.inner", 2, 1, 1, 1, 2},
		{"compile_time", 1, 0, 0, 0, 3},
		{"arrow", 2, 1, 0, 1, 1},
	}
	testing.expect_value(t, len(project.procs), len(cases))
	for c in cases {
		found := false
		for p in project.procs {
			if p.name != c.name do continue
			found = true
			m := p.metrics
			got := Case{c.name, m.cyclomatic, m.cognitive, m.nesting, m.parameters, m.statements}
			testing.expectf(t, got == c, "got %v, want %v", got, c)
		}
		testing.expectf(t, found, "%s was not measured", c.name)
	}
}

@(test)
broken_source_is_a_gap :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "broken", fixture_config())
	defer lens.runner_destroy(&runner)
	testing.expect_value(t, len(project.procs), 0)
	testing.expect_value(t, len(project.gaps), 1)
	testing.expect(t, strings.contains(project.gaps[0].reason, "does not parse"))
}

@(test)
signatures :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	s, ok := lens.parse_signature(`proc "contextless" ($T/[]$E, proc(int, int) -> bool, bit_set[A; u8]) -> ($T, Allocator_Error)`)
	testing.expect(t, ok)
	testing.expect_value(t, len(s.params), 3)
	testing.expect_value(t, len(s.results), 2)
	testing.expect_value(t, s.results[1], "Allocator_Error")
	s, ok = lens.parse_signature("proc(string) -> Error")
	testing.expect_value(t, len(s.results), 1)
	s, ok = lens.parse_signature("proc()")
	testing.expect_value(t, len(s.params) + len(s.results), 0)
	_, ok = lens.parse_signature("int")
	testing.expect(t, !ok)
}

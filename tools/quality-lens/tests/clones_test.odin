package tests

import "../lens"
import "core:mem/virtual"
import "core:testing"

@(test)
clones_compare_names_that_matter :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project := load_fixture(t, &runner, "clones", fixture_config())
	defer lens.runner_destroy(&runner)

	report := lens.find_clones(project)
	if !testing.expect_value(t, len(report.groups), 1) do return
	group := report.groups[0]
	testing.expect_value(t, len(group.instances), 2)
	testing.expect_value(t, group.instances[0], lens.Clone_Instance{"a.odin", 7, 18, "first"})
	testing.expect_value(t, group.instances[1], lens.Clone_Instance{"a.odin", 21, 32, "second"})
	testing.expect_value(t, report.duplicated_lines, 24)
}

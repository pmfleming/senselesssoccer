package tests

import "../lens"
import "core:mem/virtual"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
gates_of :: proc(t: ^testing.T, runner: ^lens.Runner, name: string, sanitized := false) -> map[string]lens.Gate_Result {
	config := fixture_config()
	if sanitized do config.gates.test_sanitized = "required"
	project := load_fixture(t, runner, name, config)
	by_name := make(map[string]lens.Gate_Result)
	for gate in lens.run_gates(project) do by_name[gate.gate] = gate
	return by_name
}

@(private = "file")
expect_gate :: proc(t: ^testing.T, gate: lens.Gate_Result, status, mentions: string, loc := #caller_location) {
	text := strings.concatenate({gate.reason, "\n", strings.join(gate.details, "\n")})
	testing.expectf(t, gate.status == status, "%s is %s, want %s: %s", gate.gate, gate.status, status, text, loc = loc)
	testing.expectf(t, strings.contains(text, mentions), "%s does not mention %q: %s", gate.gate, mentions, text, loc = loc)
}

@(test)
gates_pass_on_clean_code :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	gates := gates_of(t, &runner, "gates_good", sanitized = true)
	defer lens.runner_destroy(&runner)
	expect_gate(t, gates["format"], "pass", "")
	expect_gate(t, gates["check"], "pass", "")
	expect_gate(t, gates["vet"], "pass", "the package has no main")
	expect_gate(t, gates["test"], "pass", "Finished 1 test")
	expect_gate(t, gates["test_sanitized"], "pass", "Finished 1 test")
}

@(test)
gates_report_what_failed :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	gates := gates_of(t, &runner, "gates_bad")
	defer lens.runner_destroy(&runner)
	expect_gate(t, gates["format"], "fail", "a.odin:10")
	expect_gate(t, gates["check"], "pass", "")
	expect_gate(t, gates["vet"], "fail", "'unused' declared but not used")
	expect_gate(t, gates["vet"], "fail", "shadows")
	expect_gate(t, gates["test"], "fail", "gates_bad.fails")
	expect_gate(t, gates["test"], "fail", "1 leaks or bad frees")
	expect_gate(t, gates["test_sanitized"], "not_run", "switched off")
	for detail in gates["vet"].details do testing.expect(t, !strings.contains(detail, "'fails'"), "a test is not unused")
}

@(test)
gates_stop_after_a_compile_error :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	gates := gates_of(t, &runner, "gates_broken")
	defer lens.runner_destroy(&runner)
	expect_gate(t, gates["check"], "fail", "a.odin:4")
	expect_gate(t, gates["vet"], "not_run", "odin check failed")
	expect_gate(t, gates["test"], "not_run", "no package has @(test) procedures")
}

@(test)
missing_and_hanging_tools_are_not_results :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	testing.expect_value(t, lens.runner_init(&runner, 200 * time.Millisecond), nil)
	defer lens.runner_destroy(&runner)
	missing := lens.run_command(&runner, {"oqlens-no-such-tool"})
	testing.expect_value(t, missing.status, lens.Command_Status.Not_Started)
	testing.expect(t, strings.contains(missing.reason, "oqlens-no-such-tool"))
	hanging := lens.run_command(&runner, {"sleep", "30"})
	testing.expect_value(t, hanging.status, lens.Command_Status.Timed_Out)
	testing.expect(t, hanging.seconds < 10)
}

@(test)
only_the_runner_can_say_it_finished :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	testing.expect_value(t, lens.summarise_tests("Finished warmup\nFinished 3 levels in 2 s").finished, "")
	testing.expect_value(t, lens.summarise_tests("Finished 12 tests in 5ms. All tests were successful.").count, 12)
}

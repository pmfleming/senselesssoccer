package tests

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
git :: proc(t: ^testing.T, runner: ^lens.Runner, dir: string, arguments: ..string) {
	command := make([dynamic]string)
	append(&command, "git", "-C", dir, "-c", "user.name=test", "-c", "user.email=test@localhost", "-c", "commit.gpgsign=false")
	append(&command, ..arguments)
	result := lens.run_command(runner, command[:])
	testing.expectf(t, result.status == .Exited && result.exit_code == 0, "git %v: %s", arguments, result.stderr)
}

@(private = "file")
write :: proc(t: ^testing.T, path, text: string) {
	testing.expect_value(t, os.write_entire_file(path, text), nil)
}

@(test)
hotspots_need_history :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	testing.expect_value(t, lens.runner_init(&runner, 60 * time.Second), nil)
	defer lens.runner_destroy(&runner)

	dir := fmt.aprintf("%s/repo", runner.temp_dir)
	testing.expect_value(t, os.make_directory(dir), nil)
	SOURCE :: "package x\n\nbusy :: proc(a: int) {\n\tif a > 0 do return\n}\n"
	git(t, &runner, dir, "init", "-q")
	write(t, fmt.aprintf("%s/calm.odin", dir), "package x\n\ncalm :: proc(a: int) {\n\tif a > 0 do return\n}\n")
	for i in 0 ..< 12 {
		write(t, fmt.aprintf("%s/busy.odin", dir), fmt.aprintf("%s// %d\n", SOURCE, i))
		git(t, &runner, dir, "add", "-A")
		git(t, &runner, dir, "commit", "-q", "-m", "change")
	}
	write(t, fmt.aprintf("%s/new.odin", dir), "package x\n\nfresh :: proc(a: int) {\n\tif a > 0 do return\n}\n")

	project, problem := lens.load_project(dir, fixture_config(), &runner)
	testing.expect_value(t, problem, "")
	lens.measure_procedures(project)
	churn := lens.measure_churn(project)
	testing.expect_value(t, churn.commits, 12)
	testing.expect_value(t, churn.status, "limited") // new.odin was never committed
	hotspots := lens.rank_hotspots(project, churn)
	if !testing.expect_value(t, len(hotspots), 2) do return
	testing.expect_value(t, hotspots[0].procedure, "busy")
	testing.expect_value(t, hotspots[0].commits, 12)
	testing.expect_value(t, hotspots[1].commits, 1)

	root, checkout_problem := lens.checkout_revision(&runner, dir, "HEAD~3")
	testing.expect_value(t, checkout_problem, "")
	old, readable := lens.read_text(fmt.aprintf("%s/busy.odin", root))
	testing.expect(t, readable && strings.has_suffix(old, "// 8\n"))
}

@(test)
no_repository_is_a_gap :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	testing.expect_value(t, lens.runner_init(&runner, 60 * time.Second), nil)
	defer lens.runner_destroy(&runner)
	write(t, fmt.aprintf("%s/a.odin", runner.temp_dir), "package x\n")
	project, problem := lens.load_project(runner.temp_dir, fixture_config(), &runner)
	testing.expect_value(t, problem, "")
	testing.expect_value(t, lens.measure_churn(project).status, "unavailable")
	testing.expect_value(t, len(project.gaps), 1)
}

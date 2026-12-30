package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Measuring inside a real terminal, which the command in `terminal` opens.

// The exit code belongs to the terminal and not to the program, so a finished
// probe log is what shows that the program ran.
run_in_terminal :: proc(c: Config, s: Scenario, command: []string, dir: string, env: map[string]string) -> (problem: string) {
	log := env["OPLENS_LOG"]
	program := find_program(c.terminal[0], c.root)
	if program == "" do return fmt.aprintf("%s not found", c.terminal[0])
	args: [dynamic]string
	append(&args, ..c.terminal)
	append(&args, ..command)

	open :: proc(path: string, flags: posix.O_Flags) -> posix.FD {
		return posix.open(strings.clone_to_cstring(path), flags + {.CLOEXEC}, {.IRUSR, .IWUSR})
	}
	in_, out := open("/dev/null", {}), open(fmt.tprintf("%s/terminal.txt", dir), {.WRONLY, .CREAT, .TRUNC})
	defer { posix.close(in_); posix.close(out) }
	p, started := start_process(program, args[:], c.root, env, {in_, out, out})
	if !started do return "cannot start a process"
	begun := time.tick_now()
	for !poll_process(&p) {
		if os.exists(log) {
			time.sleep(200 * time.Millisecond)
			break
		}
		if time.tick_since(begun) > time.Duration(s.timeout_ms) * time.Millisecond {
			problem = fmt.aprintf("still running after %d ms", s.timeout_ms)
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	stop_process(&p)
	if problem == "" && !os.exists(log) do return fmt.aprintf("the terminal closed without a finished probe log; see terminal.txt (%s)", exit_problem(p))
	return
}

// Why a scenario cannot run on this machine, or "".
unavailable :: proc(c: Config, s: Scenario) -> string {
	if s.kind != .Terminal do return ""
	if len(c.terminal) == 0 do return "the configuration names no terminal"
	if find_program(c.terminal[0], c.root) == "" do return fmt.aprintf("%s not found", c.terminal[0])
	for name in c.terminal_needs do if find_program(name, c.root) == "" do return fmt.aprintf("no terminal: %s is not installed", name)
	return ""
}

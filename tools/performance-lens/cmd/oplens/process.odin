package main

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Starting the measured program, directly and without a shell.

Process :: struct {
	pid:    posix.pid_t,
	ended:  bool,
	status: c.int,
}

find_program :: proc(name, root: string) -> string {
	if strings.contains_rune(name, '/') {
		path := name if strings.has_prefix(name, "/") else fmt.aprintf("%s/%s", root, name)
		return path if os.is_file(path) else ""
	}
	for dir in strings.split(os.get_env("PATH", context.allocator), ":") {
		path := fmt.aprintf("%s/%s", dir, name)
		if os.is_file(path) do return path
	}
	return ""
}

// The current environment with `extra` on top, in the form exec wants.
environment :: proc(extra: map[string]string) -> [^]cstring {
	out: [dynamic]cstring
	current, _ := os.environ(context.allocator)
	for pair in current {
		name := pair[:max(strings.index_byte(pair, '='), 0)]
		if name not_in extra do append(&out, strings.clone_to_cstring(pair))
	}
	for name, value in extra do append(&out, fmt.caprintf("%s=%s", name, value))
	append(&out, nil)
	return raw_data(out)
}

// The three descriptors become the program's standard streams. With
// `terminal`, standard input also becomes its controlling terminal.
start_process :: proc(path: string, args: []string, root: string, env: map[string]string, streams: [3]posix.FD, terminal := false) -> (p: Process, ok: bool) {
	argv := make([]cstring, len(args) + 1)
	for a, i in args do argv[i] = strings.clone_to_cstring(a)
	envp := environment(env)
	program, dir := strings.clone_to_cstring(path), strings.clone_to_cstring(root)
	p.pid = posix.fork()
	if p.pid < 0 do return
	if p.pid == 0 { // nothing here may allocate
		posix.setsid() // a new process group, so that all of it can be stopped
		if terminal do ioctl(streams[0], TIOCSCTTY, nil)
		for s, i in streams do posix.dup2(s, posix.FD(i))
		if posix.chdir(dir) == .OK do posix.execve(program, raw_data(argv), envp)
		posix._exit(127)
	}
	return p, true
}

poll_process :: proc(p: ^Process) -> (ended: bool) {
	if !p.ended && posix.waitpid(p.pid, &p.status, {.NOHANG}) == p.pid do p.ended = true
	return p.ended
}

// Ends the program and anything it started.
stop_process :: proc(p: ^Process) {
	posix.killpg(p.pid, .SIGTERM)
	for _ in 0 ..< 100 {
		if poll_process(p) do break
		time.sleep(10 * time.Millisecond)
	}
	posix.killpg(p.pid, .SIGKILL)
	if !p.ended do posix.waitpid(p.pid, &p.status, {})
	p.ended = true
}

// "" if the program ended by itself, successfully.
exit_problem :: proc(p: Process) -> string {
	if posix.WIFEXITED(p.status) {
		code := posix.WEXITSTATUS(p.status)
		if code == 0 do return ""
		if code == 127 do return "the program could not be started (exit code 127)"
		return fmt.aprintf("the program ended with exit code %d", code)
	}
	return fmt.aprintf("the program was ended by %v", posix.WTERMSIG(p.status))
}

foreign import libc "system:c"
foreign libc {
	ioctl :: proc(fd: posix.FD, request: c.ulong, arg: rawptr) -> c.int ---
}
TIOCSCTTY :: 0x540E

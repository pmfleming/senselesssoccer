package main

import probe "../../probe"
import "core:fmt"
import "core:os"
import "core:strconv"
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

// Captures the program's output from a simulated terminal, then plays the same
// bytes into a real one. Only the terminal's work is measured.
run_replay :: proc(c: Config, s: Scenario, program, dir: string, env: map[string]string, l: ^Launch) -> (problem: string) {
	quiet: map[string]string
	for k, v in env do if k != "OPLENS_LOG" do quiet[k] = v
	screen: Screen
	if screen, problem = run_pty(s, program, c.root, dir, quiet, l, keep = true); problem != "" do return
	clear(&l.metrics) // of the capture, not of the terminal
	if screen.images > 0 do return "output that refers to shared memory cannot be replayed: let the program send its images inline"
	if len(screen.frame_bytes) == 0 do return "the program marks no frames with synchronised updates (CSI ? 2026 h and l)"
	capture := fmt.aprintf("%s/capture.bin", dir)
	if err := os.write_entire_file(capture, screen.kept[:]); err != nil do return "cannot write the capture"
	self, _ := os.get_executable_path(context.allocator)
	return run_in_terminal(c, s, {self, "replay", capture, fmt.aprint(s.interval_ms)}, dir, env)
}

// Whole frames, without the questions the program asked its terminal: the
// answers would be mistaken for ours.
split_capture :: proc(bytes: string) -> []string {
	text := bytes
	for query in ([]string{"\e[5n", "\e[c", "\e[?u", "\e[?2026$p"}) do text, _ = strings.remove_all(text, query)
	frames: [dynamic]string
	END :: "\e[?2026l"
	for {
		at := strings.index(text, END)
		if at < 0 do break
		append(&frames, text[:at + len(END)])
		text = text[at + len(END):]
	}
	return frames[:]
}

// Runs inside the terminal. After every frame it asks for the terminal's
// status; the answer comes when everything before it was read and processed.
// That is not yet drawn, and not yet on the display.
command_replay :: proc(o: Options) -> int {
	if len(o.rest) != 2 do fatal("replay needs a capture and an interval")
	bytes, err := os.read_entire_file(o.rest[0], context.allocator)
	if err != nil do fatal("cannot read %s", o.rest[0])
	frames := split_capture(string(bytes))
	interval := strconv.parse_f64(o.rest[1]) or_else 20

	probe.begin()
	defer probe.finish()
	tty := posix.open("/dev/tty", {.RDWR, .NOCTTY})
	if tty < 0 do fatal("replay runs inside a terminal")
	saved: posix.termios
	posix.tcgetattr(tty, &saved)
	raw := saved
	raw.c_iflag -= {.ICRNL, .IXON}
	raw.c_oflag -= {.OPOST}
	raw.c_lflag -= {.ECHO, .ICANON, .IEXTEN, .ISIG}
	posix.tcsetattr(tty, .TCSANOW, &raw)
	size: [4]u16
	ioctl(tty, 0x5413, &size)
	probe.note("grid", fmt.tprintf("%dx%d", size[1], size[0]))

	next := time.tick_now()
	step := time.Duration(interval * f64(time.Millisecond))
	for f in frames {
		probe.frame()
		probe.phase(.Wait)
		if left := time.tick_diff(time.tick_now(), next); left > 0 do time.sleep(left)
		next = time.tick_add(next, step)
		probe.phase(.Write)
		probe.output(len(f))
		if !write_all(tty, f) || !write_all(tty, "\e[5n") do os.exit(5)
		probe.delivered()
		probe.phase(.Consume)
		if !await_answer(tty) do os.exit(6)
	}
	return 0
}

@(private = "file")
write_all :: proc(fd: posix.FD, s: string) -> bool {
	sent := 0
	for sent < len(s) {
		n := posix.write(fd, raw_data(s[sent:]), len(s) - uint(sent))
		if n <= 0 do return false
		sent += int(n)
	}
	return true
}

@(private = "file")
await_answer :: proc(fd: posix.FD) -> bool {
	want := "\e[0n"
	matched := 0
	for {
		p := posix.pollfd{fd = fd, events = {.IN}}
		if posix.poll(&p, 1, 5000) <= 0 do return false
		buffer: [256]u8
		n := posix.read(fd, raw_data(buffer[:]), len(buffer))
		for b in buffer[:max(n, 0)] {
			matched = matched + 1 if b == want[matched] else 1 if b == want[0] else 0
			if matched == len(want) do return true
		}
	}
}

// Why a scenario cannot run on this machine, or "".
unavailable :: proc(c: Config, s: Scenario) -> string {
	if s.kind != .Terminal && s.kind != .Replay do return ""
	if len(c.terminal) == 0 do return "the configuration names no terminal"
	if find_program(c.terminal[0], c.root) == "" do return fmt.aprintf("%s not found", c.terminal[0])
	for name in c.terminal_needs do if find_program(name, c.root) == "" do return fmt.aprintf("no terminal: %s is not installed", name)
	if s.kind == .Replay && !probe.ENABLED do return "oplens itself was built without -define:OPLENS=true, which replay needs"
	return ""
}

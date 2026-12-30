package main

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:sys/posix"
import "core:time"

// Running a program on a pseudo-terminal, with a Screen at the other end.

TIOCSWINSZ :: 0x5414
O_NOCTTY_RDWR :: posix.O_Flags{.RDWR, .NOCTTY, .CLOEXEC}

run_pty :: proc(s: Scenario, program, root, dir: string, env: map[string]string, l: ^Launch, keep := false) -> (screen: Screen, problem: string) {
	screen = {cols = s.cols, rows = s.rows, cell_w = s.cell_w, cell_h = s.cell_h, hash = FNV_START, hash_images = s.digest == .Output, keep = keep}

	master := posix.posix_openpt(O_NOCTTY_RDWR + {.NONBLOCK})
	if master < 0 || posix.grantpt(master) != .OK || posix.unlockpt(master) != .OK do return screen, "cannot open a pseudo-terminal"
	defer posix.close(master)
	size := [4]u16{u16(s.rows), u16(s.cols), u16(s.cols * s.cell_w), u16(s.rows * s.cell_h)}
	ioctl(master, TIOCSWINSZ, &size)
	slave := posix.open(posix.ptsname(master), O_NOCTTY_RDWR)
	if slave < 0 do return screen, "cannot open a pseudo-terminal"
	err := posix.open(strings.clone_to_cstring(fmt.tprintf("%s/stderr.txt", dir)), {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, {.IRUSR, .IWUSR})
	p, started := start_process(program, s.command, root, env, {slave, slave, err}, terminal = true)
	posix.close(slave)
	posix.close(err)
	if !started do return screen, "cannot start a process"

	fingers: Fingers
	begun := time.tick_now()
	quit_sent := false
	buffer := make([]u8, 1 << 20)
	defer delete(buffer)
	for {
		elapsed := time.duration_milliseconds(time.tick_since(begun))
		if elapsed > f64(s.timeout_ms) {
			stop_process(&p)
			return screen, fmt.aprintf("still running after %d ms", s.timeout_ms)
		}
		if s.run_ms > 0 && elapsed > f64(s.run_ms) && !quit_sent {
			append(&screen.reply, s.quit)
			quit_sent = true
		}
		if s.kind == .Latency && !quit_sent {
			if fingers_move(&fingers, s, &screen) {
				append(&screen.reply, s.quit)
				quit_sent = true
			}
		}
		if len(screen.reply) > 0 {
			n := posix.write(master, raw_data(screen.reply), uint(len(screen.reply)))
			if n > 0 do remove_range(&screen.reply, 0, int(n))
		}
		fd := posix.pollfd{fd = master, events = {.IN}}
		posix.poll(&fd, 1, 1)
		room := len(buffer)
		if s.read_bytes_per_ms > 0 {
			// The program feels it as with a real terminal: once the kernel's buffer is full, its writes wait.
			room = min(room, int(time.duration_milliseconds(time.tick_since(begun)) * f64(s.read_bytes_per_ms)) - screen.total)
			if room <= 0 { time.sleep(time.Millisecond); continue }
		}
		n := posix.read(master, raw_data(buffer), uint(room))
		if n > 0 {
			screen_feed(&screen, buffer[:n], time.tick_now(), fingers_frame, &fingers)
		} else if poll_process(&p) do break // all output was read before the end
		free_all(context.temp_allocator)
	}
	if problem = exit_problem(p); problem != "" do return

	m := &l.metrics
	m["pty.bytes"] = f64(screen.total)
	m["pty.frames"] = f64(len(screen.frame_bytes))
	if screen.images > 0 do m["pty.shared_images"] = f64(screen.images)
	add_spread(m, "pty.frame", "_bytes", screen.frame_bytes[:])
	intervals: [dynamic]f64
	for at, i in screen.frame_times do if i > s.warmup_frames do append(&intervals, time.duration_milliseconds(time.tick_diff(screen.frame_times[i - 1], at)))
	add_spread(m, "pty.interval", "_ms", intervals[:])
	if s.kind == .Latency {
		if fingers.unasked do return screen, fmt.aprintf("%q appears or disappears without a key, so it answers nothing", s.expect)
		if len(fingers.took) < s.samples do return screen, fmt.aprintf("only %d of %d inputs were answered; the first missing one was input %d", len(fingers.took), s.samples, fingers.unanswered)
		add_spread(m, "latency", "_ms", fingers.took[:])
	}
	return
}

// ---------------------------------------------------------------- latency

// An answer may take this long. Before the first key the program is watched for
// as long, so that a word which comes by itself is not taken for one.
ANSWER_LIMIT :: time.Second

// Presses a key at random moments and waits for the frame that shows the
// result. This is the time from the program's input to its output: the
// keyboard, the terminal's own drawing, the compositor and the display come on
// top. It is not the delay a player's eyes see.
Fingers :: struct {
	state:      enum { Start, Rest, Waiting, Undo },
	next:       time.Tick, // when to press, in Rest
	pressed:    time.Tick,
	looking_for: string,
	seen:       bool, // whether the last complete frame showed it
	frames:     int,
	took:       [dynamic]f64,
	unanswered: int,
	unasked:    bool, // the answer came or went without a key
}

@(private = "file")
rest :: proc(f: ^Fingers, at_least: f64) {
	// Random, so that presses fall evenly over the program's tick.
	f.next = time.tick_add(time.tick_now(), time.Duration((at_least + rand.float64() * 40) * f64(time.Millisecond)))
}

fingers_frame :: proc(s: ^Screen, at: time.Tick, user: rawptr) {
	f := (^Fingers)(user)
	f.frames += 1
	if f.looking_for == "" do return
	seen := strings.contains(string(s.frame[:]), f.looking_for)
	if seen != f.seen do f.unasked ||= seen ? f.state != .Waiting : f.state != .Rest
	f.seen = seen
	if f.state == .Waiting && f.seen {
		append(&f.took, time.duration_milliseconds(time.tick_diff(f.pressed, at)))
		f.state = .Undo
		rest(f, 10)
	}
}

// True when all samples were taken, or the program stopped answering.
fingers_move :: proc(f: ^Fingers, s: Scenario, screen: ^Screen) -> (done: bool) {
	if f.unasked do return true
	switch f.state {
	case .Start:
		if f.looking_for == "" do f.pressed = time.tick_now()
		f.looking_for = s.expect
		if f.frames < 25 || time.tick_since(f.pressed) < ANSWER_LIMIT do return
		f.state = .Rest
		rest(f, 0)
	case .Rest:
		if f.seen || time.tick_since(f.next) < 0 do return
		if len(f.took) >= s.samples do return true
		append(&screen.reply, s.send)
		f.pressed = time.tick_now()
		f.state = .Waiting
	case .Waiting:
		if time.tick_since(f.pressed) > ANSWER_LIMIT { f.unanswered = len(f.took) + 1; return true }
	case .Undo:
		if time.tick_since(f.next) < 0 do return
		append(&screen.reply, s.reset)
		f.state = .Rest
		rest(f, 30)
	}
	return
}

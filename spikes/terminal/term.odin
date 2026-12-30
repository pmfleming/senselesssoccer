package main

import oplens "../../tools/performance-lens/probe"
import "core:c"
import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/linux"
import "core:sys/posix"
import "core:time"

// Terminal layer: raw tty, kitty keyboard protocol (real key-up events),
// synchronised output, non-blocking writes so a slow terminal drops frames
// instead of slowing the 50 Hz simulation.

Key :: enum { Up, Down, Left, Right, Fire }

Term :: struct {
	fd:         posix.FD,
	saved:      posix.termios,
	cols, rows: int,
	cw, ch:     int, // cell size in pixels, 0 if unknown
	out:        strings.Builder,
	sent:       int,
	inbuf:      [4096]u8,
	inlen:      int,
	held:       [Key]bool,
	tapped:     [Key]bool, // pressed since last read, so sub-tick taps survive
	pressed:    [dynamic]rune,
	quit:       bool,
	kbd_ok:     bool,
	da_seen:    bool,
	img_ok:     bool, // takes pictures through shared memory
	acks:       int, // replies to CSI 5n, used to time the terminal
}

stop_requested: bool

term_size :: proc(t: ^Term) {
	ws: struct { row, col, xp, yp: u16 }
	linux.ioctl(linux.Fd(t.fd), linux.TIOCGWINSZ, uintptr(&ws))
	t.cols, t.rows = max(int(ws.col), 20), max(int(ws.row), 8)
	t.cw, t.ch = int(ws.xp) / t.cols, int(ws.yp) / t.rows
}

term_open :: proc(t: ^Term) -> bool {
	// A fresh open file description: O_NONBLOCK must not leak to the shell.
	t.fd = posix.open("/dev/tty", {.RDWR, .NOCTTY, .NONBLOCK})
	if t.fd < 0 do return false
	if posix.tcgetattr(t.fd, &t.saved) != .OK {
		posix.close(t.fd)
		return false
	}
	raw := t.saved
	raw.c_iflag -= {.BRKINT, .ICRNL, .INPCK, .ISTRIP, .IXON}
	raw.c_oflag -= {.OPOST}
	raw.c_lflag -= {.ECHO, .ICANON, .IEXTEN, .ISIG}
	if posix.tcsetattr(t.fd, .TCSAFLUSH, &raw) != .OK {
		posix.close(t.fd)
		return false
	}
	on_stop :: proc "c" (_: posix.Signal) { stop_requested = true }
	posix.signal(.SIGTERM, on_stop)
	posix.signal(.SIGHUP, on_stop)
	posix.signal(.SIGINT, on_stop)
	term_size(t)
	reserve(&t.pressed, 64) // so that a key press allocates nothing
	// Alt screen, hide cursor, no autowrap, focus events, then keyboard flags
	// 1 (disambiguate) + 2 (event types) + 8 (all keys as escape codes).
	// The query pair tells us whether the terminal understood.
	strings.write_string(&t.out, "\e[?1049h\e[?25l\e[?7l\e[?1004h\e[>11u\e[2J\e[?u")
	// Offer one pixel through shared memory; the answer says whether pictures work.
	probe := shm_name(0)
	if px, ok := shm_make(probe, 4); ok {
		posix.munmap(raw_data(px), len(px))
		fmt.sbprintf(&t.out, "\e_Ga=q,i=99,f=32,t=s,s=1,v=1,S=4;%s\e\\", base64.encode(transmute([]u8)string(probe), allocator = context.temp_allocator))
	}
	strings.write_string(&t.out, "\e[c")
	for _ in 0 ..< 100 {
		term_flush(t)
		term_wait(t, 10 * time.Millisecond)
		term_read(t)
		if t.da_seen do break
	}
	// A terminal that takes a picture also deletes it; one that does not would
	// fill the memory, so it gets characters.
	if posix.shm_unlink(probe) == .OK do t.img_ok = false
	return true
}

term_close :: proc(t: ^Term) {
	strings.builder_reset(&t.out)
	t.sent = 0
	strings.write_string(&t.out, "\e[?2026l\e_Ga=d,d=A,q=2\e\\\e[<u\e[?1004l\e[?7h\e[0m\e[?25h\e[?1049l")
	for _ in 0 ..< 50 {
		if term_flush(t) do break
		term_wait(t, 10 * time.Millisecond)
	}
	if posix.tcsetattr(t.fd, .TCSAFLUSH, &t.saved) != .OK do fmt.eprintln("Could not restore the terminal; type: reset")
	posix.close(t.fd)
}

shm_name :: proc(seq: int) -> cstring {
	return fmt.ctprintf("/ssoc-%d-%d", posix.getpid(), seq)
}

shm_make :: proc(name: cstring, size: int) -> (mem: []u8, ok: bool) {
	fd := posix.shm_open(name, {.RDWR, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
	if fd < 0 do return
	defer posix.close(fd)
	if posix.ftruncate(fd, posix.off_t(size)) != .OK do return
	p := posix.mmap(nil, c.size_t(size), {.READ, .WRITE}, {.SHARED}, fd)
	if p == posix.MAP_FAILED do return
	return ([^]u8)(p)[:size], true
}

// Returns true once everything queued has been handed to the terminal.
term_flush :: proc(t: ^Term) -> bool {
	for t.sent < len(t.out.buf) {
		n := posix.write(t.fd, raw_data(t.out.buf[t.sent:]), c.size_t(len(t.out.buf[t.sent:])))
		if n <= 0 do return false
		t.sent += int(n)
	}
	strings.builder_reset(&t.out)
	t.sent = 0
	oplens.delivered()
	return true
}

// ppoll, because poll rounds to whole milliseconds and frames come out uneven.
term_wait :: proc(t: ^Term, d: time.Duration) {
	p := [1]linux.Poll_Fd{{fd = linux.Fd(t.fd), events = {.IN}}}
	if t.sent < len(t.out.buf) do p[0].events += {.OUT}
	ns := uint(max(d, 0))
	limit := linux.Time_Spec{ns / 1e9, ns % 1e9}
	_, _ = linux.ppoll(p[:], &limit, nil) // a signal only ends the wait early
}

term_read :: proc(t: ^Term) {
	for {
		n := posix.read(t.fd, raw_data(t.inbuf[t.inlen:]), c.size_t(len(t.inbuf) - t.inlen))
		if n <= 0 do break
		t.inlen += int(n)
		used := parse_input(t, t.inbuf[:t.inlen])
		copy(t.inbuf[:], t.inbuf[used:t.inlen])
		t.inlen -= used
		if t.inlen == len(t.inbuf) do t.inlen = 0
	}
}

// Handles every complete sequence; returns bytes used.
parse_input :: proc(t: ^Term, b: []u8) -> int {
	i := 0
	for i < len(b) {
		if b[i] != 0x1b { i += 1; continue }
		n := sequence_length(b[i:])
		if n == 0 do return i
		seq := b[i:][:n]
		i += n
		if seq[1] == '[' do handle_csi(t, seq[2:n - 1], seq[n - 1])
		// The answer to whether pictures work.
		if seq[1] == '_' && strings.has_suffix(string(seq), "i=99;OK\e\\") do t.img_ok = true
	}
	return i
}

// Of the escape sequence at the start of b, or 0 if its end has not arrived.
sequence_length :: proc(b: []u8) -> int {
	if len(b) < 2 do return 0
	switch b[1] {
	case '_': return strings.index(string(b), "\e\\") + 2 if strings.contains(string(b), "\e\\") else 0
	case '[':
		for ch, i in b[2:] do if ch >= 0x40 && ch <= 0x7e do return i + 3
		return 0
	}
	return 2
}

handle_csi :: proc(t: ^Term, params: []u8, final: u8) {
	if len(params) > 0 && params[0] == '?' {
		if final == 'u' do t.kbd_ok = true
		if final == 'c' do t.da_seen = true
		return
	}
	p := csi_numbers(params) // code[:alt] ; mods[:event]
	code, mods, event := p[0][0], max(p[1][0], 1) - 1, p[1][1]
	switch final {
	case 'O': t.held = {}; return // focus lost: no key-ups will arrive
	case 'n': t.acks += 1; return
	case 'A' ..= 'D': code = ARROWS[final - 'A']
	case 'u':
	case: return
	}
	if key, ok := game_key(code); ok {
		t.held[key] = event != 3
		if event < 2 do t.tapped[key] = true
	} else if event < 2 {
		if code == 'c' && mods & 4 != 0 do t.quit = true
		append(&t.pressed, rune(code))
	}
}

// Up to three fields, each with up to three parts.
csi_numbers :: proc(params: []u8) -> (p: [3][3]int) {
	f, s := 0, 0
	for ch in params {
		switch {
		case ch == ';': f += 1; s = 0
		case ch == ':': s += 1
		case ch >= '0' && ch <= '9' && f < 3 && s < 3: p[f][s] = p[f][s] * 10 + int(ch - '0')
		}
	}
	return
}

ARROWS := [4]int{'w', 's', 'd', 'a'} // up, down, right, left

game_key :: proc(code: int) -> (key: Key, ok: bool) {
	switch code {
	case 'w': return .Up, true
	case 's': return .Down, true
	case 'a': return .Left, true
	case 'd': return .Right, true
	case ' ', 'j', 'k', 13: return .Fire, true
	}
	return
}

// Stick direction 0..7 clockwise from up, or -1.
stick :: proc(k: [Key]bool) -> int {
	x := int(k[.Right]) - int(k[.Left])
	y := int(k[.Down]) - int(k[.Up])
	table := [3][3]int{{7, 0, 1}, {6, -1, 2}, {5, 4, 3}}
	return table[y + 1][x + 1]
}

goto :: proc(b: ^strings.Builder, row, col: int) {
	fmt.sbprintf(b, "\e[%d;%dH", row, col)
}

package main

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/posix"
import "core:time"

// The far end of a pseudo-terminal: enough of a terminal for a program to
// start and run. It draws nothing and reads at once, so what is measured
// against it is the program alone.

Screen :: struct {
	cols, rows, cell_w, cell_h: int,
	reply:       [dynamic]u8, // to be typed into the program
	frame:       [dynamic]u8, // output since the last completed frame
	frame_bytes: [dynamic]f64,
	total:       int,
	hash:        u64,
	images:      int, // released shared-memory images
	keep:        bool, // record all output in `kept`
	kept:        [dynamic]u8,

	// position within an escape sequence
	mode:        enum { Text, Escape, Control, Command, Command_End },
	sequence:    [dynamic]u8,
}

// Called when the program finished one synchronised update.
Frame_End :: proc(s: ^Screen, at: time.Tick, user: rawptr)

screen_feed :: proc(s: ^Screen, bytes: []u8, at: time.Tick, on_frame: Frame_End = nil, user: rawptr = nil) {
	s.total += len(bytes)
	if s.keep do append(&s.kept, ..bytes)
	for b in bytes {
		s.hash = (s.hash ~ u64(b)) * 0x100000001b3
		append(&s.frame, b)
		switch s.mode {
		case .Text:
			if b == 0x1b do s.mode = .Escape
		case .Escape:
			clear(&s.sequence)
			switch b {
			case '[': s.mode = .Control
			case '_', ']', 'P', '^': s.mode = .Command
			case: s.mode = .Text
			}
		case .Control:
			append(&s.sequence, b)
			if b >= 0x40 && b <= 0x7e {
				s.mode = .Text
				if string(s.sequence[:]) == "?2026l" {
					append(&s.frame_bytes, f64(len(s.frame)))
					if on_frame != nil do on_frame(s, at, user)
					clear(&s.frame)
				} else do answer_control(s, string(s.sequence[:]))
			}
		case .Command:
			if b == 0x1b do s.mode = .Command_End
			else if b == 0x07 { s.mode = .Text; answer_command(s, string(s.sequence[:])) }
			else if len(s.sequence) < 512 do append(&s.sequence, b)
		case .Command_End:
			s.mode = .Text
			answer_command(s, string(s.sequence[:]))
		}
	}
}

@(private = "file")
answer_control :: proc(s: ^Screen, sequence: string) {
	answer: string
	switch sequence {
	case "?u": answer = "\e[?0u" // keyboard protocol flags
	case "c", "0c": answer = "\e[?62;22c" // device attributes
	case "5n": answer = "\e[0n" // status: how a program learns that its output was read
	case "6n": answer = "\e[1;1R"
	case "?2026$p": answer = "\e[?2026;2$y"
	case "14t": answer = fmt.tprintf("\e[4;%d;%dt", s.rows * s.cell_h, s.cols * s.cell_w)
	case "16t": answer = fmt.tprintf("\e[6;%d;%dt", s.cell_h, s.cell_w)
	case "18t": answer = fmt.tprintf("\e[8;%d;%dt", s.rows, s.cols)
	}
	append(&s.reply, answer)
}

// Kitty graphics. The terminal must remove a shared-memory image once it has
// read it; nobody else will, and it would fill the machine's memory.
@(private = "file")
answer_command :: proc(s: ^Screen, sequence: string) {
	if len(sequence) == 0 || sequence[0] != 'G' do return
	end := strings.index_byte(sequence, ';')
	keys := sequence[1:end] if end >= 0 else sequence[1:]
	shared, query := false, false
	id := "0"
	for pair in strings.split_iterator(&keys, ",") {
		switch pair {
		case "t=s": shared = true
		case "a=q": query = true
		}
		if strings.has_prefix(pair, "i=") do id = pair[2:]
	}
	if shared && end >= 0 {
		name, err := base64.decode(sequence[end + 1:], allocator = context.temp_allocator)
		if err == nil && posix.shm_unlink(strings.clone_to_cstring(string(name), context.temp_allocator)) == .OK do s.images += 1
	}
	if query do append(&s.reply, fmt.tprintf("\e_Gi=%s;OK\e\\", id))
}

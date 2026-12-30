package main

import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sys/posix"
import "core:time"

// The far end of a pseudo-terminal: enough of a terminal for a program to
// start and run. It draws nothing and reads at once, so what is measured
// against it is the program alone.

Screen :: struct {
	cols, rows, cell_w, cell_h: int,
	reply:       [dynamic]u8, // to be typed into the program
	frame:       [dynamic]u8, // output since the open frame began, or since the last one ended
	open:        bool, // inside a synchronised update, which is what counts as a frame
	opened_at:   int, // bytes before the frame
	frame_bytes: [dynamic]f64,
	frame_times: [dynamic]time.Tick, // when their ends were read
	total:       int,
	hash:        u64, // of all complete frames
	hash_images: bool, // with their pixels in place of the names, which differ in every run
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
	if s.keep do append(&s.kept, ..bytes)
	for b in bytes {
		s.total += 1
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
				switch string(s.sequence[:]) {
				case "?2026h":
					OPENING :: len("\e[?2026h")
					remove_range(&s.frame, 0, len(s.frame) - OPENING)
					s.open, s.opened_at = true, s.total - OPENING
				case "?2026l":
					// Programs also send this on its own, to be safe when they leave.
					if s.open {
						append(&s.frame_bytes, f64(s.total - s.opened_at))
						append(&s.frame_times, at)
						s.hash = fnv(s.hash, s.frame[:])
						if on_frame != nil do on_frame(s, at, user)
					}
					clear(&s.frame)
					s.open = false
				case: answer_control(s, string(s.sequence[:]))
				}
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

FNV_START :: u64(0xcbf29ce484222325)

@(private = "file")
fnv :: proc(hash: u64, bytes: []u8) -> u64 {
	hash := hash
	for b in bytes do hash = (hash ~ u64(b)) * 0x100000001b3
	return hash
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

@(private = "file")
hash_shared :: proc(name: cstring) -> (hash: u64) {
	hash = FNV_START
	fd := posix.shm_open(name, {}, {})
	if fd < 0 do return
	defer posix.close(fd)
	buffer: [1 << 16]u8
	for {
		n := posix.read(fd, raw_data(buffer[:]), len(buffer))
		if n <= 0 do return
		hash = fnv(hash, buffer[:n])
	}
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
		path := strings.clone_to_cstring(string(name), context.temp_allocator)
		if err == nil && s.hash_images {
			pixels := hash_shared(path)
			resize(&s.frame, len(s.frame) - len(sequence[end:]) - len("\e")) // the name and the end of the command
			append(&s.frame, ..mem.ptr_to_bytes(&pixels))
		}
		if err == nil && posix.shm_unlink(path) == .OK do s.images += 1
	}
	if query do append(&s.reply, fmt.tprintf("\e_Gi=%s;OK\e\\", id))
}

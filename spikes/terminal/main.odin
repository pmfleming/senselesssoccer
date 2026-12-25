package main

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

HELP :: `senseless terminal spike: Liverpool v Manchester United

  WASD or arrows   run (8 directions)
  Space, J or Enter   tap: pass   hold: kick or shoot   no ball: slide tackle / header
  WASD just after a kick   aftertouch: sideways curls, back lifts
  - and =   slower and faster (50 is the PAL Amiga, 60 an NTSC one, 70 the PC)
  P pause   V wide view   R renderer   C computer plays your side   F stats   Q quit

Options: --demo  --wide  --speed 50|60|70|80 --mode octant|half|kitty  --minutes 3|5|7|10  --seed N
         --bench FILE  --no-shm`

Options :: struct {
	demo, no_shm, wide, mode_set: bool,
	mode:    Mode,
	minutes: int,
	speed:   int, // simulation steps per second
	seed:    u32,
	bench:   string,
}

main :: proc() {
	o := Options{minutes = 3, speed = 60, seed = u32(time.now()._nsec / 1000)}
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		next := args[i + 1] if i + 1 < len(args) else ""
		switch args[i] {
		case "--demo": o.demo = true
		case "--wide": o.wide = true
		case "--no-shm": o.no_shm = true
		case "--mode": o.mode = .Half if next == "half" else .Kitty if next == "kitty" else .Octant; o.mode_set = true; i += 1
		case "--speed": o.speed = clamp(strconv.parse_int(next) or_else 60, 25, 120); i += 1
		case "--minutes": o.minutes = strconv.parse_int(next) or_else 3; i += 1
		case "--seed": o.seed = u32(strconv.parse_int(next) or_else 1); i += 1
		case "--bench": o.bench = next; i += 1
		case: fmt.println(HELP); return
		}
	}
	play(o)
}

RESTART_NAMES := [Restart]string{
	.Kick_Off = "Kick-off", .Throw_In = "Throw-in", .Corner = "Corner", .Goal_Kick = "Goal kick", .Keeper = "Keeper's ball",
	.Free_Kick = "Free kick", .Penalty = "PENALTY",
}

EVENT_NAMES := [Event]string{
	.None = "", .Pass = "pass to ", .Free_Pass = "pass into space", .Kick = "kick", .Shot = "shot by ",
	.Slide = "slide tackle", .Tackle_Won = "tackle won", .Header = "header",
}

hud :: proc(b: ^strings.Builder, t: ^Term, g: ^Game, human: int, paused: bool, stats: string) {
	fmt.sbprintf(b, "\e[1;1H\e[0;1;48;2;0;0;0m\e[2K\e[38;2;255;110;110m  %s \e[97m%d - %d \e[38;2;235;235;235m%s\e[22;38;2;170;200;170m   %02d:%02d", TEAMS[0].name, g.teams[0].score, g.teams[1].score, TEAMS[1].name, g.seconds / 60, g.seconds % 60)
	if msg := "PAUSED" if paused else headline(g); msg != "" do fmt.sbprintf(b, "   \e[1;38;2;255;236;90m%s", msg)
	help := "WASD run   Space pass / hold to kick / tackle   P pause   R renderer   Q quit"
	fmt.sbprintf(b, "\e[%d;1H\e[0;48;2;0;0;0m\e[2K\e[1;38;2;255;236;90m  %s\e[22;38;2;150;180;150m   %s\e[0m", t.rows, whats_on(g, human), stats if stats != "" else help)
}

// Beside the score.
headline :: proc(g: ^Game) -> string {
	switch g.phase {
	case .Play:
	case .Goal:
		p := &g.players[g.scorer]
		return fmt.tprintf("GOAL!  %s%s", data(p).name, " (o.g.)" if p.team != g.scored_by else "")
	case .Half_Time: return "HALF TIME"
	case .Full_Time: return "FULL TIME   N: new match   Q: quit"
	case .Restart:
		if g.card == .None do return RESTART_NAMES[g.restart]
		return fmt.tprintf("%s   %s card: %s", RESTART_NAMES[g.restart], "Yellow" if g.card == .Yellow else "RED", data(&g.players[g.card_for]).name)
	}
	return ""
}

// Your player, and what the last press of the button did.
whats_on :: proc(g: ^Game, human: int) -> string {
	if human < 0 do return "Computer v computer"
	c := data(&g.players[g.teams[human].controlled])
	who := fmt.tprintf("%d %s", c.number, c.name)
	event := g.event[human]
	if g.event_age[human] >= 75 || event == .None do return who
	name := data(&g.players[g.event_by[human]]).name if event == .Pass || event == .Shot else ""
	return fmt.tprintf("%-16s %-22s", who, fmt.tprint(EVENT_NAMES[event], name, sep = ""))
}

// Everything one sitting needs.
Session :: struct {
	t:          ^Term,
	g:          ^Game,
	o:          Options,
	enc:        Encoder,
	frame:      Frame,
	pic:        Picture,
	human:      int, // team played by a person, or -1
	paused:     bool,
	show_stats: bool,
	speed_note: int, // steps the speed stays on show
	stats:      string,
	stats_buf:  [256]u8,
	stat_at:    time.Tick,
	drawn, dropped, bytes: int, // since stat_at
	work:       time.Duration,
}

CLEAR :: "\e[0;48;2;0;0;0m\e[2J"

play :: proc(o: Options) {
	t := new(Term)
	if !term_open(t) { fmt.eprintln("No terminal: run this inside one."); os.exit(1) }
	if !t.kbd_ok {
		term_close(t)
		fmt.eprintln("This terminal does not report key releases (kitty keyboard protocol), so held WASD\ncannot work. Try Ghostty, kitty, foot or WezTerm, and run outside tmux.")
		os.exit(1)
	}
	s := new(Session)
	s.t, s.g, s.o = t, new(Game), o
	s.human = -1 if o.demo || o.bench != "" else 0
	s.enc = {mode = o.mode, full = true, shm = t.img_ok && !o.no_shm}
	if !o.mode_set && s.enc.shm do s.enc.mode = .Kitty // closest to the original
	s.stat_at = time.tick_now()
	game_init(s.g, o.seed, o.minutes)
	result := ""
	if o.bench != "" do result = bench(s)
	else do run_loop(s)
	term_close(t)
	for i in s.enc.took + 1 ..= s.enc.seq do posix.shm_unlink(shm_name(i)) // any the terminal never took
	if o.bench != "" do _ = os.write_entire_file(o.bench, transmute([]u8)result)
}

run_loop :: proc(s: ^Session) {
	next := time.tick_now()
	for !s.t.quit && !stop_requested {
		next = wait_until(s.t, next, time.Second / time.Duration(s.o.speed))
		handle_keys(s)
		if !s.paused do step(s)
		// Drop the frame if the terminal is behind.
		if s.t.sent < len(s.t.out.buf) && !term_flush(s.t) || s.enc.mode == .Kitty && s.enc.shm && !picture_due(&s.enc) {
			s.dropped += 1
			continue
		}
		show_frame(s)
		update_stats(s)
		free_all(context.temp_allocator)
	}
}

// Reads keys until the step is due; returns when the one after is.
wait_until :: proc(t: ^Term, due: time.Tick, step: time.Duration) -> time.Tick {
	for {
		left := time.tick_diff(time.tick_now(), due)
		if left <= 0 do break
		term_wait(t, left)
		term_read(t)
		term_flush(t)
	}
	next := time.tick_add(due, step)
	late := time.tick_diff(next, time.tick_now()) > 5 * step // suspended: do not race to catch up
	return time.tick_now() if late else next
}

handle_keys :: proc(s: ^Session) {
	for r in s.t.pressed {
		switch r {
		case 'q': s.t.quit = true
		case 'p': s.paused = !s.paused
		case '-', '=', '+':
			s.o.speed = clamp(s.o.speed + (-5 if r == '-' else 5), 40, 100)
			s.speed_note = s.o.speed * 2
		case 'r':
			s.enc.mode = Mode((int(s.enc.mode) + 1) % len(Mode))
			s.pic = {} // place it afresh
			strings.write_string(&s.t.out, "\e_Ga=d,d=A,q=2\e\\")
		case 'c': s.human = -1 if s.human == 0 else 0
		case 'v': s.o.wide = !s.o.wide
		case 'f': s.show_stats = !s.show_stats; s.stats = ""
		case 'n': if s.g.phase == .Full_Time do game_init(s.g, s.g.rng, s.o.minutes)
		}
	}
	clear(&s.t.pressed)
}

step :: proc(s: ^Session) {
	t, g := s.t, s.g
	g.teams[0].cpu, g.teams[1].cpu = s.human != 0, true
	in_ := Input{stick(t.held), t.held[.Fire]}
	if g.tick & 1 == 1 { // Liverpool's turn is the coming (even) tick
		in_.fire |= t.tapped[.Fire]
		// A flick shorter than one 40 ms turn still counts.
		if in_.dir < 0 do in_.dir = stick(t.tapped)
		t.tapped = {}
	}
	game_step(g, {in_, IDLE})
}

show_frame :: proc(s: ^Session) {
	start := time.tick_now()
	out := &s.t.out
	term_size(s.t)
	if pic := place_picture(s.t, s.enc.mode, s.o.wide); pic != s.pic {
		s.pic, s.enc.full = pic, true
		strings.write_string(out, CLEAR)
	}
	frame_resize(&s.frame, s.pic.w, s.pic.h)
	draw_game(&s.frame, s.g, s.human)
	strings.write_string(out, "\e[?2026h")
	if s.enc.mode == .Kitty do encode_kitty(&s.enc, out, &s.frame, s.pic)
	else do encode_cells(&s.enc, out, &s.frame, s.pic)
	hud(out, s.t, s.g, s.human, s.paused, s.stats)
	strings.write_string(out, "\e[?2026l")
	if s.o.bench != "" do strings.write_string(out, "\e[5n")
	s.bytes += len(out.buf)
	s.drawn += 1
	s.work += time.tick_since(start)
	term_flush(s.t)
}

update_stats :: proc(s: ^Session) {
	if s.speed_note > 0 {
		s.speed_note -= 1
		s.stats = "" if s.speed_note == 0 else fmt.bprintf(s.stats_buf[:], "Speed %d (the PAL Amiga is 50)", s.o.speed)
		return
	}
	if time.tick_since(s.stat_at) < time.Second do return
	if s.show_stats do s.stats = fmt.bprintf(s.stats_buf[:], "%s %dx%d px   %d fps   %d dropped   %.0f kB/frame   %.2f ms/frame", s.enc.mode, s.pic.w, s.pic.h, s.drawn, s.dropped, f64(s.bytes) / 1024 / f64(s.drawn), time.duration_milliseconds(s.work) / f64(s.drawn))
	s.stat_at = time.tick_now()
	s.drawn, s.dropped, s.bytes, s.work = 0, 0, 0, 0
}

// Frames as fast as the terminal takes them, each waited for.
bench :: proc(s: ^Session) -> string {
	ms: [500]f64
	for &v in ms {
		step(s)
		start := time.tick_now()
		show_frame(s)
		for s.t.acks < s.drawn && time.tick_since(start) < 5 * time.Second {
			term_wait(s.t, 5 * time.Millisecond)
			term_flush(s.t)
			term_read(s.t)
		}
		v = time.duration_milliseconds(time.tick_since(start))
	}
	n := f64(len(ms))
	mean := math.sum(ms[:]) / n
	slice.sort(ms[:])
	return fmt.aprintf("%v %dx%d px in %dx%d cells: %.0f kB/frame, own work %.2f ms, round trip mean %.2f p50 %.2f p99 %.2f max %.2f ms => %.0f fps\n", s.enc.mode, s.pic.w, s.pic.h, s.t.cols, s.t.rows, f64(s.bytes) / 1024 / n, time.duration_milliseconds(s.work) / n, mean, ms[250], ms[495], ms[499], 1000 / mean)
}

package main

import "core:fmt"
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
         --bench FILE  --selftest`

Options :: struct {
	demo, selftest, no_shm, wide, mode_set: bool,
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
		case "--selftest": o.selftest = true
		case "--no-shm": o.no_shm = true
		case "--shots": shot_report(60); return
		case "--feel": feel_report(40); return
		case "--solo": solo_report(100); return
		case "--mode": o.mode = .Half if next == "half" else .Kitty if next == "kitty" else .Octant; o.mode_set = true; i += 1
		case "--speed": o.speed = clamp(strconv.parse_int(next) or_else 60, 25, 120); i += 1
		case "--minutes": o.minutes = strconv.parse_int(next) or_else 3; i += 1
		case "--seed": o.seed = u32(strconv.parse_int(next) or_else 1); i += 1
		case "--bench": o.bench = next; i += 1
		case: fmt.println(HELP); return
		}
	}
	if o.selftest do os.exit(0 if selftest() else 1)
	play(o)
}

RESTART_NAMES := [Restart]string{
	.Kick_Off = "Kick-off", .Throw_In = "Throw-in", .Corner = "Corner", .Goal_Kick = "Goal kick", .Keeper = "Keeper's ball",
	.Free_Kick = "Free kick", .Penalty = "PENALTY",
}

hud :: proc(b: ^strings.Builder, t: ^Term, g: ^Game, human: int, paused: bool, stats: string) {
	a, z := &g.teams[0], &g.teams[1]
	fmt.sbprintf(b, "\e[1;1H\e[0;1;48;2;0;0;0m\e[2K\e[38;2;255;110;110m  %s \e[97m%d - %d \e[38;2;235;235;235m%s\e[22;38;2;170;200;170m   %02d:%02d", TEAMS[0].name, a.score, z.score, TEAMS[1].name, g.seconds / 60, g.seconds % 60)
	msg := ""
	switch g.phase {
	case .Goal: msg = fmt.tprintf("GOAL!  %s%s", data(&g.players[g.scorer]).name, " (o.g.)" if g.players[g.scorer].team != g.scored_by else "")
	case .Half_Time: msg = "HALF TIME"
	case .Full_Time: msg = "FULL TIME   N: new match   Q: quit"
	case .Restart:
		msg = RESTART_NAMES[g.restart]
		if g.card != .None do msg = fmt.tprintf("%s   %s card: %s", msg, "Yellow" if g.card == .Yellow else "RED", data(&g.players[g.card_for]).name)
	case .Play:
	}
	if paused do msg = "PAUSED"
	if msg != "" do fmt.sbprintf(b, "   \e[1;38;2;255;236;90m%s", msg)
	c := data(&g.players[g.teams[max(human, 0)].controlled])
	who := fmt.tprintf("%d %s", c.number, c.name) if human >= 0 else "Computer v computer"
	if human >= 0 && g.event_age[human] < 75 && g.event[human] != .None {
		by := data(&g.players[g.event_by[human]]).name
		did := ""
		switch g.event[human] {
		case .None:
		case .Pass: did = fmt.tprintf("pass to %s", by)
		case .Free_Pass: did = "pass into space"
		case .Kick: did = "kick"
		case .Shot: did = fmt.tprintf("shot by %s", by)
		case .Slide: did = "slide tackle"
		case .Tackle_Won: did = "tackle won"
		case .Header: did = "header"
		}
		who = fmt.tprintf("%-16s %-22s", who, did)
	}
	fmt.sbprintf(b, "\e[%d;1H\e[0;48;2;0;0;0m\e[2K\e[1;38;2;255;236;90m  %s\e[22;38;2;150;180;150m   %s", t.rows, who, stats if stats != "" else "WASD run   Space pass / hold to kick / tackle   P pause   R renderer   Q quit")
	strings.write_string(b, "\e[0m")
}

play :: proc(o: Options) {
	t := new(Term)
	if !term_open(t) { fmt.eprintln("No terminal: run this inside one."); os.exit(1) }
	if !t.kbd_ok {
		term_close(t)
		fmt.eprintln("This terminal does not report key releases (kitty keyboard protocol), so held WASD\ncannot work. Try Ghostty, kitty, foot or WezTerm, and run outside tmux.")
		os.exit(1)
	}
	g := new(Game)
	game_init(g, o.seed, o.minutes)
	enc := Encoder{mode = o.mode, full = true, shm = t.img_ok && !o.no_shm}
	if !o.mode_set && enc.shm do enc.mode = .Kitty // closest to the original
	frame: Frame
	human := -1 if o.demo || o.bench != "" else 0
	paused, show_stats, wide := false, false, o.wide
	pic: Picture
	speed := o.speed
	speed_note := 0
	next := time.tick_now()
	stat_at := next
	drawn, dropped, bytes, late := 0, 0, 0, 0
	stats := ""
	stats_buf: [256]u8
	work: time.Duration
	bench_ms: [dynamic]f64
	bench_bytes := 0
	bench_end := 500

	for !t.quit && !stop_requested {
		step := time.Second / time.Duration(speed)
		if o.bench == "" {
			for {
				left := time.tick_diff(time.tick_now(), next)
				if left <= 0 do break
				term_wait(t, left)
				term_read(t)
				term_flush(t)
			}
			next = time.tick_add(next, step)
			if time.tick_diff(next, time.tick_now()) > 5 * step { next = time.tick_now(); late += 1 } // suspended
		}
		for r in t.pressed {
			switch r {
			case 'q': t.quit = true
			case 'p': paused = !paused
			case '-': speed = max(speed - 5, 40); speed_note = speed * 2
			case '=', '+': speed = min(speed + 5, 100); speed_note = speed * 2
			case 'r':
				enc.mode = Mode((int(enc.mode) + 1) % len(Mode))
				enc.full = true
				strings.write_string(&t.out, "\e_Ga=d,d=A,q=2\e\\\e[0;48;2;0;0;0m\e[2J")
			case 'c': human = -1 if human == 0 else 0
			case 'v': wide = !wide
			case 'f': show_stats = !show_stats; stats = ""
			case 'n': if g.phase == .Full_Time do game_init(g, g.rng, o.minutes)
			}
		}
		clear(&t.pressed)
		if speed_note > 0 {
			speed_note -= 1
			stats = "" if speed_note == 0 else fmt.bprintf(stats_buf[:], "Speed %d (the PAL Amiga is 50)", speed)
		}

		if !paused {
			g.teams[0].cpu = human != 0
			g.teams[1].cpu = true
			in_ := Input{stick(t), t.held[.Fire]}
			if g.tick & 1 == 1 { // Liverpool's turn is the coming (even) tick
				in_.fire |= t.tapped[.Fire]
				if in_.dir < 0 { // a flick shorter than one 40 ms turn still counts
					saved := t.held
					for k in Key do t.held[k] |= t.tapped[k]
					in_.dir = stick(t)
					t.held = saved
				}
				t.tapped = {}
			}
			game_step(g, {in_, {-1, false}})
		}

		if t.sent < len(t.out.buf) && !term_flush(t) { dropped += 1; continue } // terminal is behind
		if enc.mode == .Kitty && enc.shm && !picture_due(&enc) { dropped += 1; continue }
		start := time.tick_now()
		if term_size(t) { enc.full = true; strings.write_string(&t.out, "\e[0;48;2;0;0;0m\e[2J") }
		if now := place_picture(t, enc.mode, wide); now != pic {
			pic = now
			enc.full = true
			strings.write_string(&t.out, "\e[0;48;2;0;0;0m\e[2J")
		}
		frame_resize(&frame, pic.w, pic.h)
		draw_game(&frame, g, human)
		strings.write_string(&t.out, "\e[?2026h")
		if enc.mode == .Kitty do encode_kitty(&enc, &t.out, &frame, pic)
		else do encode_cells(&enc, &t.out, &frame, pic.cols, pic.rows, pic.top, pic.left)
		hud(&t.out, t, g, human, paused, stats)
		strings.write_string(&t.out, "\e[?2026l")
		if o.bench != "" do strings.write_string(&t.out, "\e[5n")
		size := len(t.out.buf)
		bytes += size
		drawn += 1
		work += time.tick_since(start)
		term_flush(t)

		if o.bench != "" { // wait until the terminal has consumed the frame
			for t.acks < drawn && time.tick_since(start) < 5 * time.Second {
				term_wait(t, 5 * time.Millisecond)
				term_flush(t)
				term_read(t)
			}
			append(&bench_ms, time.duration_milliseconds(time.tick_since(start)))
			bench_bytes += size
			if drawn >= bench_end do break
		} else if time.tick_since(stat_at) >= time.Second {
			if show_stats && speed_note == 0 do stats = fmt.bprintf(stats_buf[:], "%s %dx%d px   %d fps   %d dropped   %.0f kB/frame   %.2f ms/frame", enc.mode, pic.w, pic.h, drawn, dropped, f64(bytes) / 1024 / f64(max(drawn, 1)), time.duration_milliseconds(work) / f64(max(drawn, 1)))
			stat_at = time.tick_now()
			drawn, dropped, bytes, work = 0, 0, 0, 0
		}
		free_all(context.temp_allocator)
	}
	term_close(t)
	for i in enc.took + 1 ..= enc.seq do posix.shm_unlink(shm_name(i)) // any the terminal never took

	if o.bench != "" {
		slice.sort(bench_ms[:])
		n := len(bench_ms)
		sum := 0.0
		for v in bench_ms do sum += v
		line := fmt.tprintf("%v %dx%d px in %dx%d cells: %d frames, %.0f kB/frame, own work %.2f ms, round trip mean %.2f p50 %.2f p99 %.2f max %.2f ms => %.0f fps\n", enc.mode, frame.w, frame.h, t.cols, t.rows, n, f64(bench_bytes) / 1024 / f64(n), time.duration_milliseconds(work) / f64(n), sum / f64(n), bench_ms[n / 2], bench_ms[n * 99 / 100], bench_ms[n - 1], 1000 * f64(n) / sum)
		_ = os.write_entire_file(o.bench, transmute([]u8)line)
	}
}

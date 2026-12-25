package main

import "core:log"
import "core:math"
import "core:math/linalg"
import "core:strings"
import "core:testing"

HZ :: 50 // the original's steps per second

// Run with: odin test spikes/terminal -o:speed

near :: proc(t: ^testing.T, what: string, got, want, tol: f64, loc := #caller_location) {
	log.infof("%-44s %7.2f", what, got)
	testing.expectf(t, abs(got - want) <= tol, "%s: %.2f, expected %.2f +/- %.2f", what, got, want, tol, loc = loc)
}

// One Liverpool player on the ball in space, everyone else out of it.
alone :: proc(g: ^Game, at := [2]f32{300, 600}) {
	game_init(g, 5, 3)
	g.phase = .Play
	for &q, i in g.players { q.pos = {600, 140 + f32(i)}; q.dest = q.pos; q.state = .Down; q.timer = 100000 }
	g.players[8].pos, g.players[8].dest, g.players[8].facing = at, at, 0
	g.players[8].state, g.players[8].timer = .Normal, 0
	g.ball.pos, g.ball.dest = at - {0, 4}, at - {0, 4}
	g.owner, g.teams[0].controlled = 8, 8
	g.tick = 1
	for &t in g.teams do t.held = 0
}

steps :: proc(g: ^Game, n: int, input: Input) {
	for _ in 0 ..< n do game_step(g, {input, IDLE})
}

@(test)
original_speeds :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	alone(g)
	g.players[8].slot = 7 // fast
	g.owner, g.ball.pos, g.ball.dest = -1, {100, 200}, {100, 200}
	g.teams[0].switch_lock = 1000
	steps(g, 101, {0, false})
	near(t, "run, px/s", f64(600 - g.players[8].pos.y) / 2, 121.1, 3)

	b := Ball{dest = {0, -1000}, speed = 2208, vz = 1.25}
	step_ball_motion(&b)
	near(t, "kick on release, px/s", f64(-b.pos.y) * HZ, 214, 1)
	apex, flight := f32(0), 1
	for b.z > 0 { apex = max(apex, b.z); step_ball_motion(&b); flight += 1 }
	near(t, "kick apex, px", f64(apex), 11.1, 0.7)
	near(t, "kick flight, s", f64(flight) / HZ, 0.7, 0.04)
}

@(test)
tap_passes_and_hold_kicks :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	alone(g)
	steps(g, 4, {0, true}); steps(g, 2, IDLE)
	testing.expect_value(t, g.ball.kind, Kick_Kind.Pass)
	alone(g)
	steps(g, 10, {0, true})
	testing.expect_value(t, g.ball.kind, Kick_Kind.Kick)
	from := g.ball.pos
	for g.ball.kind != .None do steps(g, 1, {2, false})
	v := g.ball.dest - from
	near(t, "full aftertouch, degrees", math.to_degrees(math.atan2(f64(v.x), f64(-v.y))), 36, 4)

	// A press before the ball arrives plays it first time.
	alone(g)
	g.owner, g.ball.by, g.ball.by_team = -1, 9, 0
	g.ball.pos, g.ball.dest, g.ball.speed = {300, 580}, {300, 1580}, 1200
	steps(g, 4, {-1, true})
	steps(g, 10, IDLE)
	testing.expect(t, g.passes[0] == 1 && g.ball.by == 8)
}

// How often, of 200 chances, a United player next to the ball takes it.
taken :: proc(at: [2]f32, height: f32 = 0, loose := false, in_control := true) -> (n: int) {
	g := new(Game, context.temp_allocator)
	for m in 0 ..< 200 {
		alone(g)
		g.rng = u32(m * 977 + 5)
		g.players[13].state, g.players[13].pos = .Normal, g.ball.pos + at
		g.teams[1].controlled = 13 if in_control else 14
		g.ball.z = height
		if loose do g.owner, g.players[8].pos = -1, {100, 100}
		update_possession(g)
		n += 1 if g.owner == 13 else 0
	}
	return
}

@(test)
who_may_take_the_ball :: proc(t: ^testing.T) {
	testing.expect_value(t, taken({0, -3}, loose = true), 200)
	testing.expect_value(t, taken({0, -3}, loose = true, height = 9), 0) // over his feet
	testing.expect_value(t, taken({0, -3}, loose = true, in_control = false), 0)
	testing.expect_value(t, taken({0, 5}), 0) // through the back of the man on the ball
	near(t, "face to face, %", f64(taken({0, -3})) / 2, 28, 10)
}

@(test)
keeper_and_corner_shots :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	goals := 0
	for m in 0 ..< 400 {
		alone(g, {336 + f32(m % 41) - 20, 225})
		g.rng = u32(m * 977 + 5)
		g.players[11].state, g.players[11].pos = .Normal, keeper_home(g, &g.players[11])
		g.players[8].facing = 1 if m % 2 == 0 else 7
		do_kick(g, 8)
		for _ in 0 ..< 60 do if g.phase == .Play do steps(g, 1, IDLE)
		goals += 1 if g.phase == .Goal else 0
	}
	near(t, "corner shots from 18 yards that go in, %", f64(goals) / 4, 45, 12)
}

// United's 13 slides through the man on the ball.
foul :: proc(g: ^Game, y: f32) {
	alone(g, {300, y})
	g.players[13].pos = {300, y + 14}
	lunge(g, 13, .Slide, 0)
	for _ in 0 ..< 10 do if g.phase == .Play do steps(g, 1, IDLE)
}

@(test)
referee :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	foul(g, 500)
	testing.expect(t, g.phase == .Restart && g.restart == .Free_Kick, "a foul outside the box is a free kick")
	// The last man goes for good, whether by a red or a second yellow.
	g.players[13].booked, g.players[13].sent_off = true, false
	g.referee = 15
	for !g.players[13].sent_off {
		g.foul_by, g.foul_on = 13, 8; whistle(g)
		testing.expect(t, g.card != .Yellow, "a second yellow is a red")
	}
	for &p in g.players do p.timer = 0
	steps(g, 600, IDLE)
	testing.expect_value(t, g.players[13].state, State.Off)

	scored := 0
	for m in 0 ..< 200 {
		foul(g, 200)
		testing.expect(t, g.restart == .Penalty, "a foul in the box is a penalty")
		g.rng = u32(m * 977 + 5)
		for i in ([2]int{10, 11}) do g.players[i].state, g.players[i].timer, g.players[i].pos = .Normal, 0, g.players[i].dest
		for g.phase == .Restart && g.restart == .Penalty do steps(g, 1, {1, g.timer > 95})
		for _ in 0 ..< 100 do if g.phase == .Play do steps(g, 1, IDLE)
		scored += 1 if g.phase == .Goal else 0
	}
	near(t, "penalties at a corner scored, %", f64(scored) / 2, 72, 14)
}

// ------------------------------------------------- playing as a person would

Person :: struct {
	solo:            bool, // never passes or tackles
	dir, hold, rest: int,
	pressed_at:      int,
	presses, dead:   int,
	passes, reached: int,
	runs, robbed:    int,
	gained:          f32,
	goals, shots:    int,
}

// Aims about six times a second, and holds the button as long as a finger does.
person_input :: proc(g: ^Game, p: ^Person) -> Input {
	if p.hold > 0 { p.hold -= 1; return {p.dir, true} }
	p.rest = max(p.rest - 1, 0)
	if g.phase == .Restart {
		p.dir = -1
		if g.timer % 40 == 39 do p.hold = 5
		return IDLE
	}
	c, b := &g.players[g.teams[0].controlled], &g.ball
	goal := [2]f32{CX, goal_y(g, 0)}
	has := g.owner == g.teams[0].controlled
	if p.rest == 0 && c.state == .Normal && g.phase == .Play {
		if has && linalg.length(goal - b.pos) < 135 && abs(b.pos.x - CX) < 110 {
			open: f32 = 60 if g.players[11].pos.x < CX else -60
			p.dir, p.hold = dir_of(goal + {open, 0} - b.pos), 12
		} else if has && !p.solo {
			if k := open_man(g); k >= 0 do p.dir, p.hold = k, 4
		} else if theirs(g, 0) && !p.solo && dist2(c.pos, b.pos) < 35 * 35 {
			p.hold = 4
		}
		if p.hold > 0 {
			p.rest, p.pressed_at = 40, g.tick
			p.presses += 1
			return {p.dir, true}
		}
	}
	if g.tick % 8 == 0 {
		q := intercept(g, c)
		p.dir = weave(g, c.pos, goal) if has else dir_of(q - c.pos) if dist2(q, c.pos) > 9 else -1
	}
	return {p.dir, false}
}

open_man :: proc(g: ^Game) -> int {
	best, forward := -1, f32(-2)
	for k in 0 ..< 8 {
		to := pass_target(g, g.owner, k)
		if to < 0 || lane_blocked(g, 0, g.ball.pos, g.players[to].pos) do continue
		if s := DIRS[k].y * (-1 if g.teams[0].up else 1); s > forward { best, forward = k, s }
	}
	return best
}

weave :: proc(g: ^Game, from, goal: [2]f32) -> int {
	best, bs := 0, f32(-1e9)
	for d, k in DIRS {
		at := from + d * 30
		s := linalg.dot(d, linalg.normalize(goal - from)) * 40
		if at.x < X0 + 10 || at.x > X1 - 10 || at.y < Y0 + 5 || at.y > Y1 - 5 do s -= 200
		for o in g.players[12:22] do s -= max(0, 34 - linalg.length(o.pos - at)) * 1.5
		if s > bs { best, bs = k, s }
	}
	return best
}

play_matches :: proc(p: ^Person, matches: int) {
	g := new(Game, context.temp_allocator)
	for m in 0 ..< matches {
		game_init(g, u32(m * 7919 + 3), 3)
		g.teams[1].cpu = true
		running, passing, from := false, false, f32(0)
		for g.phase != .Full_Time {
			game_step(g, {person_input(g, p), IDLE})
			to_go := abs(g.ball.pos.y - goal_y(g, 0))
			// Did the button do anything within half a second?
			if g.tick == p.pressed_at + 30 && g.phase == .Play && g.event_age[0] > 30 do p.dead += 1
			if g.event_age[0] == 0 && g.event[0] == .Pass { p.passes += 1; passing = true }
			ours := g.owner >= 0 && !theirs(g, 0)
			if passing && g.owner >= 0 { p.reached += 1 if ours else 0; passing = false }
			if g.phase != .Play do passing = false
			if ours && !running { p.runs += 1; from = to_go }
			if running && !ours {
				p.gained += from - to_go
				p.robbed += 1 if g.phase == .Play && (theirs(g, 0) || g.ball.by_team == 1) else 0
			}
			running = ours
		}
		p.goals += g.teams[0].score
		p.shots += g.shots[0]
	}
}

@(test)
a_person_can_pass_and_tackle :: proc(t: ^testing.T) {
	p: Person
	play_matches(&p, 40)
	near(t, "presses that do nothing, %", 100 * f64(p.dead) / f64(p.presses), 0, 6)
	near(t, "passes reaching a team-mate, %", 100 * f64(p.reached) / f64(p.passes), 80, 15)
	near(t, "goals per match, passing", f64(p.goals) / 40, 6.5, 3)
}

@(test)
a_person_can_dribble_and_score :: proc(t: ^testing.T) {
	p := Person{solo = true}
	play_matches(&p, 60)
	near(t, "runs that end robbed, %", 100 * f64(p.robbed) / f64(p.runs), 40, 15)
	near(t, "ground gained per run, px", f64(p.gained) / f64(p.runs), 130, 40)
	near(t, "shots that go in, %", 100 * f64(p.goals) / f64(p.shots), 22, 12)
	near(t, "goals per match, alone", f64(p.goals) / 60, 6, 3)
}

@(test)
computer_matches_hold_together :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	frame: Frame
	frame_resize(&frame, AMIGA_W, AMIGA_H)
	defer delete(frame.px)
	goals, live := 0, 0
	for m in 0 ..< 60 {
		game_init(g, u32(m * 7919 + 17), 3)
		g.teams[0].cpu, g.teams[1].cpu = true, true
		n := 0
		for ; g.phase != .Full_Time && n < 60000; n += 1 {
			steps(g, 1, IDLE)
			live += 1 if g.phase == .Play else 0
			for p in g.players do testing.expect(t, p.state == .Off || p.pos.x >= 60 && p.pos.x <= 612, "a player left the world")
			if n % 500 == 0 do draw_game(&frame, g, 0) // must cope with whatever the match does
		}
		testing.expectf(t, g.phase == .Full_Time, "match %d stuck in %v %v", m, g.phase, g.restart)
		goals += g.teams[0].score + g.teams[1].score
	}
	near(t, "live time of a match, s", f64(live) / 60 / HZ, 176.4, 1)
	near(t, "goals per computer match", f64(goals) / 60, 4, 2)
}

// ------------------------------------------------------------------ terminal

@(test)
keys_and_replies :: proc(t: ^testing.T) {
	k := new(Term, context.temp_allocator)
	k.pressed.allocator = context.temp_allocator
	feed :: proc(k: ^Term, s: string) -> int { return parse_input(k, transmute([]u8)s) }
	feed(k, "\e[119;1:1u\e[100u") // w and d go down
	testing.expect_value(t, stick(k.held), 1)
	feed(k, "\e[119;1:3u") // w comes up
	testing.expect_value(t, stick(k.held), 2)
	feed(k, "\e[O") // focus lost: no key-ups will come
	testing.expect_value(t, stick(k.held), -1)
	feed(k, "\e[32u\e[32;1:3u\e[112u") // a quick space, then p
	testing.expect(t, k.tapped[.Fire] && !k.held[.Fire] && k.pressed[0] == 'p')
	testing.expect_value(t, feed(k, "\e[?1u\e_Gi=99;O"), 5) // half a reply waits for the rest
	feed(k, "\e_Gi=99;OK\e\\\e[?62c")
	testing.expect(t, k.kbd_ok && k.img_ok && k.da_seen)
}

@(test)
pixels_to_cells :: proc(t: ^testing.T) {
	testing.expect_value(t, pack_cell({.Red, .Grass, .Grass, .Red}), Cell{0b1001, .Red, .Grass})
	// A third colour goes to the nearer of the two kept.
	testing.expect_value(t, pack_cell({.White, .White, .Black, .Black, .Net}), Cell{0b10011, .White, .Black})

	sent :: proc(e: ^Encoder, f: ^Frame, p: Picture) -> string {
		b := strings.builder_make(context.temp_allocator)
		if e.mode == .Kitty do encode_kitty(e, &b, f, p)
		else do encode_cells(e, &b, f, p)
		return strings.to_string(b)
	}
	f := Frame{w = 2, h = 2, px = {.Red, .Red, .Red, .Red}}
	e := Encoder{mode = .Half}
	defer delete(e.prev)
	at := Picture{cols = 2, rows = 1, top = 5, left = 7, scale = 1}
	testing.expect_value(t, sent(&e, &f, at), "\e[5;7H\e[48;2;221;0;0m  ")
	testing.expect_value(t, sent(&e, &f, at), "") // nothing changed, nothing sent
	f.px[1] = .Black
	testing.expect_value(t, sent(&e, &f, at), "\e[5;8H\e[48;2;0;0;0m\e[38;2;221;0;0m▄")

	k := Encoder{mode = .Kitty}
	defer delete(k.rgb)
	testing.expect_value(t, sent(&k, &f, at), "\e[5;7H\e_Ga=T,q=2,f=24,i=1,p=1,C=1,s=2,v=2,c=2,r=1,m=0;3QAAAAAA3QAA3QAA\e\\")
	big: Frame
	frame_resize(&big, 64, 64) // too long for one piece
	defer delete(big.px)
	testing.expect_value(t, strings.count(sent(&k, &big, at), "m=1;"), 3)

	out: [16]u8
	enlarge(out[:], &Frame{w = 1, h = 1, px = {.Red}}, 2)
	testing.expect_value(t, out, [16]u8{221, 0, 0, 255, 221, 0, 0, 255, 221, 0, 0, 255, 221, 0, 0, 255})
}

@(test)
pictures_fit_the_window :: proc(t: ^testing.T) {
	for size in ([5][4]int{{80, 24, 0, 0}, {120, 40, 10, 20}, {213, 60, 9, 20}, {400, 120, 5, 10}, {60, 90, 8, 16}}) {
		k := Term{cols = size[0], rows = size[1], cw = size[2], ch = size[3]}
		for mode in Mode do for wide in ([2]bool{false, true}) {
			p := place_picture(&k, mode, wide)
			testing.expectf(t, p.top >= 2 && p.top + p.rows <= k.rows && p.left >= 1 && p.left + p.cols <= k.cols + 1, "%v %v %v", size, mode, p)
			testing.expect(t, p.w > 0 && p.h > 0 && (wide || p.w <= AMIGA_W && p.h <= AMIGA_H))
			across, down := k.cols - p.cols - 2 * (p.left - 1), k.rows - 2 - p.rows - 2 * (p.top - 2)
			testing.expect(t, across / 2 == 0 && down / 2 == 0, "in the middle")
		}
	}
}

@(test)
words_on_the_screen :: proc(t: ^testing.T) {
	g := new(Game, context.temp_allocator)
	game_init(g, 1, 3)
	testing.expect_value(t, headline(g), "Kick-off")
	testing.expect_value(t, whats_on(g, 0), "9 Isak")
	testing.expect_value(t, whats_on(g, -1), "Computer v computer")
	note(g, 0, .Pass, 8)
	testing.expect_value(t, strings.trim_space(whats_on(g, 0)), "9 Isak           pass to Wirtz")
	g.card, g.card_for, g.restart = .Red, 13, .Penalty
	testing.expect_value(t, headline(g), "PENALTY   RED card: Yoro")
	g.phase, g.scorer, g.scored_by = .Goal, 13, 0
	testing.expect_value(t, headline(g), "GOAL!  Yoro (o.g.)")
	b := strings.builder_make(context.temp_allocator)
	hud(&b, &Term{rows = 30}, g, 0, true, "61 fps")
	s := strings.to_string(b)
	for part in ([4]string{"LIVERPOOL", "PAUSED", "\e[30;1H", "61 fps"}) do testing.expect(t, strings.contains(s, part), part)
	testing.expect(t, !strings.contains(s, "GOAL"))
}

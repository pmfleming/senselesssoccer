package main

import "core:fmt"
import "core:math"
import "core:time"

// Headless checks: does it run at the original's speeds, and does a match hold together?

check :: proc(ok: ^bool, name: string, got, want, tol: f64) {
	pass := abs(got - want) <= tol
	if !pass do ok^ = false
	fmt.printfln("%s %-46s %8.2f  expected %.2f +/- %.2f", "ok  " if pass else "FAIL", name, got, want, tol)
}

selftest :: proc() -> bool {
	ok := true
	g := new(Game)
	NONE := [2]Input{{-1, false}, {-1, false}}

	// Fastest outfielder over the length of the pitch: about 5.3 s.
	p := Player{team = 0, slot = 7, pos = {CX, Y1}, dest = {CX, Y0}}
	frames := 0
	for p.pos.y > Y0 { p.pos.y -= RUN_SPEED[7] / TURN; frames += 1 }
	check(&ok, "top-speed run, full pitch length (s)", f64(frames) / HZ, 5.3, 0.05)

	// The same through the real movement code, driven by the stick.
	game_init(g, 1, 3)
	g.phase = .Play
	g.ball.pos, g.ball.dest = {100, 700}, {100, 700}
	for &q in g.players do q.pos = {600, 140}
	g.teams[0].controlled, g.teams[0].switch_lock = 7, 100000
	g.players[7].pos = {300, 700}
	start := g.players[7].pos
	for _ in 0 ..< 101 do game_step(g, {{0, false}, {-1, false}})
	check(&ok, "stick up for 2 s, top skill (px/s)", f64(start.y - g.players[7].pos.y) / 2, 121.1, 3)

	// Straight kick: 2208 units is 214 px/s on release.
	b := Ball{pos = {0, 0}, dest = {0, -1000}, speed = 2208, vz = 1.25}
	apex: f32
	step_ball_motion(&b)
	check(&ok, "kick speed on release (px/s)", f64(-b.pos.y) * HZ, 214, 1)
	flight := 1
	for b.z > 0 { apex = max(apex, b.z); step_ball_motion(&b); flight += 1 }
	check(&ok, "kick apex (px)", f64(apex), 11.1, 0.7)
	check(&ok, "kick flight (s)", f64(flight) / HZ, 0.7, 0.04)

	// Tap passes, hold kicks, full early aftertouch bends about 36 degrees.
	for hold in ([2]int{2, 5}) {
		setup(g)
		for _ in 0 ..< hold * 2 do game_step(g, {{0, true}, {-1, false}})
		for _ in 0 ..< 3 do if g.ball.kind == .None && g.owner >= 0 do game_step(g, NONE)
		check(&ok, "tap gives a pass" if hold == 2 else "hold gives a kick", f64(int(g.ball.kind)), 2 if hold == 2 else 1, 0)
	}
	b0 := g.ball.pos
	for g.ball.kind != .None do game_step(g, {{2, false}, {-1, false}})
	v := g.ball.dest - b0
	check(&ok, "full aftertouch bend (degrees)", math.to_degrees(math.atan2(f64(v.x), f64(-v.y))), 36, 4)

	// Tackles from behind: a free kick outside the box, a penalty inside it.
	for y in ([2]f32{500, 200}) {
		setup(g)
		slide_from_behind(g, y)
		for _ in 0 ..< 10 do if g.phase == .Play do game_step(g, NONE)
		penalty := y == 200
		check(&ok, "foul in the box is a penalty" if penalty else "foul outside is a free kick", f64(int(g.restart)) if g.phase == .Restart else -1, f64(int(Restart.Penalty if penalty else Restart.Free_Kick)), 0)
	}
	saved, scored, taken := 0, 0, 0
	for m in 0 ..< 300 { // hold the button towards a corner
		setup(g)
		g.rng = u32(m * 977 + 5)
		for &q in g.players do if q.slot == 0 { q.state = .Normal; q.timer = 0; q.pos = keeper_home(g, &q) }
		g.players[10].state, g.players[10].timer, g.players[10].pos = .Normal, 0, {340, 260}
		slide_from_behind(g, 200)
		for _ in 0 ..< 400 {
			if g.phase == .Goal { scored += 1; break }
			if g.phase == .Restart && g.restart != .Penalty { saved += 1; break }
			spot := g.phase == .Restart
			game_step(g, {{1 if spot else -1, spot && g.timer > 95}, {-1, false}})
		}
		taken += 1
	}
	check(&ok, "penalties scored, aimed at a corner (%)", 100 * f64(scored) / f64(taken), 75, 13)
	setup(g)
	g.players[13].booked, g.referee = true, 15
	for _ in 0 ..< 60 {
		if g.players[13].sent_off do break
		slide_from_behind(g, 500)
		for _ in 0 ..< 10 do if g.phase == .Play do game_step(g, NONE)
		g.phase = .Play
	}
	send_off(g)
	check(&ok, "second yellow is a red, and he goes", f64(int(g.players[13].state)), f64(int(State.Off)), 0)

	// Whole matches, computer v computer.
	N :: 60
	goals, live, shots, passes, fouls, off: int
	wins: [3]int
	mean: [2][11][2]f32
	samples := 0
	scores: [dynamic]string
	t0 := time.tick_now()
	ticks := 0
	for m in 0 ..< N {
		game_init(g, u32(m * 7919 + 17), 3)
		g.teams[0].cpu, g.teams[1].cpu = true, true
		n := 0
		for g.phase != .Full_Time && n < 60 * HZ * 20 {
			game_step(g, NONE)
			n += 1
			if g.phase == .Play {
				live += 1
				if n % 25 == 0 {
					samples += 1
					for &q in g.players {
						s := to_team(g, q.team, q.pos)
						if q.state == .Off do continue
						mean[q.team][q.slot] += s
						if math.is_nan(q.pos.x) || q.pos.x < 40 || q.pos.x > 632 { ok = false; fmt.println("FAIL player out of world", q.pos) }
					}
				}
			}
		}
		ticks += n
		if g.phase != .Full_Time { ok = false; fmt.println("FAIL match", m, "stuck in", g.phase, g.restart) }
		a, z := g.teams[0].score, g.teams[1].score
		goals += a + z
		fouls += g.fouls[0] + g.fouls[1]
		for &q in g.players do off += 1 if q.sent_off else 0
		shots += g.shots[0] + g.shots[1]; passes += g.passes[0] + g.passes[1]
		wins[0 if a > z else 1 if a == z else 2] += 1
		if m < 12 do append(&scores, fmt.aprintf("%d-%d", a, z))
	}
	el := time.duration_seconds(time.tick_since(t0))
	check(&ok, "3-minute match, live time (s)", f64(live) / N / HZ, 176.4, 1)
	check(&ok, "goals per match (sanity range)", f64(goals) / N, 4, 3)
	fmt.printfln("     %.1f shots, %.0f passes per match; whole match %.0f s real time with stoppages", f64(shots) / N, f64(passes) / N, f64(ticks) / N / HZ)
	fmt.printfln("     %.2f fouls and %.2f sendings-off per match", f64(fouls) / N, f64(off) / N)
	fmt.printfln("     Liverpool won %d, drawn %d, Man Utd won %d; first scores %v", wins[0], wins[1], wins[2], scores[:])
	fmt.printfln("     simulation cost %.1f us per 50 Hz step", el / f64(ticks) * 1e6)
	fmt.println("     mean positions in open play (u across, v up the pitch):")
	for team in 0 ..< 2 do for slot in 0 ..< 11 {
		s := mean[team][slot] / f32(samples)
		fmt.printfln("MEAN %s %-13s %6.2f %5.2f", TEAMS[team].short, TEAMS[team].players[slot].name, s.x, s.y)
	}
	return ok
}

// One Liverpool player on the ball in space, everyone else far away.
setup :: proc(g: ^Game) {
	game_init(g, 5, 3)
	g.phase = .Play
	for &q, i in g.players { q.pos = {600, 140 + f32(i)}; q.dest = q.pos; q.state = .Down; q.timer = 100000 }
	g.players[8].pos, g.players[8].dest, g.players[8].facing = {300, 600}, {300, 600}, 0
	g.players[8].state, g.players[8].timer = .Normal, 0
	g.ball.pos, g.ball.dest = {300, 598}, {300, 598}
	g.owner, g.teams[0].controlled = 8, 8
	g.tick = 1
	for &t in g.teams do t.held = 0 // fire has been released since kick-off
}

// United's number 13 of the array slides through the man on the ball.
slide_from_behind :: proc(g: ^Game, y: f32) {
	o, p := &g.players[8], &g.players[13]
	o.pos, o.dest, o.facing, o.state, o.timer, o.lock = {300, y}, {300, y}, 0, .Normal, 0, 0
	g.ball.pos, g.ball.dest, g.ball.z, g.ball.speed = {300, y - 5}, {300, y - 5}, 0, 0
	g.owner, g.teams[0].controlled = 8, 8
	p.pos, p.state = {300, y + 14}, .Normal
	lunge(g, 13, .Slide, 0)
}

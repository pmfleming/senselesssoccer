package main

import "core:math"
import "core:math/linalg"

// The computer is a virtual joystick: it uses the same passes, kicks, tackles
// and aftertouch as a person [S].

IDLE :: Input{-1, false}

// It needs a moment, as a person does, to read the other side's kick.
REACTION :: 18

reading :: proc(g: ^Game, team: int) -> bool {
	return g.teams[team].cpu && g.owner < 0 && g.ball.by_team != team && g.tick - g.kicked < REACTION
}

ai_input :: proc(g: ^Game, team: int) -> Input {
	t := &g.teams[team]
	b := &g.ball
	goal := [2]f32{CX, goal_y(g, team)}
	if g.phase == .Restart do return ai_restart(g, t, goal) if g.players[g.taker].team == team else IDLE
	if g.phase != .Play do return IDLE
	if b.kind != .None && b.by_team == team do return {(b.kick_dir + 2 * t.ai_spin + 8) % 8, false} if t.ai_spin != 0 else IDLE
	if g.owner != t.controlled do return ai_chase(g, t, team)
	if t.held > 0 do return {t.ai_aim, t.ai_timer > 0} // holding for a shot, or releasing a pass
	if dir, ok := ai_shoot(g, t, goal); ok do return {dir, true}
	if dir, ok := ai_pass(g, t, team, goal); ok do return {dir, true}
	return {ai_dribble(g, t, team, goal), false}
}

ai_restart :: proc(g: ^Game, t: ^Team, goal: [2]f32) -> Input {
	if g.timer < 100 + (g.tick * 7) % 40 do return IDLE
	if t.held > 0 do return {-1, t.ai_timer > 0} // finish the tap, or hold for a kick
	to_goal := goal - g.ball.pos
	t.ai_spin, t.ai_timer = 0, 0
	if g.restart == .Penalty {
		t.ai_timer = 1
		return {(dir_of({0, to_goal.y}) + rnd(g, 3) + 7) % 8, true}
	}
	if g.restart == .Free_Kick && linalg.length2(to_goal) < 170 * 170 {
		if aim, spin, ok := pick_shot(g, g.taker, dir_of(to_goal), goal.y); ok {
			t.ai_timer, t.ai_spin = 1, spin
			return {aim, true}
		}
	}
	dir := restart_dir(g, linalg.normalize(to_goal))
	if g.restart == .Corner || g.restart == .Goal_Kick && rnd(g, 3) == 0 do t.ai_spin, t.ai_timer = 1, 1
	return {dir, true}
}

// Towards a team-mate if there is one, and rather forwards.
restart_dir :: proc(g: ^Game, forward: [2]f32) -> int {
	best, bs := -1, f32(-1e9)
	for d, k in DIRS do if legal_restart_dir(g, k) {
		s := f32(rnd(g, 60)) + (100 if pass_target(g, g.taker, k) >= 0 else 0) + linalg.dot(d, forward) * 40
		if s > bs { best, bs = k, s }
	}
	return best
}

// Without the ball: run to meet it, and now and then go in.
ai_chase :: proc(g: ^Game, t: ^Team, team: int) -> Input {
	if reading(g, team) do return {t.ai_dir, false} // carries on as he was
	c, b := &g.players[t.controlled], &g.ball
	q := intercept(g, c)
	if dist2(q, c.pos) < 2 do return IDLE
	dir := dir_of(q - c.pos)
	d := dist2(c.pos, b.pos)
	t.ai_dir = dir
	if b.z > 8 && b.z < 18 && d < 500 && rnd(g, 6) == 0 do return {dir, true}
	if !theirs(g, team) || d >= 200 || t.held != 0 do return {dir, false}
	// Slides in only from close by, at a man turned away [S], or rashly from behind.
	turn := (g.players[g.owner].facing - dir + 8) % 8
	return {dir, turn >= 2 && turn <= 6 && rnd(g, 12) == 0 || rnd(g, 250) == 0}
}

ai_shoot :: proc(g: ^Game, t: ^Team, goal: [2]f32) -> (dir: int, ok: bool) {
	d := dist2(goal, g.ball.pos)
	if d >= 28800 || d >= 12800 && rnd(g, 3) != 0 do return // [S]
	t.ai_aim, t.ai_spin = pick_shot(g, t.controlled, dir_of(goal - g.ball.pos), goal.y) or_return
	t.ai_timer = 10
	// Poorer finishers misjudge the bend more often.
	if rnd(g, 16) < 7 - data(&g.players[t.controlled]).skills.finishing do t.ai_spin = rnd(g, 3) - 1
	return t.ai_aim, true
}

// Look ahead through the real ball physics: which direction and bend ends
// inside the posts, furthest from the keeper?
pick_shot :: proc(g: ^Game, by, toward: int, line: f32) -> (dir, spin: int, ok: bool) {
	keeper := g.players[(1 - g.players[by].team) * 11].pos.x
	best: f32 = -1
	for k in -1 ..= 1 do for s in -1 ..= 1 {
		q := (toward + k + 8) % 8
		x := try_shot(g, by, q, s, line) or_continue
		if gap := abs(x - keeper); gap > best do best, dir, spin, ok = gap, q, s, true
	}
	return
}

// Where a shot would cross the goal line, if it would go in.
try_shot :: proc(g: ^Game, by, dir, spin: int, line: f32) -> (x: f32, ok: bool) {
	b := g.ball
	b.pos += DIRS[g.players[by].facing] * 18 // he runs on until the kick threshold
	b.dest = kick_dest(g, g.players[by].team, b.pos, dir)
	b.speed, b.z, b.vz = 2208, 0, 1.25
	b.kind, b.after, b.kick_dir, b.spin = .Kick, 0, dir, 0
	for i in 0 ..< 90 {
		if i & 1 == 1 do aftertouch(&b, (dir + 2 * spin + 8) % 8 if spin != 0 else -1)
		was := b.pos.y
		step_ball_motion(&b)
		if (was - line) * (b.pos.y - line) <= 0 do return b.pos.x, b.pos.x > GOAL_L - 5 && b.pos.x < GOAL_R + 5 && b.z < BAR_Z + 2
	}
	return
}

// Distance (squared) from the nearest outfielder of a team.
nearest :: proc(g: ^Game, team: int, at: [2]f32) -> f32 {
	d := f32(1e9)
	for p in g.players[team * 11 + 1:][:10] do d = min(d, dist2(p.pos, at))
	return d
}

ai_pass :: proc(g: ^Game, t: ^Team, team: int, goal: [2]f32) -> (dir: int, ok: bool) {
	pressure := nearest(g, 1 - team, g.players[t.controlled].pos)
	want := pressure < 800 && rnd(g, 5) == 0 || pressure < 5000 && rnd(g, 22) == 0 || rnd(g, 90) == 0
	if !want do return
	bs: f32
	for k in 0 ..< 8 {
		to := pass_target(g, t.controlled, k)
		if to < 0 do continue
		q := g.players[to].pos
		gain := math.sqrt(dist2(goal, g.ball.pos)) - math.sqrt(dist2(goal, q))
		s := 60 + gain * 0.7 + min(math.sqrt(nearest(g, 1 - team, q)), 90) * 0.7
		if s > bs { dir, bs, ok = k, s, true }
	}
	if ok do t.ai_timer, t.ai_spin, t.ai_aim = 0, 0, dir
	return
}

// Chooses a lane every few updates: goalwards, away from opponents.
ai_dribble :: proc(g: ^Game, t: ^Team, team: int, goal: [2]f32) -> int {
	if t.ai_timer <= 0 {
		v := goal - g.ball.pos
		bs := f32(-1e9)
		for k in -2 ..= 2 {
			q := (dir_of(v) + k + 8) % 8
			at := g.players[t.controlled].pos + DIRS[q] * 40
			s := linalg.dot(DIRS[q], linalg.normalize(v)) * 60 + f32(rnd(g, 14))
			if at.x < X0 + 12 || at.x > X1 - 12 || at.y < Y0 + 6 || at.y > Y1 - 6 do s -= 200
			for p in g.players[(1 - team) * 11:][:11] do s -= max(0, 45 - math.sqrt(dist2(p.pos, at)))
			if s > bs { t.ai_dir, bs = q, s }
		}
		t.ai_timer = 5 + rnd(g, 6)
	}
	t.ai_timer -= 1
	return t.ai_dir
}

package main

import "core:math"
import "core:math/linalg"

// The ball: flight, kicks, passes, aftertouch, and leaving the field.

step_ball_motion :: proc(b: ^Ball) {
	d := b.dest - b.pos
	l := math.sqrt(d.x * d.x + d.y * d.y)
	if l > 0.01 do b.pos += d / l * (b.speed / TURN)
	b.speed = max(0, b.speed - (AIR_FRICTION if b.z > 0 else GROUND_FRICTION))
	if b.z > 0 || b.vz != 0 {
		b.vz -= GRAVITY
		b.z += b.vz
		if b.z <= 0 { // normal pitch: 25% speed loss, damping 96/256 [S]
			b.z = 0
			b.speed -= b.speed * 64 / 256
			b.vz = -b.vz * (1 - 96.0 / 256)
			if b.vz <= 0.625 do b.vz = 0
		}
	}
}

launch :: proc(g: ^Game, by: int, dest: [2]f32, speed, vz: f32, kind: Kick_Kind, dir: int) {
	b := &g.ball
	p := &g.players[by]
	b.dest, b.speed, b.vz = dest, speed, vz
	b.kind, b.after, b.kick_dir, b.spin = kind, 0, dir, 0
	b.by, b.by_team = by, p.team
	// Whoever is already in contact cannot smother the kick in the same
	// instant: the ball gets clear of the crowd first.
	for &q in g.players do if q.slot > 0 && dist2(q.pos, b.pos) < 14 * 14 do q.lock = max(q.lock, 6)
	p.lock = 16
	g.owner = -1
	g.kicked = g.tick
	g.poss = p.team
	if g.phase == .Restart {
		g.phase = .Play
		g.penalty = g.restart == .Penalty
		send_off(g)
	}
}

// Where a kick goes. Eight directions rarely point at the goal, so near it a
// shot is turned to the nearest part of the mouth: from in front, straight up
// is at the goal and a diagonal is that corner. A square ball stays a cross.
kick_dest :: proc(g: ^Game, team: int, from: [2]f32, dir: int) -> [2]f32 {
	d := DIRS[dir]
	line := goal_y(g, team)
	if abs(line - from.y) < 220 {
		x := clamp(from.x + d.x * abs(line - from.y) / max(abs(d.y), 0.01), GOAL_L + 7, GOAL_R - 7)
		v := linalg.normalize([2]f32{x, line} - from)
		if linalg.dot(v, d) > (0.9239 if dir % 4 == 2 else 0.76) do d = v
	}
	return from + d * 1000
}

do_kick :: proc(g: ^Game, by: int) {
	p := &g.players[by]
	sk := data(p).skills
	speed: f32 = 2208 // [S]
	note(g, p.team, .Kick, by)
	at := to_team(g, p.team, p.pos)
	fwd := DIRS[p.facing].y * (-1 if g.teams[p.team].up else 1)
	if at.y > 0.66 && fwd > 0 { // attacking third, facing goal [S]
		central := g.ball.pos.x > 240 && g.ball.pos.x <= 431 && at.y > 0.88
		speed += FINISH_BONUS[sk.finishing] if central else SHOT_BONUS[sk.shooting]
		g.shots[p.team] += 1
		note(g, p.team, .Shot, by)
	}
	g.teams[p.team].receiver = -1
	launch(g, by, kick_dest(g, p.team, g.ball.pos, p.facing), speed, 1.25, .Kick, p.facing)
}

pass_target :: proc(g: ^Game, by, dir: int) -> int { // nearest within 22.5 degrees [S]
	best, bd := -1, f32(1e9)
	p := &g.players[by]
	for i in p.team * 11 + 1 ..< p.team * 11 + 11 {
		q := &g.players[i]
		if i == by || q.state != .Normal do continue
		v := q.pos - g.ball.pos
		d := v.x * v.x + v.y * v.y
		if d < 400 do continue
		if linalg.dot(v, DIRS[dir]) / math.sqrt(d) < 0.9239 do continue
		if lane_blocked(g, p.team, g.ball.pos, q.pos) do d *= 4 // quiet help: prefer an open man
		if d < bd { best, bd = i, d }
	}
	return best
}

lane_blocked :: proc(g: ^Game, team: int, from, to: [2]f32) -> bool {
	v := to - from
	l := math.sqrt(v.x * v.x + v.y * v.y)
	if l < 1 do return false
	u := v / l
	for i in (1 - team) * 11 + 1 ..< (1 - team) * 11 + 11 {
		w := g.players[i].pos - from
		along := linalg.dot(w, u)
		if along > 6 && along < l - 4 && abs(linalg.cross(u, w)) < 10 do return true
	}
	return false
}

// Speed for a pass to a man this far away (squared) [S].
PASS_SPEED := [8][2]f32{{2500, 1536}, {10000, 1664}, {22500, 1792}, {40000, 1877}, {62500, 1962}, {90000, 2048}, {122500, 2133}, {1e9, 2218}}

do_pass :: proc(g: ^Game, by: int) {
	p := &g.players[by]
	passing := data(p).skills.passing
	to := pass_target(g, by, p.facing)
	g.teams[p.team].receiver = to
	g.passes[p.team] += 1
	note(g, p.team, .Pass if to >= 0 else .Free_Pass, to if to >= 0 else by)
	if to < 0 {
		launch(g, by, g.ball.pos + DIRS[p.facing] * 1000, 1792, 0, .Pass, p.facing) // [S]
		return
	}
	v := g.players[to].pos - g.ball.pos
	d := linalg.dot(v, v)
	band := 0
	for d >= PASS_SPEED[band][0] do band += 1
	if g.teams[p.team].cpu { // computer passes can be botched [S], as an angle here
		botch := [8]int{6, 4, 3, 2, 1, 0, 0, 0}
		if rnd(g, 16) < botch[passing] do v += {v.y, -v.x} * (0.3 if rnd(g, 2) == 0 else -0.3)
	}
	launch(g, by, g.ball.pos + v / math.sqrt(d) * 1000, PASS_SPEED[band][1] + PASS_BONUS[passing], 0, .Pass, p.facing)
}

// Ten updates after a kick the stick moves the ball's destination [S].
aftertouch :: proc(b: ^Ball, dir: int) {
	if b.kind == .None do return
	held := dir >= 0
	off := (dir - b.kick_dir + 12) % 8 - 4 if held else 0 // eighths of a turn from the kick
	if b.spin == 0 && off != -4 do b.spin = math.sign(off)
	if b.spin != 0 {
		side := DIRS[(b.kick_dir + 2) % 8] * f32(b.spin)
		b.dest += side * SPIN_STEP[b.after] * (32 if b.kind == .Kick else 16)
	}
	forward := held && abs(off) <= 1
	if b.after == 4 && !forward {
		if b.kind == .Kick do settle_kick(b, abs(off) >= 3)
		else if held do b.speed *= 1.125
	}
	b.after += 1
	if b.after >= 10 do b.kind = .None
}

// The original lifts a kick unless the stick is held forward, which sends a
// shot from the edge of the box over the bar; here only pulling back does.
settle_kick :: proc(b: ^Ball, back: bool) {
	b.speed = (2688 if back else 2560) * KICK_SCALE[b.kick_dir % 4]
	if back do b.vz = 2.0
}

KICK_SCALE := [4]f32{0.75, 0.875, 1, 0.875} // along, slanting, across

update_ball :: proc(g: ^Game) {
	b := &g.ball
	if g.phase == .Restart {
		b.speed, b.vz = 0, 0
		if g.restart != .Keeper do b.z = 0
		return
	}
	was := b.pos.y
	step_ball_motion(b)
	if g.phase == .Goal do rest_in_net(b)
	if g.phase != .Play do return
	switch {
	case b.pos.y < Y0: cross_goal_line(g, was, Y0)
	case b.pos.y > Y1: cross_goal_line(g, was, Y1)
	case b.pos.x < X0 || b.pos.x > X1:
		begin_restart(g, .Throw_In, 1 - b.by_team, {clamp(b.pos.x, X0, X1), clamp(b.pos.y, Y0 + 6, Y1 - 6)})
	}
}

rest_in_net :: proc(b: ^Ball) {
	top := b.pos.y < CY
	b.pos.x = clamp(b.pos.x, GOAL_L + 2, GOAL_R - 2)
	b.pos.y = clamp(b.pos.y, 120, 127) if top else clamp(b.pos.y, 771, 782)
	b.z = min(b.z, b.pos.y - 118 if top else 13) // stays under the net as seen from above
	if b.pos.y == 120 || b.pos.y == 782 do b.speed *= 0.5
}

// Goal, woodwork, corner or goal kick.
cross_goal_line :: proc(g: ^Game, was, line: f32) {
	b := &g.ball
	attacking := 0 if goal_y(g, 0) == line else 1
	if b.pos.x > GOAL_L && b.pos.x < GOAL_R && b.z < BAR_Z {
		g.teams[attacking].score += 1
		g.scorer, g.scored_by = b.by, attacking
		g.phase, g.timer, g.owner = .Goal, 150, -1
		b.kind = .None
		return
	}
	if b.pos.x >= POST_L && b.pos.x <= POST_R && b.z <= 19 && (was - line) * (b.pos.y - line) <= 0 {
		// Post or bar: bounce back, lose 25% [S].
		b.pos.y = 2 * line - b.pos.y
		if (b.dest.y - line) * (CY - line) < 0 do b.dest.y = 2 * b.pos.y - b.dest.y
		b.dest.x += f32(rnd(g, 32) * 16 - 256)
		b.speed *= 0.75
		b.kind = .None
		return
	}
	left, top := b.pos.x < CX, line == Y0
	if b.by_team == attacking do begin_restart(g, .Goal_Kick, 1 - attacking, {276 if left else 396, 154 if top else 744})
	else do begin_restart(g, .Corner, attacking, {86 if left else 585, 134 if top else 764})
}

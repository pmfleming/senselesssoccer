package main

import "core:math"
import "core:math/linalg"

// Match simulation. No terminal or drawing code in here.
//
// Fixed 50 Hz step in original Amiga pixels. Numbers marked [S] are the
// published SWOS 96/97 Amiga constants collected in research/; the code is an
// original implementation. Each team thinks on alternate frames (25 Hz) [S].

HZ :: 50
TURN :: 516.0 // speed units per pixel per frame [S]

// Pitch geometry [S]
X0, X1 :: 81.0, 590.0
Y0, Y1 :: 129.0, 769.0
CX, CY :: 336.0, 449.0
WORLD_W, WORLD_H :: 672, 880
GOAL_L, GOAL_R :: 302.0, 366.0
POST_L, POST_R :: 296.0, 372.0
BAR_Z :: 15.0

RUN_SPEED := [8]f32{928, 974, 1020, 1066, 1112, 1158, 1204, 1250} // [S]
RUN_STOPPED := [8]f32{1136, 1152, 1168, 1184, 1200, 1216, 1232, 1248} // [S]
CONTROL_PUSH := [8]f32{130, 116, 102, 88, 74, 60, 46, 32} // [S]
SHOT_BONUS := [8]f32{-384, -270, -162, -54, 54, 162, 270, 384} // [S]
FINISH_BONUS := [8]f32{-288, -160, -32, 96, 224, 352, 480, 608} // [S]
PASS_BONUS := [8]f32{0, 48, 96, 144, 192, 256, 320, 384} // [S]
SPIN_STEP := [10]f32{5, 4, 3, 2, 2, 2, 2, 1, 1, 1} // [S]
KEEPER_DIVE := [8]f32{3, 3.5, 4, 4.5, 5, 5.5, 6, 6.5} // [S] px per frame

GRAVITY :: 4608.0 / 65536.0 // [S]
GROUND_FRICTION :: 16.0 // [S]
AIR_FRICTION :: 10.0 // [S]

D7 :: 0.70710678
DIRS := [8][2]f32{{0, -1}, {D7, -D7}, {1, 0}, {D7, D7}, {0, 1}, {-D7, D7}, {-1, 0}, {-D7, -D7}}

State :: enum { Normal, Slide, Down, Header, Dive, Off }

Player :: struct {
	team, slot: int, // slot 0 is the keeper
	pos, dest:  [2]f32,
	z:          f32,
	facing:     int,
	speed:      f32,
	state:      State,
	timer:      int,
	lock:       int, // frames before this player may touch the ball again
	moving:     bool,
	vel:        [2]f32, // dive
	won:        bool,
	booked, sent_off: bool,
}

Kick_Kind :: enum { None, Kick, Pass }

Ball :: struct {
	pos, dest: [2]f32,
	z, vz:     f32,
	speed:     f32,
	kind:      Kick_Kind, // aftertouch still available
	after:     int,
	kick_dir:  int,
	spin:      int,
	by_team:   int,
	by:        int, // last toucher
}

Phase :: enum { Play, Restart, Goal, Half_Time, Full_Time }
Restart :: enum { Kick_Off, Throw_In, Corner, Goal_Kick, Keeper, Free_Kick, Penalty }

// What the last press of a button did, for the display.
Event :: enum { None, Pass, Free_Pass, Kick, Shot, Slide, Tackle_Won, Header }

Input :: struct {
	dir:  int, // -1 none
	fire: bool,
}

Team :: struct {
	cpu:        bool,
	up:         bool, // attacking towards the top goal
	score:      int,
	controlled: int, // index into players
	receiver:   int, // or -1
	switch_lock: int,
	held:       int, // updates fire has been held; -1 once used
	buffer:     int, // updates a tap waits for the ball to arrive
	idle_slot:  int,
	ai_dir, ai_timer, ai_spin, ai_aim: int,
}

Game :: struct {
	tick:      int,
	rng:       u32,
	players:   [22]Player,
	teams:     [2]Team,
	ball:      Ball,
	owner:     int, // or -1
	owner_lock: int,
	kicked:    int, // tick of the last kick or pass
	poss:      int, // team last in possession
	phase:     Phase,
	restart:   Restart,
	taker:     int,
	timer:     int,
	clock_acc: int,
	seconds:   int,
	half:      int,
	rate:      int, // clock rate: 30 = 3-minute match [S]
	scorer:    int,
	scored_by: int, // team credited
	cam, lead: [2]f32,
	pred:      [40]([3]f32), // ball every 4 frames: x, y, z
	shots, passes, fouls: [2]int,
	foul_by, foul_on: int, // foul_by is -1 unless the whistle is about to go
	card:      Card,
	card_for:  int,
	referee:   int,
	penalty:   bool, // just struck, the keeper has yet to choose
	event:      [2]Event,
	event_by:   [2]int, // who did it, or for a pass who it is meant for
	event_age:  [2]int,
}

note :: proc(g: ^Game, team: int, e: Event, who: int) {
	g.event[team], g.event_by[team], g.event_age[team] = e, who, 0
}

rnd :: proc(g: ^Game, n: int) -> int {
	g.rng ~= g.rng << 13
	g.rng ~= g.rng >> 17
	g.rng ~= g.rng << 5
	return int(g.rng >> 8) % n
}

dist2 :: proc(a, b: [2]f32) -> f32 { d := a - b; return d.x * d.x + d.y * d.y }

dir_of :: proc(v: [2]f32) -> int {
	a := math.atan2(v.x, -v.y) / (math.PI / 4)
	return (int(math.round(a)) + 8) % 8
}

data :: proc(p: ^Player) -> ^Player_Data { return &TEAMS[p.team].players[p.slot] }
goal_y :: proc(g: ^Game, team: int) -> f32 { return Y0 if g.teams[team].up else Y1 } // the goal it attacks

to_world :: proc(g: ^Game, team: int, s: Spot) -> [2]f32 {
	if g.teams[team].up do return {CX + s.x * 255, Y1 - s.y * 640}
	return {CX - s.x * 255, Y0 + s.y * 640}
}

to_team :: proc(g: ^Game, team: int, p: [2]f32) -> Spot {
	if g.teams[team].up do return {(p.x - CX) / 255, (Y1 - p.y) / 640}
	return {(CX - p.x) / 255, (p.y - Y0) / 640}
}

game_init :: proc(g: ^Game, seed: u32, minutes: int) {
	g^ = {}
	g.rng = seed | 1
	switch minutes { // [S]
	case 3: g.rate = 30
	case 5: g.rate = 18
	case 7: g.rate = 12
	case: g.rate = 9
	}
	g.half = 1
	g.foul_by = -1
	g.referee = rnd(g, 16)
	g.teams[0].up = true
	for &p, i in g.players {
		p.team, p.slot = i / 11, i % 11
	}
	for &t, i in g.teams { t.controlled = i * 11 + 10; t.receiver = -1 }
	begin_restart(g, .Kick_Off, 0, {CX, CY})
	for &p in g.players {
		p.pos = p.dest
		p.facing = 0 if g.teams[p.team].up else 4
	}
	g.cam = {CX, CY}
}

// ---------------------------------------------------------------- positions

shape_target :: proc(g: ^Game, p: ^Player, at: [2]f32) -> [2]f32 {
	td := &TEAMS[p.team]
	b := to_team(g, p.team, at)
	b.x = clamp(b.x, -1, 1); b.y = clamp(b.y, 0, 1)
	ip := g.poss == p.team
	s := td.shape_ip[p.slot - 1] if ip else td.shape_oop[p.slot - 1]
	// Block following: everyone slides with the ball, defenders least.
	follow: f32 = 0.50 if p.slot <= 4 else 0.62 if p.slot <= 6 else 0.58
	if ip do follow += 0.06
	s.y += follow * (b.y - 0.5)
	s.x = s.x * (0.95 if ip else 0.80) + (0.16 if ip else 0.34) * b.x
	return to_world(g, p.team, {clamp(s.x, -0.96, 0.96), clamp(s.y, 0.05, 0.93)})
}

keeper_home :: proc(g: ^Game, p: ^Player) -> [2]f32 { // [S]
	b := g.ball.pos
	x := 285 + (b.x - X0) * 103 / 510
	if g.teams[p.team].up do return {x, 737 + (b.y - Y0) * 27 / 641}
	return {x, 135 + (b.y - Y0) * 27 / 641}
}

predict_ball :: proc(g: ^Game) {
	b := g.ball
	for i in 0 ..< len(g.pred) * 4 {
		if i % 4 == 0 do g.pred[i / 4] = {b.pos.x, b.pos.y, b.z}
		step_ball_motion(&b)
	}
}

// First point on the ball's path this player can reach.
intercept :: proc(g: ^Game, p: ^Player) -> [2]f32 {
	sp := RUN_SPEED[data(p).skills.speed] / TURN
	for q, i in g.pred {
		if q.z <= 12 && math.sqrt(dist2(p.pos, q.xy)) <= sp * f32(i * 4) + 4 do return q.xy
	}
	return g.pred[len(g.pred) - 1].xy
}

landing :: proc(g: ^Game) -> [2]f32 {
	for q in g.pred do if q.z <= 0.5 do return q.xy
	return g.ball.pos
}

// ---------------------------------------------------------------- ball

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

do_pass :: proc(g: ^Game, by: int) {
	p := &g.players[by]
	sk := data(p).skills
	b := g.ball.pos
	to := pass_target(g, by, p.facing)
	g.teams[p.team].receiver = to
	g.passes[p.team] += 1
	note(g, p.team, .Pass if to >= 0 else .Free_Pass, to if to >= 0 else by)
	if to < 0 {
		launch(g, by, b + DIRS[p.facing] * 1000, 1792, 0, .Pass, p.facing) // [S]
		return
	}
	v := g.players[to].pos - b
	d := v.x * v.x + v.y * v.y
	speed: f32
	switch { // [S]
	case d < 2500: speed = 1536
	case d < 10000: speed = 1664
	case d < 22500: speed = 1792
	case d < 40000: speed = 1877
	case d < 62500: speed = 1962
	case d < 90000: speed = 2048
	case d < 122500: speed = 2133
	case: speed = 2218
	}
	if g.teams[p.team].cpu { // computer passes can be botched [S], as an angle here
		botch := [8]int{6, 4, 3, 2, 1, 0, 0, 0}
		if rnd(g, 16) < botch[sk.passing] do v += {v.y, -v.x} * (0.3 if rnd(g, 2) == 0 else -0.3)
	}
	launch(g, by, b + v / math.sqrt(d) * 1000, speed + PASS_BONUS[sk.passing], 0, .Pass, p.facing)
}

// Ten updates after a kick the stick moves the ball's destination [S].
aftertouch :: proc(b: ^Ball, dir: int) {
	if b.kind == .None do return
	rel := (dir - b.kick_dir + 8) % 8 if dir >= 0 else -1
	if b.spin == 0 {
		if rel >= 1 && rel <= 3 do b.spin = 1
		if rel >= 5 && rel <= 7 do b.spin = -1
	}
	if b.spin != 0 {
		side := DIRS[(b.kick_dir + 2) % 8] * f32(b.spin)
		b.dest += side * SPIN_STEP[b.after] * (32 if b.kind == .Kick else 16)
	}
	if b.after == 4 {
		forward := rel == 0 || rel == 1 || rel == 7
		back := rel >= 3 && rel <= 5
		if b.kind == .Kick && !forward {
			scale: f32 = 0.875 if b.kick_dir % 2 == 1 else 0.75 if b.kick_dir % 4 == 0 else 1
			b.speed = (2688 if back else 2560) * scale
			b.vz = 2.0 if back else 1.375
		} else if b.kind == .Pass && rel >= 0 && !forward {
			b.speed *= 1.125
		}
	}
	b.after += 1
	if b.after >= 10 do b.kind = .None
}

update_ball :: proc(g: ^Game) {
	b := &g.ball
	if g.phase == .Restart {
		b.speed, b.vz = 0, 0
		if g.restart != .Keeper do b.z = 0
		return
	}
	old := b.pos
	step_ball_motion(b)

	if g.phase == .Goal { // the net
		top := b.pos.y < CY
		b.pos.x = clamp(b.pos.x, GOAL_L + 2, GOAL_R - 2)
		b.pos.y = clamp(b.pos.y, 120, 127) if top else clamp(b.pos.y, 771, 782)
		b.z = min(b.z, b.pos.y - 118 if top else 13) // stays under the net as seen from above
		if b.pos.y == 120 || b.pos.y == 782 do b.speed *= 0.5
		return
	}
	if g.phase != .Play do return

	for line in ([2]f32{Y0, Y1}) {
		out := b.pos.y < line if line == Y0 else b.pos.y > line
		if !out do continue
		in_mouth := b.pos.x > GOAL_L && b.pos.x < GOAL_R
		frame := b.pos.x >= POST_L && b.pos.x <= POST_R && b.z <= 19
		if in_mouth && b.z < BAR_Z {
			score_goal(g, 0 if g.teams[0].up == (line == Y0) else 1)
			return
		}
		if frame && (old.y - line) * (b.pos.y - line) <= 0 { // post or bar: bounce back, lose 25% [S]
			b.pos.y = 2 * line - b.pos.y
			b.dest.y = 2 * b.pos.y - b.dest.y if (b.dest.y - line) * (CY - line) < 0 else b.dest.y
			b.dest.x += f32(rnd(g, 32) * 16 - 256)
			b.speed *= 0.75
			b.kind = .None
			return
		}
		defending := 0 if g.teams[0].up != (line == Y0) else 1
		left := b.pos.x < CX
		if b.by_team == defending {
			begin_restart(g, .Corner, 1 - defending, {86 if left else 585, 134 if line == Y0 else 764})
		} else {
			begin_restart(g, .Goal_Kick, defending, {276 if left else 396, 154 if line == Y0 else 744})
		}
		return
	}
	if b.pos.x < X0 || b.pos.x > X1 {
		begin_restart(g, .Throw_In, 1 - b.by_team, {clamp(b.pos.x, X0, X1), clamp(b.pos.y, Y0 + 6, Y1 - 6)})
	}
}

score_goal :: proc(g: ^Game, team: int) {
	g.teams[team].score += 1
	g.scorer, g.scored_by = g.ball.by, team
	g.phase, g.timer = .Goal, 150
	g.owner = -1
	g.ball.kind = .None
}

// ---------------------------------------------------------------- restarts

begin_restart :: proc(g: ^Game, kind: Restart, team: int, at: [2]f32) {
	b := &g.ball
	b.pos, b.dest = at, at
	b.speed, b.vz, b.kind = 0, 0, .None
	b.z = 5 if kind == .Keeper else 0
	g.phase, g.restart, g.timer = .Restart, kind, 0
	g.owner, g.poss = -1, team
	base := team * 11
	switch kind {
	case .Kick_Off, .Penalty:
		g.taker = base + 10
		for g.players[g.taker].sent_off do g.taker -= 1
	case .Goal_Kick, .Keeper: g.taker = base
	case .Throw_In, .Corner, .Free_Kick:
		best := f32(1e9)
		for i in base + 1 ..< base + 11 {
			if g.players[i].sent_off || g.players[i].state == .Down do continue
			if d := dist2(g.players[i].pos, at); d < best { best = d; g.taker = i }
		}
	}
	for &t in g.teams { t.receiver = -1; t.held = -1 }
	g.teams[team].controlled = g.taker
	for &p, i in g.players {
		if p.state == .Off do continue
		if kind != .Keeper {
			// A man brought down stays down while the referee deals with it.
			if p.state != .Down || kind != .Free_Kick && kind != .Penalty do p.state = .Normal
			p.lock, p.z = 0, 0
		}
		if p.slot == 0 { p.dest = keeper_home(g, &p) } else {
			ref := at
			if kind == .Goal_Kick || kind == .Keeper do ref = {CX, CY}
			p.dest = shape_target(g, &p, ref)
			if kind == .Kick_Off {
				s := to_team(g, p.team, p.dest)
				s.y = min(s.y * 0.9, 0.47)
				p.dest = to_world(g, p.team, s)
				if p.team != team && dist2(p.dest, at) < 70 * 70 { // stay out of the circle
					p.dest = to_world(g, p.team, {s.x, 0.385})
				}
				if p.team == team && p.slot == 8 do p.dest = to_world(g, team, {0.10, 0.49})
			} else if kind == .Corner && p.slot >= 5 || kind == .Corner && p.team == team && p.slot == 3 {
				// Fill the box.
				gx := f32(p.slot - 5) * 22 - 50
				gy := f32(30 + (p.slot * 37) % 60)
				near := at.y < CY
				p.dest = {CX + gx + (6 if p.team == team else -5), (Y0 + gy) if near else (Y1 - gy)}
			}
		}
		if i == g.taker {
			p.dest = at
			inward: int
			switch kind {
			case .Kick_Off, .Goal_Kick, .Keeper, .Free_Kick, .Penalty: inward = 0 if g.teams[team].up else 4
			case .Throw_In: inward = 2 if at.x < CX else 6
			case .Corner: inward = 2 if at.x < CX else 6
			}
			p.facing = inward
		} else if p.team != team && kind != .Kick_Off && dist2(p.dest, at) < 60 * 60 {
			v := p.dest - at
			if v == {} do v = {0, 1}
			p.dest = at + linalg.normalize(v) * 60
		}
	}
	if kind == .Penalty do clear_box(g, team)
}

legal_restart_dir :: proc(g: ^Game, dir: int) -> bool {
	v := DIRS[dir]
	p := g.ball.pos
	if g.restart == .Free_Kick do return true
	if g.restart == .Penalty do return v.y * (goal_y(g, g.players[g.taker].team) - p.y) > 0
	if p.x < X0 + 10 && v.x < 0.1 || p.x > X1 - 10 && v.x > -0.1 {
		// Corner takers may also play along the goal line's perpendicular.
		return g.restart == .Corner && v.x * (CX - p.x) >= 0 && v.y * (CY - p.y) > 0
	}
	if g.restart == .Corner do return v.y * (CY - p.y) >= 0
	if g.restart == .Goal_Kick || g.restart == .Keeper do return v.y * (CY - p.y) >= 0
	return true
}

// ---------------------------------------------------------------- players

start_slide :: proc(g: ^Game, i, dir: int) {
	p := &g.players[i]
	p.state, p.facing, p.speed, p.won = .Slide, dir, 1792, false // [S]
	note(g, p.team, .Slide, i)
	p.timer = 50 - (data(p).skills.tackling * 3) // quicker recovery with skill
}

start_header :: proc(g: ^Game, i, dir: int) {
	p := &g.players[i]
	p.state, p.facing, p.speed, p.won = .Header, dir, 2048, false // [S]
	note(g, p.team, .Header, i)
	p.timer = 30
}

run_speed :: proc(g: ^Game, p: ^Player, i: int) -> f32 {
	sk := data(p).skills.speed
	if g.phase != .Play do return RUN_STOPPED[sk] if g.phase == .Restart else RUN_SPEED[sk] * 0.625
	if p.slot == 0 do return 832 + f32(sk) * 27
	s := RUN_SPEED[sk]
	if i == g.owner do s -= s / 8 // [S]
	return s
}

move_players :: proc(g: ^Game) {
	b := &g.ball
	for &p, i in g.players {
		if p.lock > 0 do p.lock -= 1
		if p.timer > 0 do p.timer -= 1
		p.moving = false
		switch p.state {
		case .Normal:
			d := p.dest - p.pos
			l := math.sqrt(d.x * d.x + d.y * d.y)
			p.speed = run_speed(g, &p, i)
			st := p.speed / TURN
			if l > 0.5 {
				p.pos += d / l * min(st, l)
				p.moving = true
				if l > 3 do p.facing = dir_of(d)
			} else if g.phase != .Restart || i != g.taker {
				p.facing = dir_of(b.pos - p.pos)
			}
		case .Slide:
			p.pos += DIRS[p.facing] * (p.speed / TURN)
			if !p.won && b.z <= 8 && p.speed >= 512 && g.phase == .Play {
				if man_first(g, i) {
					if dist2(p.pos, g.players[g.owner].pos) <= 32 do bring_down(g, i, g.owner, true)
				} else if dist2(p.pos + DIRS[p.facing] * 4, b.pos) <= 72 {
					// Ball comes away at 125% of the slide, 100% for the computer [S].
					sp := p.speed * (1 if g.teams[p.team].cpu else 1.25)
					launch(g, i, b.pos + DIRS[p.facing] * 1000, sp, 0, .Pass, p.facing)
					g.teams[p.team].receiver = -1
					p.won = true
					p.speed *= 0.5
					note(g, p.team, .Tackle_Won, i)
				} else if g.owner >= 0 && g.players[g.owner].team != p.team && dist2(p.pos, g.players[g.owner].pos) <= 32 {
					bring_down(g, i, g.owner, false)
				}
			}
			p.speed = max(0, p.speed - 96) // [S]
			if p.timer == 0 do p.state = .Normal
		case .Header:
			p.pos += DIRS[p.facing] * (p.speed / TURN)
			p.z = 5 * math.sin(f32(p.timer) / 30 * math.PI)
			if !p.won && b.z >= 5 && b.z <= 19 && dist2(p.pos, b.pos) <= 100 && g.phase == .Play {
				launch(g, i, b.pos + DIRS[p.facing] * 1000, p.speed * 1.25, 0.625, .Pass, p.facing) // [S]
				if to_team(g, p.team, p.pos).y > 0.8 do g.shots[p.team] += 1
				g.teams[p.team].receiver = -1
				p.won = true
			}
			p.speed = max(0, p.speed - 72) // [S]
			if p.timer == 0 { p.state = .Normal; p.z = 0 }
		case .Down:
			if p.timer == 0 do p.state = .Normal
		case .Dive:
			p.pos += p.vel
			p.vel *= 0.9
			p.z = max(0, p.z - 0.25)
			if p.timer == 0 { p.state = .Normal; p.z = 0 }
		case .Off: continue
		}
		p.pos.x = clamp(p.pos.x, 60, 612)
		p.pos.y = clamp(p.pos.y, 112, 786)
	}
}

KEEPER_REACTION :: 10

update_keeper :: proc(g: ^Game, i: int) {
	p := &g.players[i]
	b := &g.ball
	if g.phase != .Play do return
	if g.penalty && g.players[g.ball.by].team != p.team { penalty_dive(g, p); return }
	sk := 5 if p.team == LIVERPOOL else 4
	own_y: f32 = Y1 if g.teams[p.team].up else Y0
	// Hands: within reach of the ball.
	reach: f32 = 8 if p.state != .Dive else 12 if p.won else 4
	in_box := abs(p.pos.x - CX) < 143 && abs(p.pos.y - own_y) < 87
	if in_box && p.lock == 0 && b.z <= 17 && abs(b.pos.x - p.pos.x) <= reach && abs(b.pos.y - p.pos.y) <= 8 && p.state != .Down {
		fast := b.speed > 1500
		if rnd(g, 16) < (sk + 1 if fast else sk + 7) { // [S] range is 5 to 12 of 16
			begin_restart(g, .Keeper, p.team, p.pos)
			p.state, p.z = .Normal, 0
			return
		}
		away := DIRS[3 + rnd(g, 3)] if own_y == Y0 else DIRS[(7 + rnd(g, 3)) % 8] // upfield
		strong := [3]f32{1536, 1024, 512} // [S]
		launch(g, i, b.pos + away * 1000, strong[rnd(g, 3)], 0.75, .None, dir_of(away))
		p.lock = 30
		return
	}
	if p.state != .Normal do return

	// Shot coming: where will it cross my line?
	v := b.dest - b.pos
	l := math.sqrt(v.x * v.x + v.y * v.y)
	if g.owner < 0 && b.speed > 512 && l > 1 {
		if g.tick - g.kicked < KEEPER_REACTION do return // he has to see it first
		vel := v / l * (b.speed / TURN)
		if vel.y * (own_y - b.pos.y) > 0 && abs(vel.y) > 0.3 {
			t := (p.pos.y - b.pos.y) / vel.y
			x := b.pos.x + vel.x * t
			if t > 0 && t < 60 && abs(x - CX) < 48 {
				dx := x - p.pos.x
				if abs(dx) > 7 && t < 13 && abs(dx) < 24 /* [S] save distance */ {
					p.state, p.timer = .Dive, 75 // [S]
					p.won = rnd(g, 16) < sk + 8 // a full-stretch dive can fall short
					p.vel = {clamp(dx / max(t, 1) * 1.1, -KEEPER_DIVE[sk], KEEPER_DIVE[sk]), 0}
					p.z = clamp(b.z, 0, 9)
					p.facing = 2 if dx > 0 else 6
					return
				}
				if abs(dx) <= 12 { // straight at him: shuffle across
					p.dest = {x, p.pos.y}
					return
				}
			}
		}
	}
	// Come for anything loose or one-on-one close to goal.
	near := dist2(b.pos, {CX, own_y}) < 60 * 60 && dist2(b.pos, p.pos) < 50 * 50 && b.z < 14
	if near && (g.owner < 0 || g.players[g.owner].team != p.team) {
		p.dest = b.pos
		return
	}
	p.dest = keeper_home(g, p)
}

// The dribble is loose, so the ball may run this far (squared) before it
// counts as lost. Pressing the button inside this range still plays it.
KEEP_RANGE :: 324

// Chance in 32 of taking the ball off a man face to face, and how long a
// defender who tried and failed is out of it.
CONTEST :: 8
BEATEN :: 30

// Who has the ball, and the loose dribble.
update_possession :: proc(g: ^Game) {
	b := &g.ball
	if g.owner_lock > 0 do g.owner_lock -= 1
	if g.owner >= 0 {
		o := &g.players[g.owner]
		if o.state != .Normal || dist2(o.pos, b.pos) > KEEP_RANGE do g.owner = -1
	}
	if b.z < 8 { // [S] so a rising shot clears the defenders' feet
		for &p, i in g.players {
			if p.slot == 0 || p.lock > 0 || p.state != .Normal || i == g.owner do continue
			// Only the player in control and the man a pass is meant for play the
			// ball; it runs past everyone else [S].
			if i != g.teams[p.team].controlled && i != g.teams[p.team].receiver do continue
			if dist2(p.pos, b.pos) > 32 do continue // [S]
			if g.owner >= 0 {
				o := &g.players[g.owner]
				if o.team == p.team || g.owner_lock > 0 do continue
				// His body shields it: nobody takes it through his back.
				if linalg.dot(p.pos - o.pos, DIRS[o.facing]) < 1 do continue
				a, c := data(&p).skills, data(o).skills
				diff := (a.tackling + a.control) / 2 - (c.tackling + c.control) / 2
				g.owner_lock = 24
				if rnd(g, 32) >= CONTEST + diff { // better player favoured
					p.lock = BEATEN // he went for it and missed: go past him
					continue
				}
			}
			g.owner_lock = max(g.owner_lock, 24) // 12 updates to do something with it [S]
			g.owner = i
			g.poss = p.team
			b.kind = .None
			b.by, b.by_team = i, p.team
			t := &g.teams[p.team]
			t.controlled, t.receiver, t.switch_lock = i, -1, 25 // [S] promoted on first touch
			t.ai_timer = 0
			break
		}
	}
	if g.owner < 0 do return
	o := &g.players[g.owner]
	// Better control gathers a ball that has run further on a turn.
	reach := 72 + f32(data(o).skills.control) * 12
	if d := dist2(o.pos, b.pos); d <= reach && b.z <= 12 {
		feet := o.pos + DIRS[o.facing] * 5
		if gap := math.sqrt(dist2(feet, b.pos)); o.moving && gap > 5 {
			// Off his line after a turn: hook it back in front of him.
			b.dest = b.pos + (feet - b.pos) / gap * 1000
			b.speed = o.speed + min(gap * 0.35, 3) * TURN
			if b.z > 0 do b.vz = min(b.vz, 0)
		} else if o.moving {
			b.dest = o.pos + DIRS[o.facing] * 1000
			b.speed = o.speed // [S] roughly his own speed, plus a push that shrinks with control
			if g.tick & 2 != 0 do b.speed += CONTROL_PUSH[data(o).skills.control]
			if b.z > 0 do b.vz = min(b.vz, 0)
		} else {
			b.speed = 0
			d := o.pos + DIRS[o.facing] * 4 - b.pos
			b.pos += d * 0.3
		}
	}
}

// ---------------------------------------------------------------- team turn

pick_controlled :: proc(g: ^Game, team: int, fire: bool) {
	t := &g.teams[team]
	if t.switch_lock > 0 do t.switch_lock -= 1
	if g.owner >= 0 && g.players[g.owner].team == team {
		t.controlled = g.owner
		return
	}
	if g.ball.by_team == team && g.ball.kind != .None && t.receiver < 0 do return // still steering my kick
	cur := &g.players[t.controlled]
	// Never swap players under a pressed button: the tackle is his.
	if fire && cur.state == .Normal && cur.slot != 0 && dist2(cur.pos, g.ball.pos) <= 2450 do return
	if (t.switch_lock > 0 || reading(g, team)) && cur.state == .Normal && cur.slot != 0 do return
	// While they dribble the same man stays on it, unless he is out of it [S].
	if g.owner >= 0 && cur.state == .Normal && cur.slot != 0 && dist2(cur.pos, g.ball.pos) <= 3200 do return
	best, bd := -1, f32(1e9)
	for i in team * 11 + 1 ..< team * 11 + 11 {
		p := &g.players[i]
		if p.state != .Normal || i == t.receiver do continue
		d := dist2(p.pos, intercept(g, p))
		if i == t.controlled do d *= 0.6 // hysteresis
		if d < bd { best, bd = i, d }
	}
	if best >= 0 && best != t.controlled {
		t.controlled = best
		t.switch_lock = 12
	}
}

// One 25 Hz turn for one team.
team_turn :: proc(g: ^Game, team: int, human: Input) {
	t := &g.teams[team]
	in_ := human
	if g.phase == .Play do pick_controlled(g, team, human.fire)
	if t.cpu do in_ = ai_input(g, team)

	if g.ball.by_team == team && g.phase == .Play do aftertouch(&g.ball, in_.dir)

	// Fire timing: up to 4 held updates then release = pass, 5th = kick [S].
	pressed, tap, kick := false, false, false
	if in_.fire {
		if t.held >= 0 {
			t.held += 1
			pressed = t.held == 1
			if t.held >= 5 { kick = true }
		}
	} else {
		if t.held > 0 do tap = true
		t.held = 0
	}
	if t.buffer > 0 do t.buffer -= 1

	c := &g.players[t.controlled]
	if g.phase == .Restart {
		if team != g.players[g.taker].team do return
		p := &g.players[g.taker]
		wait := 90 if g.restart == .Penalty else 60 if g.restart == .Free_Kick else 25
		ready := dist2(p.pos, p.dest) < 4 && g.timer > wait
		if in_.dir >= 0 && legal_restart_dir(g, in_.dir) do p.facing = in_.dir
		if !ready { if !in_.fire do t.held = 0; return }
		auto := g.timer > 500 // [S] anti-stall
		if tap || kick || auto {
			t.held = -1 if in_.fire else 0
			if g.restart == .Keeper || g.restart == .Goal_Kick do g.ball.pos = p.pos + DIRS[p.facing] * 6
			if (kick || g.restart == .Penalty) && g.restart != .Throw_In do do_kick(g, g.taker)
			else do do_pass(g, g.taker)
			if g.restart == .Throw_In { g.ball.z = 10; g.ball.vz = 0.4 }
			p.lock = 40
		}
		return
	}
	if g.phase != .Play do return

	// Formation: one player re-thinks per turn [S], so the block glides.
	at := landing(g)
	t.idle_slot = t.idle_slot % 10 + 1
	i := team * 11 + t.idle_slot
	if i != t.controlled && i != t.receiver do g.players[i].dest = shape_target(g, &g.players[i], at)

	if t.receiver >= 0 {
		r := &g.players[t.receiver]
		if g.owner >= 0 || r.state != .Normal || g.ball.by_team != team do t.receiver = -1
		else do r.dest = intercept(g, r)
	}
	press(g, team)

	if c.state != .Normal do return
	has := g.owner == t.controlled
	b := &g.ball
	d := dist2(c.pos, b.pos)
	// Between pressing and releasing he shields the ball, so a pass cannot be
	// stolen by a brush of the shoulder half way through the button press.
	if has && t.held > 0 && t.held <= 5 do g.owner_lock = max(g.owner_lock, 4)
	if tap && !has do t.buffer = 8 // pressed early: play it first time
	if has {
		if kick || tap || t.buffer > 0 {
			t.buffer = 0
			if in_.dir >= 0 do c.facing = in_.dir
			t.held = -1 if in_.fire else 0
			if kick do do_kick(g, t.controlled)
			else do do_pass(g, t.controlled)
			return
		}
	} else if pressed && d <= 2450 && g.ball.by != t.controlled { // [S] range
		// No direction held: go for the ball rather than ignore the press.
		dir := in_.dir if in_.dir >= 0 else dir_of(b.pos - c.pos)
		theirs := g.owner >= 0 ? g.players[g.owner].team != team : b.by_team != team
		if b.z > 8 && b.z < 22 {
			start_header(g, t.controlled, dir)
			t.held = -1
			return
		} else if theirs {
			start_slide(g, t.controlled, dir)
			t.held = -1
			return
		}
		// Otherwise it is our ball on its way: keep the press for a first-time pass or kick.
	}
	if has && t.held > 0 {
		// Button down on the ball: the stick aims the kick, he runs on as he was.
		c.dest = c.pos + DIRS[c.facing] * 1000 if c.moving else c.pos
		return
	}
	if in_.dir >= 0 {
		c.dest = c.pos + DIRS[in_.dir] * 1000
		// Invisible help: nearly heading for a close loose ball, so go to it [S].
		if !has && d < 2450 && g.owner < 0 {
			q := intercept(g, c)
			v := q - c.pos
			l := math.sqrt(v.x * v.x + v.y * v.y)
			if l > 1 && linalg.dot(v, DIRS[in_.dir]) / l > 0.9239 do c.dest = q
		}
	} else {
		c.dest = c.pos
	}
}

// Second player closing the ball down; how readily is the clubs' difference.
press :: proc(g: ^Game, team: int) {
	if g.owner < 0 || g.players[g.owner].team == team do return
	t := &g.teams[team]
	b := to_team(g, team, g.ball.pos)
	far := dist2(g.players[t.controlled].pos, g.ball.pos) > 3200 // [S]
	if !(far || b.y > TEAMS[team].press_line || b.y < 0.25) do return
	best, bd := -1, f32(110 * 110)
	for i in team * 11 + 1 ..< team * 11 + 11 {
		p := &g.players[i]
		if i == t.controlled || p.state != .Normal do continue
		if d := dist2(p.pos, g.ball.pos); d < bd { best, bd = i, d }
	}
	if best >= 0 do g.players[best].dest = intercept(g, &g.players[best])
}

// Look ahead through the real ball physics: which direction and bend ends
// inside the posts, furthest from the keeper?
pick_shot :: proc(g: ^Game, by, toward: int, line: f32) -> (dir, spin: int, ok: bool) {
	keeper := g.players[(1 - g.players[by].team) * 11].pos.x
	best: f32 = -1
	for k in -1 ..= 1 do for s in -1 ..= 1 {
		q := (toward + k + 8) % 8
		b := g.ball
		b.pos += DIRS[g.players[by].facing] * 18 // he runs on until the kick threshold
		b.dest = kick_dest(g, g.players[by].team, b.pos, q)
		b.speed, b.z, b.vz = 2208, 0, 1.25
		b.kind, b.after, b.kick_dir, b.spin = .Kick, 0, q, 0
		for i in 0 ..< 90 {
			if i & 1 == 1 do aftertouch(&b, (q + 2 * s + 8) % 8 if s != 0 else -1)
			was := b.pos
			step_ball_motion(&b)
			if (was.y - line) * (b.pos.y - line) > 0 do continue
			if b.pos.x > GOAL_L - 5 && b.pos.x < GOAL_R + 5 && b.z < BAR_Z + 2 {
				if gap := abs(b.pos.x - keeper); gap > best { best, dir, spin, ok = gap, q, s, true }
			}
			break
		}
	}
	return
}

// The computer is a virtual joystick: it uses the same passes, kicks, tackles
// and aftertouch as the human [S].
// The computer needs a moment, as a person does, to read the other side's kick.
REACTION :: 18

reading :: proc(g: ^Game, team: int) -> bool {
	return g.teams[team].cpu && g.owner < 0 && g.ball.by_team != team && g.tick - g.kicked < REACTION
}

ai_input :: proc(g: ^Game, team: int) -> Input {
	t := &g.teams[team]
	b := &g.ball
	goal := [2]f32{CX, goal_y(g, team)}
	if g.phase == .Restart {
		if g.players[g.taker].team != team || g.timer < 100 + (g.tick * 7) % 40 do return {-1, false}
		if t.held > 0 do return {-1, t.ai_timer > 0} // finish the tap, or hold for a kick
		t.ai_spin, t.ai_timer = 0, 0
		ahead := dir_of({0, goal.y - b.pos.y})
		if g.restart == .Penalty {
			t.ai_timer = 1
			return {(ahead + rnd(g, 3) + 7) % 8, true}
		}
		if g.restart == .Free_Kick && dist2(goal, b.pos) < 170 * 170 {
			if aim, spin, ok := pick_shot(g, g.taker, dir_of(goal - b.pos), goal.y); ok {
				t.ai_timer, t.ai_spin = 1, spin
				return {aim, true}
			}
		}
		best, bs := -1, f32(-1e9)
		for dir in 0 ..< 8 {
			if !legal_restart_dir(g, dir) do continue
			to := pass_target(g, g.taker, dir)
			s := f32(rnd(g, 60)) + (100 if to >= 0 else 0) + linalg.dot(DIRS[dir], linalg.normalize(goal - b.pos)) * 40
			if s > bs { best, bs = dir, s }
		}
		if g.restart == .Corner || g.restart == .Goal_Kick && rnd(g, 3) == 0 do t.ai_spin, t.ai_timer = 1, 1
		return {best, true}
	}
	if g.phase != .Play do return {-1, false}

	if b.kind != .None && b.by_team == team { // aftertouch
		if t.ai_spin == 0 do return {-1, false}
		return {(b.kick_dir + 2 * t.ai_spin + 8) % 8, false}
	}
	c := &g.players[t.controlled]
	if g.owner != t.controlled {
		if reading(g, team) do return {t.ai_dir, false} // carries on as he was
		q := intercept(g, c)
		v := q - c.pos
		if dist2(q, c.pos) < 2 do return {-1, false}
		dir := dir_of(v)
		d := dist2(c.pos, b.pos)
		opp_has := g.owner >= 0 && g.players[g.owner].team != team
		t.ai_dir = dir
		if b.z > 8 && b.z < 18 && d < 500 && rnd(g, 6) == 0 do return {dir, true}
		if opp_has && d < 200 && t.held == 0 { // slides in only from close by, at a man turned away [S]
			turn := (g.players[g.owner].facing - dir + 8) % 8
			if turn >= 2 && turn <= 6 && rnd(g, 12) == 0 do return {dir, true}
			if rnd(g, 250) == 0 do return {dir, true} // now and then a rash one from behind
		}
		return {dir, false}
	}

	// On the ball.
	if t.held > 0 do return {t.ai_aim, t.ai_timer > 0} // holding for a shot, or releasing a pass
	v := goal - b.pos
	d := v.x * v.x + v.y * v.y
	dir := dir_of(v)
	if d < 28800 && (d < 12800 || rnd(g, 3) == 0) { // [S]
		if aim, spin, ok := pick_shot(g, t.controlled, dir, goal.y); ok {
			t.ai_timer, t.ai_spin, t.ai_aim = 10, spin, aim
			// Poorer finishers misjudge the bend more often.
			if rnd(g, 16) < 7 - data(c).skills.finishing do t.ai_spin = rnd(g, 3) - 1
			return {aim, true}
		}
	}
	nearest := f32(1e9)
	for i in (1 - team) * 11 + 1 ..< (1 - team) * 11 + 11 do nearest = min(nearest, dist2(g.players[i].pos, c.pos))
	want := nearest < 800 && rnd(g, 5) == 0 || nearest < 5000 && rnd(g, 22) == 0 || rnd(g, 90) == 0
	if want {
		best, bs := -1, f32(0)
		for k in 0 ..< 8 {
			to := pass_target(g, t.controlled, k)
			if to < 0 do continue
			q := g.players[to].pos
			open := f32(1e9)
			for i in (1 - team) * 11 + 1 ..< (1 - team) * 11 + 11 do open = min(open, dist2(g.players[i].pos, q))
			gain := math.sqrt(d) - math.sqrt(dist2(goal, q))
			s := 60 + gain * 0.7 + min(math.sqrt(open), 90) * 0.7
			if s > bs { best, bs = k, s }
		}
		if best >= 0 {
			t.ai_timer, t.ai_spin, t.ai_aim = 0, 0, best
			return {best, true}
		}
	}
	if t.ai_timer <= 0 { // choose a lane every few updates
		best, bs := dir, f32(-1e9)
		for k in -2 ..= 2 {
			q := (dir + k + 8) % 8
			at := c.pos + DIRS[q] * 40
			s := linalg.dot(DIRS[q], linalg.normalize(v)) * 60 + f32(rnd(g, 14))
			if at.x < X0 + 12 || at.x > X1 - 12 || at.y < Y0 + 6 || at.y > Y1 - 6 do s -= 200
			for i in (1 - team) * 11 ..< (1 - team) * 11 + 11 do s -= max(0, 45 - math.sqrt(dist2(g.players[i].pos, at)))
			if s > bs { best, bs = q, s }
		}
		t.ai_dir, t.ai_timer = best, 5 + rnd(g, 6)
	}
	t.ai_timer -= 1
	return {t.ai_dir, false}
}

// ---------------------------------------------------------------- frame

game_step :: proc(g: ^Game, human: [2]Input) {
	g.tick += 1
	for &a in g.event_age do a += 1
	g.timer += 1 if g.phase == .Restart else 0
	predict_ball(g)

	switch g.phase {
	case .Goal, .Half_Time:
		g.timer -= 1
		if g.timer <= 0 {
			if g.phase == .Goal {
				begin_restart(g, .Kick_Off, 1 - g.scored_by, {CX, CY})
			} else {
				g.half = 2
				for &t in g.teams do t.up = !t.up
				begin_restart(g, .Kick_Off, 1, {CX, CY})
			}
		}
	case .Full_Time:
	case .Play: // clock [S]
		g.clock_acc -= g.rate
		if g.clock_acc < 0 {
			g.clock_acc += 49
			g.seconds += 1
			if g.seconds == 45 * 60 || g.seconds == 90 * 60 {
				g.phase = .Half_Time if g.half == 1 else .Full_Time
				g.timer = 150
				g.owner = -1
			}
		}
	case .Restart:
	}

	team := g.tick & 1
	team_turn(g, team, human[team])
	// The other team is between turns; a person's stick still steers at once.
	other := 1 - team
	if t := &g.teams[other]; g.phase == .Play && !t.cpu && t.held <= 0 {
		c := &g.players[t.controlled]
		d := human[other].dir
		if c.state == .Normal && d >= 0 && (g.owner == t.controlled || g.owner >= 0) do c.dest = c.pos + DIRS[d] * 1000
	}
	update_ball(g)
	if g.phase == .Play { update_keeper(g, 0); update_keeper(g, 11) }
	move_players(g)
	if g.foul_by >= 0 && g.phase == .Play do whistle(g)
	g.foul_by = -1
	if g.phase == .Play do update_possession(g)

	// Camera [S]: lead of up to 40 in the ball's direction, error/16, max 5.
	v := g.ball.dest - g.ball.pos if g.ball.speed > 100 else {}
	for a in 0 ..< 2 {
		want: f32 = 40 if v[a] > 60 else -40 if v[a] < -60 else 0
		g.lead[a] += clamp(want - g.lead[a], -2, 2)
		g.cam[a] += clamp((g.ball.pos[a] + g.lead[a] - g.cam[a]) / 16, -5, 5)
	}
}

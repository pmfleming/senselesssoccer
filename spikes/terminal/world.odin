package main

import "core:math"

// What a match is made of, and the questions every part of it asks. This file
// calls nothing else in the simulation.
//
// Fixed 50 Hz step in original Amiga pixels. Numbers marked [S] are the
// published SWOS 96/97 Amiga constants collected in research/; the code is an
// original implementation. Each team thinks on alternate frames (25 Hz) [S].

TURN :: 516.0 // speed units per pixel per frame [S]

// Pitch geometry [S]
X0, X1 :: 81.0, 590.0
Y0, Y1 :: 129.0, 769.0
CX, CY :: 336.0, 449.0
WORLD_W, WORLD_H :: 672, 880
GOAL_L, GOAL_R :: 302.0, 366.0
POST_L, POST_R :: 296.0, 372.0
BAR_Z :: 15.0
BOX_L, BOX_R :: 193.0, 478.0 // [S]
BOX_DEPTH :: 87.0 // [S]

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

Button :: enum { None, Pressed, Tap, Kick }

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

Card :: enum { None, Yellow, Red }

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

// Has the other side got the ball at its feet?
theirs :: proc(g: ^Game, team: int) -> bool { return g.owner >= 0 && g.players[g.owner].team != team }

own_line :: proc(g: ^Game, team: int) -> f32 { return goal_y(g, 1 - team) }

in_own_box :: proc(g: ^Game, team: int, at: [2]f32) -> bool {
	return at.x >= BOX_L && at.x <= BOX_R && abs(at.y - own_line(g, team)) <= BOX_DEPTH
}

send_off :: proc(g: ^Game) {
	for &p in g.players do if p.sent_off && p.state != .Off {
		p.state = .Off
		p.pos = {-1000, -1000}
		p.dest = p.pos
	}
	g.card = .None
}

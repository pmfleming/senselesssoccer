package main

import "core:math/linalg"

KEEPER_REACTION :: 10

update_keeper :: proc(g: ^Game, i: int) {
	p := &g.players[i]
	b := &g.ball
	if g.phase != .Play do return
	if g.penalty && g.players[b.by].team != p.team { penalty_dive(g, p); return }
	skill := 5 if p.team == LIVERPOOL else 4
	if use_hands(g, p, i, skill) || p.state != .Normal do return
	if g.owner < 0 && b.speed > 512 {
		if g.tick - g.kicked < KEEPER_REACTION do return // he has to see it first
		if go_for_shot(g, p, skill) do return
	}
	// Come for anything loose or one-on-one close to goal.
	goal := [2]f32{CX, own_line(g, p.team)}
	near := dist2(b.pos, goal) < 60 * 60 && dist2(b.pos, p.pos) < 50 * 50 && b.z < 14
	p.dest = b.pos if near && (g.owner < 0 || theirs(g, p.team)) else keeper_home(g, p)
}

// Within reach of the ball: hold it or beat it away.
use_hands :: proc(g: ^Game, p: ^Player, i, skill: int) -> bool {
	b := &g.ball
	reach: f32 = 8 if p.state != .Dive else 12 if p.won else 4
	if p.lock > 0 || p.state == .Down || b.z > 17 || !in_own_box(g, p.team, p.pos) do return false
	if abs(b.pos.x - p.pos.x) > reach || abs(b.pos.y - p.pos.y) > 8 do return false
	if rnd(g, 16) < skill + (1 if b.speed > 1500 else 7) { // [S] range is 5 to 12 of 16
		begin_restart(g, .Keeper, p.team, p.pos)
		p.state, p.z = .Normal, 0
		return true
	}
	upfield := 3 if own_line(g, p.team) == Y0 else 7
	away := (upfield + rnd(g, 3)) % 8
	strength := [3]f32{1536, 1024, 512} // [S]
	launch(g, i, b.pos + DIRS[away] * 1000, strength[rnd(g, 3)], 0.75, .None, away)
	p.lock = 30
	return true
}

// Where will it cross his line, and can he get there?
go_for_shot :: proc(g: ^Game, p: ^Player, skill: int) -> bool {
	b := &g.ball
	v := b.dest - b.pos
	vel := v / max(linalg.length(v), 1) * (b.speed / TURN)
	if vel.y * (own_line(g, p.team) - b.pos.y) <= 0 || abs(vel.y) <= 0.3 do return false
	t := (p.pos.y - b.pos.y) / vel.y
	x := b.pos.x + vel.x * t
	if t <= 0 || t >= 60 || abs(x - CX) >= 48 do return false
	dx := x - p.pos.x
	if abs(dx) > 7 && t < 13 && abs(dx) < 24 /* [S] save distance */ {
		p.state, p.timer = .Dive, 75 // [S]
		p.won = rnd(g, 16) < skill + 10 // a full-stretch dive can fall short
		p.vel = {clamp(dx / max(t, 1) * 1.1, -KEEPER_DIVE[skill], KEEPER_DIVE[skill]), 0}
		p.z = clamp(b.z, 0, 9)
		p.facing = 2 if dx > 0 else 6
		return true
	}
	if abs(dx) > 12 do return false
	p.dest = {x, p.pos.y} // straight at him: shuffle across
	return true
}

// He guesses as a penalty is struck: left, right or stay.
penalty_dive :: proc(g: ^Game, p: ^Player) {
	g.penalty = false
	side := f32(rnd(g, 3) - 1)
	if side == 0 do return
	p.state, p.timer, p.won = .Dive, 75, true
	p.vel = {side * 3, 0}
	p.z = 3
	p.facing = 2 if side > 0 else 6
}

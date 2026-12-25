package main

import "core:math/linalg"

// Referee: fouls, cards, free kicks and penalties.

Card :: enum { None, Yellow, Red }

BOX_L, BOX_R :: 193.0, 478.0 // [S]
BOX_DEPTH :: 87.0 // [S]
PENALTY_SPOT :: 58.0 // from the goal line [S]

// Chance in 16 of a card for an ordinary foul, by the referee of the day;
// the published table for a three-minute match [S].
STRICTNESS := [16]int{4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 6, 7, 7, 8, 9, 10}

own_line :: proc(g: ^Game, team: int) -> f32 { return goal_y(g, 1 - team) }

in_own_box :: proc(g: ^Game, team: int, at: [2]f32) -> bool {
	return at.x >= BOX_L && at.x <= BOX_R && abs(at.y - own_line(g, team)) <= BOX_DEPTH
}

// A slide that meets the man. He goes down either way. The original calls it
// when the two face within one step of each other [S]; here also from the side
// and when it went through him, so only a fair block from the front is let go.
bring_down :: proc(g: ^Game, tackler, victim: int, through: bool) {
	t, v := &g.players[tackler], &g.players[victim]
	v.state, v.timer = .Down, 50 // [S]
	g.owner = -1
	turn := (t.facing - v.facing + 8) % 8
	if (through || turn <= 2 || turn >= 6) && dist2(v.pos, g.ball.pos) <= 800 do g.foul_by, g.foul_on = tackler, victim // [S]
}

// True when a slide would go through the man to reach the ball.
man_first :: proc(g: ^Game, tackler: int) -> bool {
	if g.owner < 0 || g.players[g.owner].team == g.players[tackler].team || g.players[g.owner].slot == 0 do return false
	p, o := &g.players[tackler], &g.players[g.owner]
	d := DIRS[p.facing]
	to_man, to_ball := linalg.dot(o.pos - p.pos, d), linalg.dot(g.ball.pos - p.pos, d)
	return to_man > 0 && to_man < to_ball - 2 && abs(linalg.cross(d, o.pos - p.pos)) < 5
}

whistle :: proc(g: ^Game) {
	by, on := g.foul_by, g.foul_on
	g.foul_by = -1
	p := &g.players[by]
	at := g.players[on].pos
	at.x = clamp(at.x, X0 + 4, X1 - 4)
	at.y = clamp(at.y, Y0 + 4, Y1 - 4)
	penalty := in_own_box(g, p.team, at)

	// Last man: nobody else of his side between the foul and their goal.
	last := !penalty
	line := own_line(g, p.team)
	for i in p.team * 11 + 1 ..< p.team * 11 + 11 {
		if i != by && g.players[i].state != .Off && abs(g.players[i].pos.y - line) < abs(at.y - line) do last = false
	}
	card := Card.None
	if last do card = .Yellow if rnd(g, 8) == 0 else .Red // [S]
	else if rnd(g, 16) < STRICTNESS[g.referee] do card = .Red if rnd(g, 8) == 0 else .Yellow // [S]
	if card == .Yellow && p.booked do card = .Red
	if card == .Yellow do p.booked = true

	g.fouls[p.team] += 1
	if penalty do at = {CX, line + (PENALTY_SPOT if line == Y0 else -PENALTY_SPOT)}
	begin_restart(g, .Penalty if penalty else .Free_Kick, 1 - p.team, at)
	g.card, g.card_for = card, by
	if card == .Red do p.sent_off = true // he leaves when play restarts
}

send_off :: proc(g: ^Game) {
	for &p in g.players do if p.sent_off && p.state != .Off {
		p.state = .Off
		p.pos = {-1000, -1000}
		p.dest = p.pos
	}
	g.card = .None
}

// Everyone but the taker and the keeper waits outside the box and its arc.
clear_box :: proc(g: ^Game, team: int) {
	line := goal_y(g, team)
	side: f32 = 1 if line == Y0 else -1
	for &p, i in g.players {
		if p.slot == 0 {
			if p.team != team do p.dest = {CX, line + side * 4}
			continue
		}
		if i == g.taker || p.state == .Off do continue
		if abs(p.dest.y - line) < 116 do p.dest.y = line + side * (112 + f32(p.slot % 3) * 9)
	}
}

// The keeper guesses as the penalty is struck: left, right or stay.
penalty_dive :: proc(g: ^Game, p: ^Player) {
	g.penalty = false
	side := f32(rnd(g, 3) - 1)
	if side == 0 do return
	p.state, p.timer, p.won = .Dive, 75, true
	p.vel = {side * 3, 0}
	p.z = 3
	p.facing = 2 if side > 0 else 6
}

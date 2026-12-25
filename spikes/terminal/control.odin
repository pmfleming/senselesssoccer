package main

import "core:math/linalg"

// One team's turn: which player is in control, and what the stick and button
// make him do. The computer and a person go through the same code.

Button :: enum { None, Pressed, Tap, Kick }

// Up to 4 held updates then release is a tap, the 5th is a kick [S].
read_button :: proc(t: ^Team, fire: bool) -> Button {
	was := t.held
	t.held = 0 if !fire else was + 1 if was >= 0 else was
	switch {
	case !fire && was > 0: return .Tap
	case t.held == 1: return .Pressed
	case t.held >= 5: return .Kick
	}
	return .None
}

team_turn :: proc(g: ^Game, team: int, human: Input) {
	t := &g.teams[team]
	if g.phase == .Play do pick_controlled(g, team, human.fire)
	in_ := ai_input(g, team) if t.cpu else human
	if g.ball.by_team == team && g.phase == .Play do aftertouch(&g.ball, in_.dir)
	button := read_button(t, in_.fire)
	t.buffer = max(t.buffer - 1, 0)
	if g.phase == .Restart && team == g.players[g.taker].team {
		take_restart(g, t, in_, button)
		return
	}
	if g.phase != .Play do return
	hold_shape(g, team)
	press(g, team)
	c := &g.players[t.controlled]
	if c.state != .Normal do return
	if g.owner == t.controlled do on_ball(g, t, c, in_, button)
	else do off_ball(g, t, c, in_, button)
}

on_ball :: proc(g: ^Game, t: ^Team, c: ^Player, in_: Input, button: Button) {
	// Between pressing and releasing he shields the ball, so a pass cannot be
	// stolen by a brush of the shoulder half way through the button press.
	if t.held > 0 && t.held <= 5 do g.owner_lock = max(g.owner_lock, 4)
	if button == .Kick || button == .Tap || t.buffer > 0 {
		if in_.dir >= 0 do c.facing = in_.dir
		t.buffer = 0
		t.held = -1 if in_.fire else 0
		if button == .Kick do do_kick(g, t.controlled)
		else do do_pass(g, t.controlled)
	} else if t.held > 0 {
		// Button down: the stick aims the kick, he runs on as he was.
		steer(c, c.facing if c.moving else -1)
	} else {
		steer(c, in_.dir)
	}
}

off_ball :: proc(g: ^Game, t: ^Team, c: ^Player, in_: Input, button: Button) {
	b := &g.ball
	near := dist2(c.pos, b.pos) <= 2450 // [S]
	if button == .Tap do t.buffer = 8 // pressed early: play it first time
	if button == .Pressed && near && b.by != t.controlled {
		// No direction held: go for the ball rather than ignore the press.
		dir := in_.dir if in_.dir >= 0 else dir_of(b.pos - c.pos)
		high := b.z > 8 && b.z < 22
		if high || theirs(g, c.team) || g.owner < 0 && b.by_team != c.team {
			lunge(g, t.controlled, .Header if high else .Slide, dir)
			t.held = -1
			return
		}
		// Otherwise it is our ball on its way: keep the press for a first-time pass or kick.
	}
	steer(c, in_.dir)
	if in_.dir < 0 || !near || g.owner >= 0 do return
	// Invisible help: nearly heading for a close loose ball, so go to it [S].
	q := intercept(g, c)
	if l := linalg.length(q - c.pos); l > 1 && linalg.dot(q - c.pos, DIRS[in_.dir]) / l > 0.9239 do c.dest = q
}

steer :: proc(c: ^Player, dir: int) {
	c.dest = c.pos + DIRS[dir] * 1000 if dir >= 0 else c.pos
}

pick_controlled :: proc(g: ^Game, team: int, fire: bool) {
	t := &g.teams[team]
	t.switch_lock = max(t.switch_lock - 1, 0)
	if g.owner >= 0 && g.players[g.owner].team == team {
		t.controlled = g.owner
		return
	}
	if stays_in_control(g, team, fire) do return
	best, bd := t.controlled, f32(1e9)
	for &p, j in g.players[team * 11 + 1:][:10] {
		i := team * 11 + 1 + j
		if p.state != .Normal || i == t.receiver do continue
		d := dist2(p.pos, intercept(g, &p))
		if i == t.controlled do d *= 0.6 // hysteresis
		if d < bd { best, bd = i, d }
	}
	if best != t.controlled do t.controlled, t.switch_lock = best, 12
}

stays_in_control :: proc(g: ^Game, team: int, fire: bool) -> bool {
	t, b := &g.teams[team], &g.ball
	if b.by_team == team && b.kind != .None && t.receiver < 0 do return true // still steering my kick
	p := &g.players[t.controlled]
	if p.state != .Normal || p.slot == 0 do return false
	d := dist2(p.pos, b.pos)
	// Never swap players under a pressed button: the tackle is his.
	if fire && d <= 2450 || t.switch_lock > 0 || reading(g, team) do return true
	// While they dribble the same man stays on it, unless he is out of it [S].
	return g.owner >= 0 && d <= 3200
}

// Formation: one player re-thinks per turn [S], so the block glides. The man a
// pass is meant for goes to meet it.
hold_shape :: proc(g: ^Game, team: int) {
	t := &g.teams[team]
	t.idle_slot = t.idle_slot % 10 + 1
	i := team * 11 + t.idle_slot
	if i != t.controlled && i != t.receiver do g.players[i].dest = shape_target(g, &g.players[i], landing(g))
	if t.receiver < 0 do return
	r := &g.players[t.receiver]
	if g.owner >= 0 || r.state != .Normal || g.ball.by_team != team do t.receiver = -1
	else do r.dest = intercept(g, r)
}

// Second player closing the ball down; how readily is the clubs' difference.
press :: proc(g: ^Game, team: int) {
	if !theirs(g, team) do return
	t := &g.teams[team]
	b := to_team(g, team, g.ball.pos)
	far := dist2(g.players[t.controlled].pos, g.ball.pos) > 3200 // [S]
	if !far && b.y <= TEAMS[team].press_line && b.y >= 0.25 do return
	best: ^Player
	bd := f32(110 * 110)
	for &p, i in g.players[team * 11 + 1:][:10] {
		if team * 11 + 1 + i == t.controlled || p.state != .Normal do continue
		if d := dist2(p.pos, g.ball.pos); d < bd { best, bd = &p, d }
	}
	if best != nil do best.dest = intercept(g, best)
}

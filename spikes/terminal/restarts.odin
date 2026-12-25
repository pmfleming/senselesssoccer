package main

import "core:math/linalg"

// Kick-offs, throw-ins, corners, goal kicks, free kicks and penalties.

begin_restart :: proc(g: ^Game, kind: Restart, team: int, at: [2]f32) {
	g.ball = {pos = at, dest = at, z = 5 if kind == .Keeper else 0, by = g.ball.by, by_team = g.ball.by_team}
	g.phase, g.restart, g.timer = .Restart, kind, 0
	g.owner, g.poss = -1, team
	g.taker = pick_taker(g, kind, team, at)
	for &t in g.teams { t.receiver = -1; t.held = -1 }
	g.teams[team].controlled = g.taker
	for &p, i in g.players {
		if p.state == .Off do continue
		if kind != .Keeper {
			// A man brought down stays down while the referee deals with it.
			if p.state != .Down || kind != .Free_Kick && kind != .Penalty do p.state = .Normal
			p.lock, p.z = 0, 0
		}
		p.dest = at if i == g.taker else restart_place(g, &p, kind, team, at)
	}
	g.players[g.taker].facing = (0 if g.teams[team].up else 4) if kind != .Throw_In && kind != .Corner else 2 if at.x < CX else 6
	if kind == .Penalty do clear_box(g, team)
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

pick_taker :: proc(g: ^Game, kind: Restart, team: int, at: [2]f32) -> int {
	base := team * 11
	taker := g.taker
	switch kind {
	case .Goal_Kick, .Keeper: taker = base
	case .Kick_Off, .Penalty:
		taker = base + 10
		for g.players[taker].sent_off do taker -= 1
	case .Throw_In, .Corner, .Free_Kick:
		best := f32(1e9)
		for p, i in g.players[base + 1:][:10] {
			if p.sent_off || p.state == .Down do continue
			if d := dist2(p.pos, at); d < best { best = d; taker = base + 1 + i }
		}
	}
	return taker
}

// Where everyone but the taker waits.
restart_place :: proc(g: ^Game, p: ^Player, kind: Restart, team: int, at: [2]f32) -> [2]f32 {
	ours := p.team == team
	place := keeper_home(g, p) if p.slot == 0 else shape_target(g, p, {CX, CY} if kind == .Goal_Kick || kind == .Keeper else at)
	if p.slot > 0 && kind == .Kick_Off do return kick_off_place(g, p, place, at, ours)
	if kind == .Corner && (p.slot >= 5 || ours && p.slot == 3) { // fill the box
		x, y := f32(p.slot - 5) * 22 - 50, f32(30 + (p.slot * 37) % 60)
		place = {CX + x + (6 if ours else -5), Y0 + y if at.y < CY else Y1 - y}
	}
	if !ours && kind != .Kick_Off && dist2(place, at) < 60 * 60 { // keep the distance
		v := place - at
		place = at + linalg.normalize(v if v != {} else {0, 1}) * 60
	}
	return place
}

kick_off_place :: proc(g: ^Game, p: ^Player, place, at: [2]f32, ours: bool) -> [2]f32 {
	if ours && p.slot == 8 do return to_world(g, p.team, {0.10, 0.49})
	s := to_team(g, p.team, place)
	s.y = min(s.y * 0.9, 0.47)
	own_half := to_world(g, p.team, s)
	if !ours && dist2(own_half, at) < 70 * 70 do return to_world(g, p.team, {s.x, 0.385}) // out of the circle
	return own_half
}

legal_restart_dir :: proc(g: ^Game, dir: int) -> bool {
	v, at := DIRS[dir], g.ball.pos
	infield := v * ([2]f32{CX, CY} - at) // positive is towards the middle
	along_or_out := at.x < X0 + 10 && v.x < 0.1 || at.x > X1 - 10 && v.x > -0.1
	switch g.restart {
	case .Free_Kick: return true
	case .Penalty: return v.y * (goal_y(g, g.players[g.taker].team) - at.y) > 0
	case .Goal_Kick, .Keeper: return !along_or_out && infield.y >= 0
	case .Corner: return infield.x >= 0 && infield.y > 0 if along_or_out else infield.y >= 0
	case .Kick_Off, .Throw_In: return !along_or_out
	}
	return true
}

take_restart :: proc(g: ^Game, t: ^Team, in_: Input, button: Button) {
	p := &g.players[g.taker]
	if in_.dir >= 0 && legal_restart_dir(g, in_.dir) do p.facing = in_.dir
	wait := 90 if g.restart == .Penalty else 60 if g.restart == .Free_Kick else 25
	if dist2(p.pos, p.dest) >= 4 || g.timer <= wait { // not there yet
		if !in_.fire do t.held = 0
		return
	}
	if button != .Tap && button != .Kick && g.timer <= 500 do return // [S] anti-stall
	t.held = -1 if in_.fire else 0
	throw := g.restart == .Throw_In
	if g.restart == .Keeper || g.restart == .Goal_Kick do g.ball.pos = p.pos + DIRS[p.facing] * 6
	if (button == .Kick || g.restart == .Penalty) && !throw do do_kick(g, g.taker)
	else do do_pass(g, g.taker)
	if throw do g.ball.z, g.ball.vz = 10, 0.4
	p.lock = 40
}

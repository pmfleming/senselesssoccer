package main

// The match: one step of everything, goals, throw-ins, the clock and the camera.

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

predict_ball :: proc(g: ^Game) {
	b := g.ball
	for i in 0 ..< len(g.pred) * 4 {
		if i % 4 == 0 do g.pred[i / 4] = {b.pos.x, b.pos.y, b.z}
		step_ball_motion(&b)
	}
}

game_step :: proc(g: ^Game, human: [2]Input) {
	g.tick += 1
	for &a in g.event_age do a += 1
	predict_ball(g)
	run_clock(g)

	team := g.tick & 1
	team_turn(g, team, human[team])
	// The other team is between turns; a person's stick still steers at once.
	if t := &g.teams[1 - team]; g.phase == .Play && !t.cpu && t.held <= 0 && g.owner >= 0 {
		c := &g.players[t.controlled]
		if d := human[1 - team].dir; c.state == .Normal && d >= 0 do steer(c, d)
	}
	update_ball(g)
	update_keeper(g, 0)
	update_keeper(g, 11)
	move_players(g)
	if g.foul_by >= 0 && g.phase == .Play do whistle(g)
	g.foul_by = -1
	if g.phase == .Play do update_possession(g)
	move_camera(g)
}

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

run_clock :: proc(g: ^Game) {
	switch g.phase {
	case .Full_Time:
	case .Restart: g.timer += 1
	case .Goal, .Half_Time:
		g.timer -= 1
		if g.timer > 0 do return
		kicks_off := 1 - g.scored_by
		if g.phase == .Half_Time {
			g.half, kicks_off = 2, 1
			for &t in g.teams do t.up = !t.up
		}
		begin_restart(g, .Kick_Off, kicks_off, {CX, CY})
	case .Play: // [S]
		g.clock_acc -= g.rate
		if g.clock_acc >= 0 do return
		g.clock_acc += 49
		g.seconds += 1
		if g.seconds % (45 * 60) == 0 {
			g.phase = .Half_Time if g.half == 1 else .Full_Time
			g.timer, g.owner = 150, -1
		}
	}
}

// Lead of up to 40 in the ball's direction, error/16, max 5 [S].
move_camera :: proc(g: ^Game) {
	v := g.ball.dest - g.ball.pos if g.ball.speed > 100 else {}
	for a in 0 ..< 2 {
		want: f32 = 40 if v[a] > 60 else -40 if v[a] < -60 else 0
		g.lead[a] += clamp(want - g.lead[a], -2, 2)
		g.cam[a] += clamp((g.ball.pos[a] + g.lead[a] - g.cam[a]) / 16, -5, 5)
	}
}

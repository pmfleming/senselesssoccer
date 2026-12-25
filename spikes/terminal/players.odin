package main

import "core:math"
import "core:math/linalg"

// Running, sliding and heading, and who has the ball.

// Commits a player to a slide or a header [S].
lunge :: proc(g: ^Game, i: int, state: State, dir: int) {
	p := &g.players[i]
	slide := state == .Slide
	p.state, p.facing, p.won = state, dir, false
	p.speed = 1792 if slide else 2048
	p.timer = 50 - data(p).skills.tackling * 3 if slide else 30 // up quicker with skill
	note(g, p.team, .Slide if slide else .Header, i)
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
	for &p, i in g.players {
		if p.state == .Off do continue
		p.lock = max(p.lock - 1, 0)
		p.timer = max(p.timer - 1, 0)
		p.moving = false
		#partial switch p.state {
		case .Normal: run(g, &p, i)
		case .Slide:
			p.pos += DIRS[p.facing] * (p.speed / TURN)
			if !p.won && p.speed >= 512 && g.ball.z <= 8 && g.phase == .Play do slide_contact(g, &p, i)
			p.speed = max(0, p.speed - 96) // [S]
		case .Header:
			p.pos += DIRS[p.facing] * (p.speed / TURN)
			p.z = 5 * math.sin(f32(p.timer) / 30 * math.PI)
			if !p.won && g.phase == .Play do header_contact(g, &p, i)
			p.speed = max(0, p.speed - 72) // [S]
		case .Dive:
			p.pos += p.vel
			p.vel *= 0.9
			p.z = max(0, p.z - 0.25)
		}
		if p.state != .Normal && p.timer == 0 do p.state, p.z = .Normal, 0
		p.pos = {clamp(p.pos.x, 60, 612), clamp(p.pos.y, 112, 786)}
	}
}

run :: proc(g: ^Game, p: ^Player, i: int) {
	d := p.dest - p.pos
	l := linalg.length(d)
	p.speed = run_speed(g, p, i)
	if l > 0.5 {
		p.pos += d / l * min(p.speed / TURN, l)
		p.moving = true
		if l > 3 do p.facing = dir_of(d)
	} else if g.phase != .Restart || i != g.taker {
		p.facing = dir_of(g.ball.pos - p.pos)
	}
}

slide_contact :: proc(g: ^Game, p: ^Player, i: int) {
	b := &g.ball
	through := man_first(g, i)
	if !through && dist2(p.pos + DIRS[p.facing] * 4, b.pos) <= 72 {
		// Ball comes away at 125% of the slide, 100% for the computer [S].
		launch(g, i, b.pos + DIRS[p.facing] * 1000, p.speed * (1 if g.teams[p.team].cpu else 1.25), 0, .Pass, p.facing)
		g.teams[p.team].receiver = -1
		p.won = true
		p.speed *= 0.5
		note(g, p.team, .Tackle_Won, i)
	} else if theirs(g, p.team) && dist2(p.pos, g.players[g.owner].pos) <= 32 {
		bring_down(g, i, through)
	}
}

header_contact :: proc(g: ^Game, p: ^Player, i: int) {
	b := &g.ball
	if b.z < 5 || b.z > 19 || dist2(p.pos, b.pos) > 100 do return
	launch(g, i, b.pos + DIRS[p.facing] * 1000, p.speed * 1.25, 0.625, .Pass, p.facing) // [S]
	if to_team(g, p.team, p.pos).y > 0.8 do g.shots[p.team] += 1
	g.teams[p.team].receiver = -1
	p.won = true
}

// Has the other side got the ball at its feet?
theirs :: proc(g: ^Game, team: int) -> bool { return g.owner >= 0 && g.players[g.owner].team != team }

// The dribble is loose, so the ball may run this far (squared) before it
// counts as lost. Pressing the button inside this range still plays it.
KEEP_RANGE :: 324

// Chance in 32 of taking the ball off a man face to face, and how long a
// defender who tried and failed is out of it.
CONTEST :: 8
BEATEN :: 30

update_possession :: proc(g: ^Game) {
	b := &g.ball
	if g.owner_lock > 0 do g.owner_lock -= 1
	if g.owner >= 0 {
		o := &g.players[g.owner]
		if o.state != .Normal || dist2(o.pos, b.pos) > KEEP_RANGE do g.owner = -1
	}
	if b.z < 8 { // [S] so a rising shot clears the defenders' feet
		for &p, i in g.players do if can_touch(g, &p, i) && (g.owner < 0 || wins_contest(g, &p)) {
			gain_ball(g, i)
			break
		}
	}
	if g.owner >= 0 do dribble(g, &g.players[g.owner])
}

// Only the player in control and the man a pass is meant for play the ball; it
// runs past everyone else [S].
can_touch :: proc(g: ^Game, p: ^Player, i: int) -> bool {
	t := &g.teams[p.team]
	if i != t.controlled && i != t.receiver || i == g.owner do return false
	return p.slot > 0 && p.lock == 0 && p.state == .Normal && dist2(p.pos, g.ball.pos) <= 32 // [S]
}

wins_contest :: proc(g: ^Game, p: ^Player) -> bool {
	o := &g.players[g.owner]
	if o.team == p.team || g.owner_lock > 0 do return false
	// His body shields it: nobody takes it through his back.
	if linalg.dot(p.pos - o.pos, DIRS[o.facing]) < 1 do return false
	a, c := data(p).skills, data(o).skills
	better := (a.tackling + a.control) / 2 - (c.tackling + c.control) / 2
	g.owner_lock = 24
	if rnd(g, 32) < CONTEST + better do return true
	p.lock = BEATEN // he went for it and missed: go past him
	return false
}

gain_ball :: proc(g: ^Game, i: int) {
	team := g.players[i].team
	g.owner_lock = max(g.owner_lock, 24) // 12 updates to do something with it [S]
	g.owner, g.poss = i, team
	g.ball.kind, g.ball.by, g.ball.by_team = .None, i, team
	t := &g.teams[team]
	t.controlled, t.receiver, t.switch_lock = i, -1, 25 // [S] promoted on first touch
	t.ai_timer = 0
}

dribble :: proc(g: ^Game, o: ^Player) {
	b := &g.ball
	control := data(o).skills.control
	// Better control gathers a ball that has run further on a turn.
	if dist2(o.pos, b.pos) > 72 + f32(control) * 12 || b.z > 12 do return
	if !o.moving {
		b.speed = 0
		b.pos += (o.pos + DIRS[o.facing] * 4 - b.pos) * 0.3
		return
	}
	to_feet := o.pos + DIRS[o.facing] * 5 - b.pos
	if gap := linalg.length(to_feet); gap > 5 {
		// Off his line after a turn: hook it back in front of him.
		b.dest = b.pos + to_feet / gap * 1000
		b.speed = o.speed + min(gap * 0.35, 3) * TURN
	} else {
		b.dest = o.pos + DIRS[o.facing] * 1000
		b.speed = o.speed // [S] roughly his own speed, plus a push that shrinks with control
		if g.tick & 2 != 0 do b.speed += CONTROL_PUSH[control]
	}
	if b.z > 0 do b.vz = min(b.vz, 0)
}

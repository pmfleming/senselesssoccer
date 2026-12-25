package main

import "core:fmt"

// Plays Liverpool the way a person would, through the same stick and button,
// and reports what each press of the button led to. A press that does nothing
// is a fault, whatever the unit tests say.

Press_Kind :: enum { On_Ball_Tap, On_Ball_Hold, Tackle }

Feel :: struct {
	presses, dead: [Press_Kind]int,
	delay:         [Press_Kind]int, // frames from press to effect, summed
	reached:       int, // passes first touched by a team-mate
	lost:          int, // passes first touched by the other side
	slides, won: int,
	spells, spell_frames: int, // possession by the human's controlled player
	lost_touch:    int, // dribble ended with nobody taking the ball
	goals, against: int,
	fouls: [2]int,
}

feel_report :: proc(matches: int) {
	g := new(Game)
	defer free(g)
	f: Feel
	why: map[string]int
	defer delete(why)
	for m in 0 ..< matches {
		game_init(g, u32(m * 6151 + 11), 3)
		g.teams[1].cpu = true
		wait, press_left, since := 10, 0, 0
		kind: Press_Kind
		pending := false
		who := -1
		dir := -1
		pass_open := false
		was_owner := -1
		for g.phase != .Full_Time {
			t := &g.teams[0]
			c := &g.players[t.controlled]
			b := &g.ball
			on_ball := g.owner == t.controlled
			fire := press_left > 0
			if g.tick % 8 == 0 && press_left == 0 { // a person re-aims about six times a second
				target := [2]f32{CX, goal_y(g, 0)} if on_ball else b.pos
				dir = dir_of(target - c.pos) if dist2(target, c.pos) > 9 else -1
			}
			if press_left > 0 do press_left -= 1
			else if wait > 0 do wait -= 1
			else if g.phase == .Restart {
				if g.players[g.taker].team == 0 && g.timer > 40 { press_left = 5; wait = 30 }
			} else if g.phase == .Play && !pending {
				near_goal := dist2(b.pos, {CX, goal_y(g, 0)}) < 150 * 150
				if on_ball {
					kind = .On_Ball_Hold if near_goal else .On_Ball_Tap
					press_left = 16 if near_goal else 5 // 0.3 s and 0.1 s
					if !near_goal { // look for someone open, forward for preference
						best := f32(-1e9)
						for k in 0 ..< 8 {
							to := pass_target(g, t.controlled, k)
							if to < 0 || lane_blocked(g, 0, b.pos, g.players[to].pos) do continue
							s := (goal_y(g, 0) - b.pos.y) * DIRS[k].y
							if s > best { best = s; dir = k }
						}
					}
				} else if g.owner >= 11 && c.state == .Normal && dist2(c.pos, b.pos) < 35 * 35 {
					kind = .Tackle
					press_left = 5
				}
				if press_left > 0 {
					f.presses[kind] += 1
					pending, since, who = true, 0, t.controlled
					wait = 25 + rnd(g, 30)
				}
			}

			by, launched := b.by, b.kind
			game_step(g, {{dir, fire}, {-1, false}})
			if pending {
				since += 1
				done := false
				if kind == .Tackle {
					done = g.event_age[0] <= 1 && (g.event[0] == .Slide || g.event[0] == .Tackle_Won || g.event[0] == .Header)
					if done do f.slides += 1
				} else {
					done = b.kind != .None && b.by_team == 0 && b.after <= 1 && (launched == .None || by != b.by)
					if done && kind == .On_Ball_Tap do pass_open = true
				}
				if done { f.delay[kind] += since; pending = false }
				else if since > 30 || g.phase != .Play {
					f.dead[kind] += 1; pending = false
					cause := "still on the ball"
					switch {
					case g.phase != .Play: cause = "play stopped"
					case g.players[who].state == .Down: cause = "brought down"
					case g.owner >= 11: cause = "dispossessed"
					case g.owner < 0: cause = fmt.tprintf("loose, last touch %s, i=%v", "us" if b.by_team == 0 else "them", b.kind)
					case g.owner != who: cause = "team-mate has it"
					}
					why[fmt.tprintf("%v: %s", kind, cause)] += 1
				}
			}
			if g.event[0] == .Tackle_Won && g.event_age[0] == 0 do f.won += 1
			if pass_open && g.owner >= 0 {
				if g.owner < 11 do f.reached += 1
				else do f.lost += 1
				pass_open = false
			}
			if g.phase != .Play do pass_open = false
			if g.owner >= 0 && g.owner < 11 do f.spell_frames += 1
			if was_owner < 0 && g.owner >= 0 && g.owner < 11 do f.spells += 1
			if was_owner >= 0 && was_owner < 11 && g.owner < 0 && b.kind == .None && g.phase == .Play do f.lost_touch += 1
			was_owner = g.owner
		}
		f.fouls += g.fouls; f.goals += t_score(g, 0); f.against += t_score(g, 1)
	}
	n := f64(matches)
	for k in Press_Kind {
		p := f64(max(f.presses[k], 1))
		fmt.printfln("%-13s %5.1f per match   dead %4.0f%%   press to effect %3.0f ms", fmt.tprint(k), f64(f.presses[k]) / n, 100 * f64(f.dead[k]) / p, 20 * f64(f.delay[k]) / max(p - f64(f.dead[k]), 1))
	}
	for k, v in why do fmt.printfln("    %-60s %d", k, v)
	fmt.printfln("passes reaching a team-mate %d, intercepted %d", f.reached, f.lost)
	fmt.printfln("slides %d, won the ball %d", f.slides, f.won)
	fmt.printfln("possession spells %.1f per match, mean %.2f s, ended with the ball just running away %.1f", f64(f.spells) / n, f64(f.spell_frames) / f64(max(f.spells, 1)) / HZ, f64(f.lost_touch) / n)
	fmt.printfln("fouls by the player %.2f, by the computer %.2f per match", f64(f.fouls[0]) / n, f64(f.fouls[1]) / n)
	fmt.printfln("goals for %.2f, against %.2f", f64(f.goals) / n, f64(f.against) / n)
}

t_score :: proc(g: ^Game, team: int) -> int { return g.teams[team].score }

package main

import "core:fmt"
import "core:math"
import "core:math/linalg"

// A person who never passes: dribbles for goal round whoever is in the way,
// then shoots. Shows how long the ball can be kept and whether shots go in.

Run_End :: enum { Shot, Slid, Robbed, Ran_Away, Out }
Shot_End :: enum { Goal, Saved, Wide, Blocked }

solo_report :: proc(matches: int) {
	g := new(Game)
	defer free(g)
	ends: [Run_End]int
	shot_ends: [Shot_End]int
	runs, run_frames, long_runs, goals, against, fouled := 0, 0, 0, 0, 0, 0
	gained: f32
	for m in 0 ..< matches {
		game_init(g, u32(m * 7919 + 3), 3)
		g.teams[1].cpu = true
		dir, hold, start := -1, 0, 0
		from: [2]f32
		mine, shooting := false, false
		for g.phase != .Full_Time && g.tick < 40000 {
			t := &g.teams[0]
			c := &g.players[t.controlled]
			b := &g.ball
			goal := [2]f32{CX, goal_y(g, 0)}
			on_ball := g.owner == t.controlled
			fire := hold > 0
			if hold > 0 do hold -= 1
			if g.phase == .Restart {
				if g.players[g.taker].team == 0 && g.timer > 40 && g.timer % 40 == 0 do hold = 5
				dir = -1
			} else if on_ball && !fire && linalg.length(b.pos - goal) < 135 && abs(b.pos.x - CX) < 110 {
				keeper := g.players[11].pos.x
				away := f32(1 if keeper < CX else -1) // the open side
				dir = dir_of(goal + {away * 60, 0} - b.pos) // aims for the open corner
				hold = 12
				fire = true
			} else if shooting && b.kind == .Kick && b.after < 10 {
				// Keeps the stick where it was: no clever bending.
			} else if g.tick % 8 == 0 && !fire { // re-aims about six times a second
				if !on_ball {
					q := intercept(g, c)
					dir = dir_of(q - c.pos) if dist2(q, c.pos) > 9 else -1
				} else {
					best := f32(-1e9)
					for q in 0 ..< 8 {
						at := c.pos + DIRS[q] * 30
						s := linalg.dot(DIRS[q], linalg.normalize(goal - c.pos)) * 40
						if at.x < X0 + 10 || at.x > X1 - 10 || at.y < Y0 + 5 || at.y > Y1 - 5 do s -= 200
						for i in 12 ..< 22 do s -= max(0, 34 - linalg.length(g.players[i].pos - at)) * 1.5
						if s > best { best = s; dir = q }
					}
				}
			}
			was_shots := g.shots[0]
			cpu_slide := false
			game_step(g, {{dir, fire}, {-1, false}})
			cpu_slide = g.event[1] == .Tackle_Won && g.event_age[1] <= 1
			if g.shots[0] > was_shots do shooting = true
			if shooting {
				end: Shot_End
				done := true
				switch {
				case g.phase == .Goal: end = .Goal
				case g.phase == .Restart && g.restart == .Keeper: end = .Saved
				case g.phase == .Restart: end = .Wide if b.by_team == 0 || g.restart == .Goal_Kick else .Saved
				case b.by == 11 || b.by == 0: end = .Saved
				case g.owner >= 0 || b.by_team == 1: end = .Blocked
				case: done = false
				}
				if done { shot_ends[end] += 1; shooting = false }
			}
			now := g.owner >= 0 && g.owner < 11 && g.phase == .Play
			if now && !mine { mine = true; start = g.tick; from = b.pos }
			if mine && !now {
				mine = false
				n := g.tick - start
				runs += 1
				run_frames += n
				long_runs += 1 if n > 100 else 0
				gained += math.abs(from.y - goal.y) - math.abs(b.pos.y - goal.y)
				end := Run_End.Ran_Away
				switch {
				case shooting || b.kind != .None && b.by_team == 0: end = .Shot
				case g.phase != .Play: end = .Out
				case cpu_slide || g.players[t.controlled].state == .Down: end = .Slid
				case g.owner >= 11: end = .Robbed
				}
				ends[end] += 1
			}
		}
		fouled += g.fouls[1]
		goals += g.teams[0].score
		against += g.teams[1].score
	}
	n, r := f64(matches), f64(max(runs, 1))
	fmt.printfln("runs %.1f per match, mean %.2f s, over 2 s %.0f%%, ground gained %.0f px", r / n, f64(run_frames) / r / HZ, 100 * f64(long_runs) / r, f64(gained) / r)
	for e in Run_End do fmt.printf("  %v %.0f%%", e, 100 * f64(ends[e]) / r)
	total := 0
	for v in shot_ends do total += v
	fmt.printfln("\nshots %.1f per match", f64(total) / n)
	for e in Shot_End do fmt.printf("  %v %.0f%%", e, 100 * f64(shot_ends[e]) / f64(max(total, 1)))
	fmt.printfln("\nfouled %.2f per match, goals for %.2f, against %.2f", f64(fouled) / n, f64(goals) / n, f64(against) / n)
}

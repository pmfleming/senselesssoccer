package main

import "core:fmt"

// What becomes of each shot, computer v computer. Used to tune keeper and aim.
shot_report :: proc(matches: int) {
	g := new(Game)
	NONE := [2]Input{{-1, false}, {-1, false}}
	fate: map[string]int
	defer delete(fate)
	total, touches := 0, 0
	for m in 0 ..< matches {
		game_init(g, u32(m * 104729 + 3), 3)
		g.teams[0].cpu, g.teams[1].cpu = true, true
		last, open := 0, false
		for g.phase != .Full_Time {
			game_step(g, NONE)
			n := g.shots[0] + g.shots[1]
			if open {
				what := ""
				k := g.ball.by
				switch {
				case g.phase == .Goal: what = "goal"
				case g.phase == .Restart && g.restart == .Keeper: what = "caught"
				case g.phase == .Restart: what = fmt.tprint("out:", g.restart)
				case n == last && k % 11 == 0: what = "parried"
				case g.owner >= 0: what = "blocked or collected"
				}
				if what != "" { fate[what] += 1; open = false }
			}
			if n > last { last = n; open = true; total += 1 }
			if g.owner >= 0 && to_team(g, g.players[g.owner].team, g.ball.pos).y > 0.8 do touches += 1
		}
	}
	fmt.println("shots", total, "frames on the ball in the last fifth per match", touches / matches)
	for k, v in fate do fmt.printfln("  %-24s %4d  %.0f%%", k, v, 100 * f64(v) / f64(total))
}

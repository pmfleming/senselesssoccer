package main

import oplens "../../tools/performance-lens/probe"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:time"

// Speed measurements, for the performance lens and by hand.

// Frames as fast as the terminal takes them, each waited for.
bench :: proc(s: ^Session) -> string {
	ms: [500]f64
	for &v in ms {
		oplens.frame()
		step(s)
		start := time.tick_now()
		show_frame(s)
		oplens.phase(.Consume)
		for s.t.acks < s.drawn && time.tick_since(start) < 5 * time.Second {
			term_wait(s.t, 5 * time.Millisecond)
			term_flush(s.t)
			term_read(s.t)
		}
		v = time.duration_milliseconds(time.tick_since(start))
	}
	n := f64(len(ms))
	mean := math.sum(ms[:]) / n
	slice.sort(ms[:])
	return fmt.aprintf("%v %dx%d px in %dx%d cells: %.0f kB/frame, own work %.2f ms, round trip mean %.2f p50 %.2f p99 %.2f max %.2f ms => %.0f fps\n", s.enc.mode, s.pic.w, s.pic.h, s.t.cols, s.t.rows, f64(s.bytes) / 1024 / n, time.duration_milliseconds(s.work) / n, mean, ms[250], ms[495], ms[499], 1000 / mean)
}

// Computer v computer, one match after another, with nothing drawn. The digest
// tells whether two builds play the same.
bench_simulation :: proc(o: Options) {
	BATCH :: 50
	g := new(Game)
	game_init(g, o.seed, o.minutes)
	for _ in 0 ..< o.bench_sim / BATCH {
		oplens.frame()
		oplens.phase(.Simulate)
		for _ in 0 ..< BATCH {
			if g.phase == .Full_Time do game_init(g, g.rng, o.minutes)
			g.teams[0].cpu, g.teams[1].cpu = true, true
			game_step(g, {IDLE, IDLE})
		}
		oplens.steps(BATCH)
		oplens.phase(.Other)
		oplens.digest(&g.rng)
		oplens.digest(&g.ball.pos)
		for &p in g.players do oplens.digest(&p.pos)
	}
}

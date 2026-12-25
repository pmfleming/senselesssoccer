package main

import "core:fmt"
import "core:math"
import "core:slice"

// Software renderer: one pixel per original Amiga pixel, sixteen colours.
// Nothing is drawn over the play except the number above your player.

AMIGA_W :: 336 // the original's window on the pitch [S]
AMIGA_H :: 272

Frame :: struct {
	w, h:   int,
	px:     []Colour,
	ox, oy: int, // world coordinate of the top-left pixel
}

frame_resize :: proc(f: ^Frame, w, h: int) {
	if f.w == w && f.h == h do return
	delete(f.px)
	f.w, f.h = w, h
	f.px = make([]Colour, w * h)
}

plot :: #force_inline proc(f: ^Frame, x, y: int, c: Colour) { // world coordinates
	sx, sy := x - f.ox, y - f.oy
	if sx >= 0 && sy >= 0 && sx < f.w && sy < f.h do f.px[sy * f.w + sx] = c
}

rect :: proc(f: ^Frame, x0, y0, x1, y1: int, c: Colour) { // inclusive
	for y in max(y0, f.oy) ..= min(y1, f.oy + f.h - 1) {
		for x in max(x0, f.ox) ..= min(x1, f.ox + f.w - 1) do f.px[(y - f.oy) * f.w + x - f.ox] = c
	}
}

// Every other pixel, the way sixteen colours made half-tones.
mesh :: proc(f: ^Frame, x0, y0, x1, y1: int, c: Colour) {
	for y in max(y0, f.oy) ..= min(y1, f.oy + f.h - 1) {
		for x in max(x0, f.ox) ..= min(x1, f.ox + f.w - 1) do if (x + y) & 1 == 0 do f.px[(y - f.oy) * f.w + x - f.ox] = c
	}
}

two_tone :: proc(f: ^Frame, x0, y0, x1, y1: int, even, odd: Colour) {
	rect(f, x0, y0, x1, y1, odd)
	mesh(f, x0, y0, x1, y1, even)
}

box :: proc(f: ^Frame, x0, y0, x1, y1: int) {
	rect(f, x0, y0, x1, y0, .White); rect(f, x0, y1, x1, y1, .White)
	rect(f, x0, y0, x0, y1, .White); rect(f, x1, y0, x1, y1, .White)
}

arc :: proc(f: ^Frame, cx, cy, r: f32, inside: proc(x, y: int) -> bool) {
	n := int(r * 8)
	for i in 0 ..< n {
		a := f32(i) / f32(n) * math.TAU
		x, y := int(math.round(cx + r * math.cos(a))), int(math.round(cy + r * math.sin(a)))
		if inside == nil || inside(x, y) do plot(f, x, y, .White)
	}
}

hash :: #force_inline proc(x, y: int) -> u32 {
	h := u32(x) * 374761393 + u32(y) * 668265263
	h = (h ~ (h >> 13)) * 1274126177
	return h ~ (h >> 16)
}

// Grass: short slanting flecks, thicker in alternate mown strips. One 64 x 64
// tile, built once.
grass_tile: [64][64]Colour

build_grass :: proc() {
	for y in 0 ..< 64 do for x in 0 ..< 64 {
		n := hash((x + y) & 63, y / 2) % 16 // two pixels long, leaning left
		grass_tile[y][x] = .Fleck if n < (6 if x < 32 else 3) else .Grass
	}
}

// --------------------------------------------------------------- figures

figure_colour :: proc(ch: rune, p: ^Player) -> (Colour, bool) {
	t := &TEAMS[p.team]
	keeper := p.slot == 0
	switch ch {
	case 'h': return .Black, true
	case 's': return .Skin, true
	case 'd': return .Skin_Dark, true
	case 'S': return (.Yellow if p.team == 0 else .Cyan) if keeper else t.shirt, true
	case 'T': return .Black if keeper else t.shorts, true
	case 'k': return .Black if keeper else t.socks, true
	case 'b': return .Black, true
	}
	return .Black, false
}

draw_rows :: proc(f: ^Frame, p: ^Player, s: []string, x, y: int, mirror: bool) {
	for row, j in s {
		for ch, i in row {
			if c, ok := figure_colour(ch, p); ok do plot(f, x + (len(row) - 1 - i if mirror else i), y + j, c)
		}
	}
}

// Everything standing throws its shadow down and to the right.
cast_shadow :: proc(f: ^Frame, x, y: int) {
	rect(f, x + 1, y, x + 4, y, .Shadow)
	rect(f, x + 2, y + 1, x + 7, y + 1, .Shadow)
	rect(f, x + 5, y + 2, x + 7, y + 2, .Shadow)
}

draw_player :: proc(f: ^Frame, g: ^Game, p: ^Player, index: int) {
	x, y, z := int(math.round(p.pos.x)), int(math.round(p.pos.y)), int(p.z)
	if p.state == .Off do return
	if g.phase == .Restart && g.card != .None && g.card_for == index { // held up over his head
		rect(f, x - 2, y - 27, x + 2, y - 20, .Black)
		rect(f, x - 1, y - 26, x + 1, y - 21, .Yellow if g.card == .Yellow else .Red)
	}
	if p.state != .Normal {
		for i in 0 ..< 11 do plot(f, x - 4 + i, y + 2, .Shadow)
		draw_lying(f, p, x, y - z)
		return
	}
	// Together, right, together, left; faster when he runs faster [S].
	step := 0
	if p.moving {
		delay := max(0, 1280 - int(p.speed)) >> 7 + 6
		step = STRIDE[(g.tick + index * 5) / delay % 4]
	}
	cast_shadow(f, x, y - 1)
	mirror := p.facing > 4
	turn := 8 - p.facing if mirror else p.facing // 0 is up the pitch, 4 down it
	legs := LEGS_SIDE[step] if turn % 4 != 0 else LEGS_UP[step]
	draw_rows(f, p, UPPER[turn][:], x - 4, y - z - 11, mirror)
	draw_rows(f, p, legs[:], x - 4, y - z - 2, mirror)
}

// Slides go feet first, headers and dives head first.
draw_lying :: proc(f: ^Frame, p: ^Player, x, y: int) {
	head_first := p.state == .Header || p.state == .Dive
	if p.facing % 4 != 0 {
		draw_rows(f, p, FLAT[:], x - 6, y - 4, (p.facing < 4) == head_first)
		return
	}
	down := (p.facing == 4) == head_first
	for row, j in FLAT do for ch, i in row {
		if c, ok := figure_colour(ch, p); ok do plot(f, x - 3 + j, y + (6 - i if down else i - 7), c)
	}
}

draw_text :: proc(f: ^Frame, x, y: int, s: string, c: Colour) {
	x := x
	for ch in s {
		for bits, j in FONT_5[ch] do for i in 0 ..< 3 do if bits & (4 >> uint(i)) != 0 do plot(f, x + i, y + j, c)
		x += 4
	}
}

draw_ball :: proc(f: ^Frame, b: ^Ball, bx, by: int) {
	y := by - int(math.round(b.z))
	turn := (int(b.pos.x + b.pos.y) / 5) & 1 == 1
	for row, j in BALL do for ch, i in row {
		if ch == '.' do continue
		plot(f, bx - 1 + (3 - i if turn else i), y - 3 + j, .Black if ch == 'b' else .White)
	}
}

// --------------------------------------------------------------- ground

SHIRTS := [8]Colour{.Red, .Red, .White, .Red, .Blue, .White, .Red, .Grey}

STAND_END :: 68 // back of the top stand; the bottom one mirrors it
crowd_pixel :: proc(x, y, tick: int, excited: bool) -> Colour {
	// Rows of heads and shoulders, nearer rows overlapping those behind.
	for k := 1; k >= 0; k -= 1 {
		row := y / 8 + k
		sx := x + (row & 1) * 4
		h := hash(sx / 8, row)
		up := (excited || h % 7 == 0) && (tick / 12 + int(h >> 8)) & 1 == 0
		if c, ok := fan_pixel(h, sx % 8, y - row * 8 + (7 if up else 5)); ok do return c
	}
	return .Black
}

// One of the crowd, seven wide: hair, face, shirt, and the gap to the next.
fan_pixel :: proc(h: u32, x, y: int) -> (c: Colour, ok: bool) {
	switch {
	case x == 7 || y < 0: return
	case y >= 5:
		gap := y > 9 || y > 6 && (x == 0 || x == 6)
		return .Black if gap else SHIRTS[(h >> 4) % 8], true
	case x < 2 || x > 5: return
	case y < 2 || y == 2 && h % 5 == 0: return .Black if h % 4 != 0 else .Ginger if h % 8 == 0 else .Brick, true
	}
	return .Skin, true
}

draw_stand :: proc(f: ^Frame, g: ^Game, y0, y1: int) {
	for y in max(y0, f.oy) ..= min(y1, f.oy + f.h - 1) {
		for x in f.ox ..< f.ox + f.w {
			c := crowd_pixel(x + 8000, y - y0 + 8, g.tick, g.phase == .Goal)
			if aisle := (x + 8000) % 270; aisle < 14 do c = .Brick if (y - y0) % 4 < 2 else .Black
			f.px[(y - f.oy) * f.w + x - f.ox] = c
		}
	}
}

draw_boards :: proc(f: ^Frame, y: int) {
	for i in -3 ..< 10 {
		x := i * 96 - 12
		odd := i & 1 == 0
		rect(f, x, y, x + 95, y + 6, .Brick if odd else .Grey)
		draw_text(f, x + 17, y + 1, "SENSELESS SOCCER", .Ginger if odd else .Brick)
	}
	rect(f, -4000, y + 7, 4000, y + 8, .Black)
}

draw_goal_top :: proc(f: ^Frame) {
	// The frame's shadow falls down and to the right, on both sides of the line.
	for k in 0 ..< 10 do mesh(f, 370, 119 + k, 371 + k * 2, 119 + k, .Shadow)
	for k in 1 ..< 8 do mesh(f, 302 + k * 2, 129 + k, 390, 129 + k, .Shadow)
	for k in 0 ..< 6 do two_tone(f, 303 + k / 2, 112 - k, 366 - k / 2, 112 - k, .White, .Grey)
	two_tone(f, 303, 115, 366, 120, .Grey, .Net)
	two_tone(f, 303, 121, 366, 128, .Shadow, .Black)
	rect(f, 300, 113, 369, 113, .White); rect(f, 302, 114, 367, 114, .Black)
	rect(f, 300, 113, 301, 129, .White); rect(f, 302, 114, 302, 128, .Black)
	rect(f, 367, 113, 368, 129, .White); rect(f, 369, 114, 369, 129, .Black)
}

draw_goal_bottom :: proc(f: ^Frame) {
	for y in 756 ..= 767 do for x in 302 ..= 366 do if y & 1 == 0 && (x + y / 2) & 1 == 0 do plot(f, x, y, .Net)
	rect(f, 302, 768, 366, 773, .Grey)
	two_tone(f, 302, 774, 366, 783, .Dark_Grey, .Grey)
	rect(f, 300, 754, 368, 754, .White); rect(f, 302, 755, 366, 755, .Black)
	rect(f, 300, 754, 301, 783, .White); rect(f, 367, 754, 368, 783, .White)
	rect(f, 369, 755, 369, 783, .Black)
	mesh(f, 370, 771, 386, 784, .Shadow)
}

draw_ground :: proc(f: ^Frame, g: ^Game) {
	for sy in 0 ..< f.h {
		row := &grass_tile[(sy + f.oy + 6400) & 63]
		dst := f.px[sy * f.w:][:f.w]
		for &c, sx in dst do c = row[(sx + f.ox + 6400) & 63]
	}
	x0, x1, y0, y1 := int(X0), int(X1), int(Y0), int(Y1)

	draw_stand(f, g, -400, STAND_END)
	rect(f, -4000, STAND_END + 1, 4000, STAND_END + 1, .White)
	rect(f, -4000, STAND_END + 2, 4000, STAND_END + 5, .Grey); rect(f, -4000, STAND_END + 6, 4000, STAND_END + 6, .Black)
	draw_boards(f, 91)
	draw_boards(f, 802)
	rect(f, -4000, 827, 4000, 827, .White)
	rect(f, -4000, 828, 4000, 831, .Grey); rect(f, -4000, 832, 4000, 832, .Black)
	draw_stand(f, g, 833, 1300)
	for sx in ([6]int{120, 128, 322, 330, 520, 528}) {
		for base in ([2]int{70, 812}) {
			cast_shadow(f, sx + 3, base + 11)
			for r, j in STEWARD do for ch, i in r do if ch == 'x' do plot(f, sx + i, base + j, .Black)
		}
	}

	box(f, x0, y0, x1, y1)
	rect(f, x0, int(CY), x1, int(CY), .White)
	arc(f, CX, CY, 57, nil)
	box(f, 193, y0, 478, 216); box(f, 193, 682, 478, y1) // [S]
	box(f, 273, y0, 398, 158); box(f, 273, 740, 398, y1)
	arc(f, CX, 187, 57, proc(x, y: int) -> bool { return y > 216 })
	arc(f, CX, 711, 57, proc(x, y: int) -> bool { return y < 682 })
	for c in ([3][2]int{{336, 187}, {336, 449}, {336, 711}}) {
		rect(f, c.x - 1, c.y, c.x + 1, c.y, .White); rect(f, c.x, c.y - 1, c.x, c.y + 1, .White)
	}
	for cx in ([2]int{x0, x1}) do for cy in ([2]int{y0, y1}) {
		arc(f, f32(cx), f32(cy), 6, proc(x, y: int) -> bool { return x >= 81 && x <= 590 && y >= 129 && y <= 769 })
		cast_shadow(f, cx, cy)
		rect(f, cx, cy - 12, cx, cy, .Black); rect(f, cx + 1, cy - 12, cx + 5, cy - 9, .Red)
	}
}

draw_game :: proc(f: ^Frame, g: ^Game, human: int) {
	if grass_tile[0][0] == .Black { build_grass(); build_font() }
	f.ox = (WORLD_W - f.w) / 2 if f.w >= WORLD_W else clamp(int(math.round(g.cam.x)) - f.w / 2, 0, WORLD_W - f.w)
	f.oy = (WORLD_H - f.h) / 2 if f.h >= WORLD_H else clamp(int(math.round(g.cam.y)) - f.h / 2, 0, WORLD_H - f.h)
	draw_ground(f, g)
	draw_goal_top(f)

	b := &g.ball
	bx, by := int(math.round(b.pos.x)), int(math.round(b.pos.y))
	sx, sy := bx + int(b.z / 2) + 1, by + int(b.z / 4) + 1 // [S]
	rect(f, sx, sy - 1, sx + 1, sy - 1, .Shadow); rect(f, sx - 1, sy, sx + 2, sy, .Shadow); rect(f, sx, sy + 1, sx + 1, sy + 1, .Shadow)

	order: [22]int
	for i in 0 ..< 22 do order[i] = i
	context.user_ptr = g
	slice.sort_by(order[:], proc(a, b: int) -> bool {
		g := (^Game)(context.user_ptr)
		return g.players[a].pos.y < g.players[b].pos.y
	})
	ball_done := false
	for i in order {
		p := &g.players[i]
		if !ball_done && p.pos.y > b.pos.y { draw_ball(f, b, bx, by); ball_done = true }
		draw_player(f, g, p, i)
	}
	if !ball_done do draw_ball(f, b, bx, by)
	for &t, i in g.teams {
		if human >= 0 && i != human do continue // only yours carries a number
		p := &g.players[t.controlled]
		n := fmt.tprint(data(p).number)
		draw_text(f, int(p.pos.x) - (len(n) * 4 - 1) / 2, int(p.pos.y - p.z) - 19, n, .White)
	}
	draw_goal_bottom(f)
}

package main

import "core:math"
import "core:slice"

// Software renderer: palette-indexed pixels, one per original Amiga pixel.

Colour :: enum u8 {
	Black, White, Grass_A, Grass_B, Run_Off, Line, Shadow, Net, Post,
	Red, Red_Dark, Navy, Skin, Hair, Boot, Board_A, Board_B, Board_C, Ball_Dark,
	Keeper_A, Keeper_B, Marker, Hud_Bg,
}

PALETTE := [Colour][3]u8 {
	.Black = {12, 14, 12}, .White = {244, 244, 240},
	.Grass_A = {74, 142, 58}, .Grass_B = {66, 130, 52}, .Run_Off = {52, 104, 44},
	.Line = {222, 232, 214}, .Shadow = {34, 74, 30}, .Net = {168, 186, 164}, .Post = {255, 255, 255},
	.Red = {212, 26, 38}, .Red_Dark = {158, 14, 28}, .Navy = {28, 32, 60},
	.Skin = {226, 170, 128}, .Hair = {62, 40, 24}, .Boot = {20, 20, 20},
	.Board_A = {190, 48, 48}, .Board_B = {226, 226, 220}, .Board_C = {40, 78, 160}, .Ball_Dark = {90, 96, 104},
	.Keeper_A = {240, 200, 40}, .Keeper_B = {70, 190, 210}, .Marker = {255, 236, 90}, .Hud_Bg = {16, 24, 16},
}

Frame :: struct {
	w, h: int,
	px:   []Colour,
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

box :: proc(f: ^Frame, x0, y0, x1, y1: int) {
	rect(f, x0, y0, x1, y0, .Line); rect(f, x0, y1, x1, y1, .Line)
	rect(f, x0, y0, x0, y1, .Line); rect(f, x1, y0, x1, y1, .Line)
}

arc :: proc(f: ^Frame, cx, cy, r: f32, inside: proc(x, y: int) -> bool) {
	n := int(r * 8)
	for i in 0 ..< n {
		a := f32(i) / f32(n) * math.TAU
		x, y := int(math.round(cx + r * math.cos(a))), int(math.round(cy + r * math.sin(a)))
		if inside == nil || inside(x, y) do plot(f, x, y, .Line)
	}
}

STRIDE := [4]int{1, 0, 2, 0}
BOARDS := [3]Colour{.Board_A, .Board_B, .Board_C}
LEGS := [3][3]string{{".s.s.", ".k.k.", ".b.b."}, {".s.k.", ".k.b.", ".b..."}, {".k.s.", ".b.k.", "...b."}}
SIDE_LEGS := [3][3]string{{"..ss..", "..kk..", "..bbb."}, {".s..s.", "k...k.", "b...bb"}, {"..ss..", ".kk...", ".b.bb."}}

FRONT := []string{"..hhh..", ".hhhhh.", ".hsssh.", "..sss..", ".SSSSS.", "SSSSSSS", "sSSSSSs", "..SSS..", "..TTT..", "..TTT.."}
BACK := []string{"..hhh..", ".hhhhh.", ".hhhhh.", "..hhh..", ".SSSSS.", "SSSSSSS", "sSSSSSs", "..SSS..", "..TTT..", "..TTT.."}
SIDE := []string{"..hhh..", ".hhhhh.", ".hhsss.", "..sss..", "..SSS..", ".SSSSS.", ".SSsSS.", "..SSs..", "..TTT..", "..TTT.."}
LYING := []string{"......SS....", ".hhs.SSSSTT.", "hhssSSSSSTTsk", "hhssSSSSSTTskb", ".hh..SS...TTskb"}

glyph :: proc(ch: rune, p: ^Player) -> (Colour, bool) {
	t := &TEAMS[p.team]
	switch ch {
	case 'h': return .Hair, true
	case 's': return .Skin, true
	case 'S': return t.shirt if p.slot > 0 else (.Keeper_A if p.team == 0 else .Keeper_B), true
	case 'T': return t.shorts if p.slot > 0 else .Navy, true
	case 'k': return t.socks if p.slot > 0 else .Navy, true
	case 'b': return .Boot, true
	}
	return .Black, false
}

rows :: proc(f: ^Frame, p: ^Player, s: []string, x, y: int, mirror: bool) {
	for row, j in s {
		for ch, i in row {
			if c, ok := glyph(ch, p); ok do plot(f, x + (len(row) - 1 - i if mirror else i), y + j, c)
		}
	}
}

draw_player :: proc(f: ^Frame, p: ^Player) {
	x, y := int(math.round(p.pos.x)), int(math.round(p.pos.y))
	z := int(p.z)
	rect(f, x - 2, y, x + 4, y + 1, .Shadow)
	lying := p.state == .Slide || p.state == .Down || p.state == .Dive || p.state == .Header
	if lying {
		if p.facing == 0 || p.facing == 4 { // along the pitch: transpose
			for row, j in LYING do for ch, i in row {
				c, ok := glyph(ch, p)
				head_first := p.state == .Header || p.state == .Dive
				down := (p.facing == 4) == head_first
				if ok do plot(f, x - 2 + j, y - z + (6 - i if down else i - 8), c)
			}
			return
		}
		head_right := (p.facing < 4) == (p.state == .Header || p.state == .Dive)
		rows(f, p, LYING, x - 7, y - z - 4, head_right)
		return
	}
	step := 0
	if p.moving do step = STRIDE[int(p.travelled / 7) % 4]
	top := y - z - 12
	if p.facing == 0 || p.facing == 4 {
		rows(f, p, BACK if p.facing == 0 else FRONT, x - 3, top, false)
		legs := LEGS[step]
		rows(f, p, legs[:], x - 2, top + 10, false)
	} else {
		m := p.facing > 4
		rows(f, p, SIDE, x - 3, top, m)
		legs := SIDE_LEGS[step]
		rows(f, p, legs[:], x - 3 + (1 if m else 0), top + 10, m)
	}
}

DIGITS := [10][5]u8{{7, 5, 5, 5, 7}, {2, 6, 2, 2, 7}, {7, 1, 7, 4, 7}, {7, 1, 7, 1, 7}, {5, 5, 7, 1, 1}, {7, 4, 7, 1, 7}, {7, 4, 7, 5, 7}, {7, 1, 1, 1, 1}, {7, 5, 7, 5, 7}, {7, 5, 7, 1, 7}}

draw_number :: proc(f: ^Frame, cx, y, n: int, c: Colour) {
	x := cx - (3 if n >= 10 else 1)
	put :: proc(f: ^Frame, x, y, d: int, c: Colour) {
		for bits, j in DIGITS[d] do for i in 0 ..< 3 do if bits & (4 >> uint(i)) != 0 do plot(f, x + i, y + j, c)
	}
	if n >= 10 { put(f, x, y, n / 10, c); x += 4 }
	put(f, x, y, n % 10, c)
}

draw_net :: proc(f: ^Frame, y0, y1: int) {
	for y in y0 ..= y1 do for x in 301 ..= 367 do if (x + y) % 4 == 0 || (x - y + 880) % 4 == 0 do plot(f, x, y, .Net)
}

draw_game :: proc(f: ^Frame, g: ^Game, human: int) {
	// Centre when the window is bigger than the world, else follow the ball.
	f.ox = (WORLD_W - f.w) / 2 if f.w >= WORLD_W else clamp(int(math.round(g.cam.x)) - f.w / 2, 0, WORLD_W - f.w)
	f.oy = (WORLD_H - f.h) / 2 if f.h >= WORLD_H else clamp(int(math.round(g.cam.y)) - f.h / 2, 0, WORLD_H - f.h)

	for sy in 0 ..< f.h {
		y := sy + f.oy
		row := f.px[sy * f.w:][:f.w]
		slice.fill(row, Colour.Grass_A if (y + 10000 - 9) / 40 % 2 == 0 else .Grass_B)
	}
	W, H :: WORLD_W - 1, WORLD_H - 1
	rect(f, -4000, -4000, 4000, 95, .Run_Off); rect(f, -4000, 804, 4000, 4000, .Run_Off)
	rect(f, -4000, 0, 49, H, .Run_Off); rect(f, 622, 0, 4000, H, .Run_Off)
	for i in 0 ..< 18 { // boards
		c := BOARDS[i % 3]
		rect(f, 50 + i * 32, 90, 50 + i * 32 + 31, 95, c); rect(f, 50 + i * 32, 804, 50 + i * 32 + 31, 809, c)
	}

	x0, x1, y0, y1 := int(X0), int(X1), int(Y0), int(Y1)
	box(f, x0, y0, x1, y1)
	rect(f, x0, int(CY), x1, int(CY), .Line)
	arc(f, CX, CY, 64, nil)
	rect(f, 335, 448, 337, 450, .Line)
	box(f, 193, y0, 478, 216); box(f, 193, 682, 478, y1) // penalty areas [S]
	box(f, 273, y0, 398, 158); box(f, 273, 740, 398, y1)
	rect(f, 335, 187, 336, 188, .Line); rect(f, 335, 711, 336, 712, .Line)
	arc(f, CX, 187, 64, proc(x, y: int) -> bool { return y > 216 })
	arc(f, CX, 711, 64, proc(x, y: int) -> bool { return y < 682 })
	for cx in ([2]f32{X0, X1}) do for cy in ([2]f32{Y0, Y1}) {
		arc(f, cx, cy, 7, proc(x, y: int) -> bool { return x >= 81 && x <= 590 && y >= 129 && y <= 769 })
		rect(f, int(cx), int(cy) - 11, int(cx), int(cy), .Marker); rect(f, int(cx) + 1, int(cy) - 11, int(cx) + 4, int(cy) - 8, .Red)
	}

	// Top goal stands behind the play.
	draw_net(f, 106, 128)
	rect(f, 300, 113, 368, 114, .Post); rect(f, 300, 114, 301, 129, .Post); rect(f, 367, 114, 368, 129, .Post)

	b := &g.ball
	bx, by := int(math.round(b.pos.x)), int(math.round(b.pos.y))
	rect(f, bx + int(b.z / 2), by + int(b.z / 4) + 1, bx + int(b.z / 2) + 2, by + int(b.z / 4) + 2, .Shadow) // [S]

	order: [22]int
	for i in 0 ..< 22 do order[i] = i
	context.user_ptr = g
	slice.sort_by(order[:], proc(a, b: int) -> bool {
		g := (^Game)(context.user_ptr)
		return g.players[a].pos.y < g.players[b].pos.y
	})
	ball_done := false
	draw_ball :: proc(f: ^Frame, b: ^Ball, bx, by: int) {
		y := by - int(math.round(b.z))
		rect(f, bx - 1, y - 3, bx + 2, y, .White)
		plot(f, bx + (int(b.pos.x + b.pos.y) / 4) & 1, y - 1 - (int(b.pos.y) / 4) & 1, .Ball_Dark)
	}
	for i in order {
		p := &g.players[i]
		if !ball_done && p.pos.y > b.pos.y { draw_ball(f, b, bx, by); ball_done = true }
		draw_player(f, p)
	}
	if !ball_done do draw_ball(f, b, bx, by)
	for &t, i in g.teams {
		p := &g.players[t.controlled]
		draw_number(f, int(p.pos.x), int(p.pos.y - p.z) - 19, data(p).number, .Marker if i == human else .White)
	}

	// Bottom goal is in front of the play.
	draw_net(f, 754, 784)
	rect(f, 300, 754, 368, 755, .Post); rect(f, 300, 755, 301, 769, .Post); rect(f, 367, 755, 368, 769, .Post)
}

package main

import "core:encoding/base64"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sys/posix"

// Pixels to terminal. Three interchangeable back ends:
//   Octant  2x4 pixels per cell, two colours per cell (Unicode 16 glyphs)
//   Half    1x2 pixels per cell, exact colours, works in any truecolor terminal
//   Kitty   one real picture per frame over the kitty graphics protocol: exact
//           colours, and the font size does not matter

Mode :: enum { Octant, Half, Kitty }

// Pixels in one character cell.
CELL_PX := [Mode][2]int{.Octant = {2, 4}, .Half = {1, 2}, .Kitty = {}}
HALVES := [4]rune{' ', '▀', '▄', '█'}

Cell :: struct {
	bits:   u8,
	fg, bg: Colour,
}

Encoder :: struct {
	mode: Mode,
	prev: []Cell,
	full: bool, // repaint everything
	rgb:  []u8,
	shm:  bool,
	seq:  int, // last picture handed over
	took: int, // last picture the terminal has taken (and deleted)
}

// Best two colours for up to eight pixels.
pack_cell :: proc(px: []Colour) -> Cell {
	seen: [8]Colour
	count, which: [8]int
	n := 0
	for c, i in px {
		k := 0
		for k < n && seen[k] != c do k += 1
		if k == n { seen[n] = c; n += 1 }
		count[k] += 1
		which[i] = k
	}
	if n == 1 do return {0, seen[0], seen[0]}
	a, b := closest_pair(seen[:n], count[:n])
	if a > b do a, b = b, a // stable order, fewer changed cells
	upper: [8]u8
	for c, k in seen[:n] do upper[k] = u8(c == b || c != a && cdist(c, b) < cdist(c, a))
	bits: u8
	for _, i in px do bits |= upper[which[i]] << uint(i)
	return {bits, b, a}
}

// The two colours that the others can be turned into with the least harm.
closest_pair :: proc(seen: []Colour, count: []int) -> (a, b: Colour) {
	a, b = seen[0], seen[1]
	if len(seen) == 2 do return
	best := max(int)
	for p, i in seen do for q in seen[i + 1:] {
		harm := 0
		for c, k in seen do harm += count[k] * min(cdist(c, p), cdist(c, q))
		if harm < best do best, a, b = harm, p, q
	}
	return
}

cdist :: proc(a, b: Colour) -> int {
	if a == b do return 0
	p, q := PALETTE[a], PALETTE[b]
	r, g, bl := int(p[0]) - int(q[0]), int(p[1]) - int(q[1]), int(p[2]) - int(q[2])
	return 2 * r * r + 4 * g * g + 3 * bl * bl
}

put_int :: proc(b: ^strings.Builder, v: u8) {
	if v >= 100 do strings.write_byte(b, '0' + v / 100)
	if v >= 10 do strings.write_byte(b, '0' + v / 10 % 10)
	strings.write_byte(b, '0' + v % 10)
}

put_colour :: proc(b: ^strings.Builder, lead: string, c: Colour) {
	strings.write_string(b, lead)
	for v, i in PALETTE[c] {
		if i > 0 do strings.write_byte(b, ';')
		put_int(b, v)
	}
	strings.write_byte(b, 'm')
}

// Only what changed since the last frame is sent.
encode_cells :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, p: Picture) {
	if len(e.prev) != p.cols * p.rows {
		delete(e.prev)
		e.prev = make([]Cell, p.cols * p.rows)
		e.full = true
	}
	size := CELL_PX[e.mode]
	pen := Pen{at = -1, fg = Colour(255), bg = Colour(255)}
	for &old, i in e.prev {
		c, r := i % p.cols, i / p.cols
		px: [8]Colour
		for y in 0 ..< size.y do copy(px[y * size.x:][:size.x], f.px[(r * size.y + y) * f.w + c * size.x:])
		cell := pack_cell(px[:size.x * size.y])
		if !e.full && cell == old do continue
		old = cell
		if pen.at != {c, r} do goto(b, p.top + r, p.left + c)
		pen.at = {c + 1, r}
		put_cell(b, &pen, cell, HALVES[cell.bits] if e.mode == .Half else OCTANTS[cell.bits])
	}
	e.full = false
}

// What the terminal will write with next, and where.
Pen :: struct {
	at:     [2]int,
	fg, bg: Colour,
}

put_cell :: proc(b: ^strings.Builder, pen: ^Pen, cell: Cell, glyph: rune) {
	if cell.bg != pen.bg { put_colour(b, "\e[48;2;", cell.bg); pen.bg = cell.bg }
	if cell.bits == 0 { strings.write_byte(b, ' '); return }
	if cell.fg != pen.fg { put_colour(b, "\e[38;2;", cell.fg); pen.fg = cell.fg }
	strings.write_rune(b, glyph)
}

// Pictures wait in shared memory until the terminal takes them. Two may wait;
// after that frames are dropped, so a stalled terminal costs nothing.
picture_due :: proc(e: ^Encoder) -> bool {
	for e.took < e.seq {
		fd := posix.shm_open(shm_name(e.took + 1), {}, {})
		if fd >= 0 { posix.close(fd); break }
		e.took += 1
	}
	return e.seq - e.took < 2
}

encode_kitty :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, p: Picture) {
	goto(b, p.top, p.left)
	if !e.shm || !picture_in_memory(e, b, f, p) do picture_in_text(e, b, f, p)
}

picture_in_memory :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, p: Picture) -> bool {
	e.seq += 1
	name := shm_name(e.seq)
	k := min(p.scale, SHARPEN)
	w, h := f.w * k, f.h * k
	mem := shm_make(name, w * h * 4) or_return
	enlarge(mem, f, k)
	posix.munmap(raw_data(mem), len(mem))
	fmt.sbprintf(b, "\e_Ga=T,q=2,f=32,t=s,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,S=%d;%s\e\\", w, h, p.cols, p.rows, len(mem), base64.encode(transmute([]u8)string(name), allocator = context.temp_allocator))
	return true
}

// Through the wire: send it small and let the terminal stretch it.
picture_in_text :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, p: Picture) {
	n := f.w * f.h * 3
	if len(e.rgb) != n { delete(e.rgb); e.rgb = make([]u8, n) }
	for c, i in f.px do copy(e.rgb[i * 3:], PALETTE[c][:])
	rest := base64.encode(e.rgb, allocator = context.temp_allocator)
	fmt.sbprintf(b, "\e_Ga=T,q=2,f=24,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,", f.w, f.h, p.cols, p.rows)
	for len(rest) > 4096 {
		fmt.sbprintf(b, "m=1;%s\e\\\e_G", rest[:4096])
		rest = rest[4096:]
	}
	fmt.sbprintf(b, "m=0;%s\e\\", rest)
}

// The terminal stretches the picture to its cells and softens it a little, as
// a television did. Enlarging it here first keeps edges crisper, at a cost.
SHARPEN :: #config(SHARPEN, 2)

enlarge :: proc(mem: []u8, f: ^Frame, scale: int) {
	rgba: [Colour]u32
	for q, c in PALETTE do rgba[c] = u32(q[0]) | u32(q[1]) << 8 | u32(q[2]) << 16 | 0xff000000
	w := f.w * scale
	out := slice.reinterpret([]u32, mem)
	for y in 0 ..< f.h {
		line := out[y * scale * w:][:w]
		for c, x in f.px[y * f.w:][:f.w] {
			v := rgba[c]
			for &d in line[x * scale:][:scale] do d = v
		}
		for k in 1 ..< scale do copy(out[(y * scale + k) * w:][:w], line)
	}
}

// Where the picture goes and how many pixels it has. The original's window is
// the largest used unless a wide view is asked for; it is centred, with black
// around it, as on a monitor.
Picture :: struct {
	w, h:                  int, // pixels
	cols, rows, top, left: int, // cells, 1-based position
	screen:                [2]int, // cells of the whole window, so a resize shows
	scale:                 int, // screen pixels per picture pixel, .Kitty only
}

place_picture :: proc(t: ^Term, mode: Mode, wide: bool) -> (p: Picture) {
	rows := t.rows - 2 // score line above, status line below
	p.cols, p.rows, p.screen = t.cols, rows, {t.cols, t.rows}
	switch mode {
	case .Octant, .Half:
		size := CELL_PX[mode]
		if !wide {
			p.cols = min(p.cols, AMIGA_W / size.x)
			p.rows = min(p.rows, AMIGA_H / size.y)
		}
		p.w, p.h = p.cols * size.x, p.rows * size.y
	case .Kitty: // the largest whole-number scale that still shows enough pitch
		gw, gh := t.cw if t.cw > 0 else 8, t.ch if t.ch > 0 else 16
		aw, ah := t.cols * gw, rows * gh
		p.scale = max(1, min(aw / 300, ah / 232))
		p.w = min(aw / p.scale, WORLD_W if wide else AMIGA_W)
		p.h = min(ah / p.scale, WORLD_H if wide else AMIGA_H)
		p.cols = min(t.cols, (p.w * p.scale + gw - 1) / gw)
		p.rows = min(rows, (p.h * p.scale + gh - 1) / gh)
	}
	p.left = (t.cols - p.cols) / 2 + 1
	p.top = (rows - p.rows) / 2 + 2
	return
}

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
	count: [8]int
	n := 0
	outer: for c in px {
		for i in 0 ..< n do if seen[i] == c { count[i] += 1; continue outer }
		seen[n], count[n] = c, 1
		n += 1
	}
	if n == 1 do return {0, seen[0], seen[0]}
	a, b := 0, 1
	if n > 2 {
		best := max(int)
		for i in 0 ..< n do for j in i + 1 ..< n {
			e := 0
			for k in 0 ..< n do e += count[k] * min(cdist(seen[k], seen[i]), cdist(seen[k], seen[j]))
			if e < best { best, a, b = e, i, j }
		}
	}
	if seen[a] > seen[b] do a, b = b, a // stable order, fewer changed cells
	bits: u8
	for c, i in px do if cdist(c, seen[b]) < cdist(c, seen[a]) do bits |= 1 << uint(i)
	return {bits, seen[b], seen[a]}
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
	cols, rows := p.cols, p.rows
	if len(e.prev) != cols * rows {
		delete(e.prev)
		e.prev = make([]Cell, cols * rows)
		e.full = true
	}
	cw, ch := 2, 4
	if e.mode == .Half do cw, ch = 1, 2
	fg, bg := Colour(255), Colour(255)
	for r in 0 ..< rows {
		at := -1 // column the terminal cursor is at
		for c in 0 ..< cols {
			px: [8]Colour
			for y in 0 ..< ch do for x in 0 ..< cw do px[y * cw + x] = f.px[(r * ch + y) * f.w + c * cw + x]
			cell := pack_cell(px[:cw * ch])
			if !e.full && cell == e.prev[r * cols + c] do continue
			e.prev[r * cols + c] = cell
			if at != c do goto(b, p.top + r, p.left + c)
			at = c + 1
			if cell.bg != bg { put_colour(b, "\e[48;2;", cell.bg); bg = cell.bg }
			if cell.bits == 0 { strings.write_byte(b, ' '); continue }
			if cell.fg != fg { put_colour(b, "\e[38;2;", cell.fg); fg = cell.fg }
			if e.mode == .Half do strings.write_rune(b, ' ' if cell.bits == 0 else '▀' if cell.bits == 1 else '▄' if cell.bits == 2 else '█')
			else do strings.write_rune(b, OCTANTS[cell.bits])
		}
	}
	e.full = false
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
	if e.shm {
		e.seq += 1
		name := shm_name(e.seq)
		k := min(p.scale, SHARPEN)
		w, h := f.w * k, f.h * k
		if mem, ok := shm_make(name, w * h * 4); ok {
			enlarge(mem, f, k)
			posix.munmap(raw_data(mem), len(mem))
			fmt.sbprintf(b, "\e_Ga=T,q=2,f=32,t=s,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,S=%d;%s\e\\", w, h, p.cols, p.rows, len(mem), base64.encode(transmute([]u8)string(name), allocator = context.temp_allocator))
			return
		}
	}
	// Through the wire: send it small and let the terminal stretch it.
	n := f.w * f.h * 3
	if len(e.rgb) != n { delete(e.rgb); e.rgb = make([]u8, n) }
	for c, i in f.px { q := PALETTE[c]; e.rgb[i * 3], e.rgb[i * 3 + 1], e.rgb[i * 3 + 2] = q[0], q[1], q[2] }
	enc := base64.encode(e.rgb, allocator = context.temp_allocator)
	for i := 0; i < len(enc); i += 4096 {
		last := i + 4096 >= len(enc)
		if i == 0 do fmt.sbprintf(b, "\e_Ga=T,q=2,f=24,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,m=%d;", f.w, f.h, p.cols, p.rows, 0 if last else 1)
		else do fmt.sbprintf(b, "\e_Gm=%d;", 0 if last else 1)
		strings.write_string(b, enc[i:min(i + 4096, len(enc))])
		strings.write_string(b, "\e\\")
	}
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
	cw, ch := 2, 4
	if mode == .Half do cw, ch = 1, 2
	p.cols, p.rows, p.screen = t.cols, rows, {t.cols, t.rows}
	switch mode {
	case .Octant, .Half:
		if !wide {
			p.cols = min(p.cols, AMIGA_W / cw)
			p.rows = min(p.rows, AMIGA_H / ch)
		}
		p.w, p.h = p.cols * cw, p.rows * ch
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

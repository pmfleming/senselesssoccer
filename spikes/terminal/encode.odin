package main

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sys/posix"

// Pixels to terminal. Three interchangeable back ends:
//   Octant  2x4 pixels per cell, two colours per cell (Unicode 16 glyphs)
//   Half    1x2 pixels per cell, exact colours, works in any truecolor terminal
//   Kitty   one real image per frame over the kitty graphics protocol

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
	seq:  int,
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

encode_cells :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, cols, rows, top: int) {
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
			if at != c do goto(b, top + r, c + 1)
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

encode_kitty :: proc(e: ^Encoder, b: ^strings.Builder, f: ^Frame, cols, rows, top: int) {
	n := f.w * f.h * 3
	if len(e.rgb) != n { delete(e.rgb); e.rgb = make([]u8, n) }
	for c, i in f.px { p := PALETTE[c]; e.rgb[i * 3], e.rgb[i * 3 + 1], e.rgb[i * 3 + 2] = p[0], p[1], p[2] }
	goto(b, top, 1)
	e.seq += 1
	if e.shm {
		name := fmt.ctprintf("/ssoc-%d-%d", posix.getpid(), e.seq)
		fd := posix.shm_open(name, {.RDWR, .CREAT, .EXCL}, {.IRUSR, .IWUSR})
		if fd >= 0 {
			posix.ftruncate(fd, posix.off_t(n))
			posix.write(fd, raw_data(e.rgb), uint(n))
			posix.close(fd)
			fmt.sbprintf(b, "\e_Ga=T,q=2,f=24,t=s,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,S=%d;%s\e\\", f.w, f.h, cols, rows, n, base64.encode(transmute([]u8)string(name), allocator = context.temp_allocator))
			return
		}
	}
	enc := base64.encode(e.rgb, allocator = context.temp_allocator)
	for i := 0; i < len(enc); i += 4096 {
		last := i + 4096 >= len(enc)
		if i == 0 do fmt.sbprintf(b, "\e_Ga=T,q=2,f=24,i=1,p=1,C=1,s=%d,v=%d,c=%d,r=%d,m=%d;", f.w, f.h, cols, rows, 0 if last else 1)
		else do fmt.sbprintf(b, "\e_Gm=%d;", 0 if last else 1)
		strings.write_string(b, enc[i:min(i + 4096, len(enc))])
		strings.write_string(b, "\e\\")
	}
}

// Pixel size of the picture for a mode and window.
picture_size :: proc(t: ^Term, mode: Mode, rows: int) -> (w, h: int) {
	switch mode {
	case .Octant: return t.cols * 2, rows * 4
	case .Half: return t.cols, rows * 2
	case .Kitty: // resolution is free here: the original's 272 lines
		h = 272
		w = t.cols * 8 * h / (rows * 16)
		if t.cw > 0 do w = t.cols * t.cw * h / (rows * t.ch)
		return clamp(w, 160, WORLD_W), h
	}
	return
}

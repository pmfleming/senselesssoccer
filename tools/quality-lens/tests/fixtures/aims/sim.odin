package main

import "core:fmt"
import "core:mem"
import "core:strconv"

/* A comment
over two lines. */
World :: struct {
	score, limit: int,
	stale:        int, // is: write_only
	spare:        int, // is: unused
	_pad:         int,
}

Mood :: enum {
	Calm,
	Angry, // is: unused
}

// Iterated, so nothing is claimed about its members.
Kind :: enum {
	One,
	Two,
}

UNUSED :: 4 // is: unused
only_tested :: 5 // is: test_only
counter: int // is: write_only
idle, chosen := 1, choose() // is: unused

step :: proc(w: ^World) {
	w.stale, counter = chosen, 1
	if w.score > w.limit do w.score = 0; else do w.score += 1
	if w.score == 50 { w.score = 2; return }
	for _ in Kind do if mood(w) == .Calm do continue
}

mood :: proc(w: ^World) -> Mood { return .Calm }

choose :: proc "contextless" () -> int { return 1 }

tuned :: proc(w: ^World) -> int { return w.score * 2 } // is: debug_only

dead :: proc() -> int { return helper() } // is: unused
helper :: proc() -> int { return 1 } // is: unreachable

grouped :: proc{by_int, by_f32}
by_int :: proc(x: int) -> int { return x }
by_f32 :: proc(x: f32) -> int { return int(x) }

@(export)
exported :: proc(data: rawptr, size: int) -> int { // escape: rawptr
	numbers := ([^]int)(data) // escape: pointer_cast
	bits := transmute(u64)f64(1) // escape: transmute
	scratch: [4]int = --- // escape: uninitialised
	at := mem.ptr_offset(&scratch[0], 1) // escape: pointer_arithmetic
	context.user_ptr = at // escape: user_ptr
	_ = remember() // escape: ignored_error
	number := strconv.parse_int("1") or_else 0
	return numbers[size] + int(bits) + number + grouped(size) // escape: pointer_arithmetic
}

// Neither field is named, but one value is filled by position and one printed.
Colour :: struct {
	red, green: u8,
}

Place :: struct {
	row:    int,
	inside: map[string][]Corner,
}

Corner :: struct {
	near: int,
}

convert :: strconv.parse_int
unused_alias :: strconv.parse_int // is: unused

@(export)
shown :: proc() {
	colours := []Colour{{1, 2}}
	_ = colours
	place := Place{}
	fmt.println(place, Colour{})
	_, _ = convert("1")
}

Memory_Error :: enum {
	None,
	Full, // is: unused
}

remember :: proc() -> Memory_Error { return .None }

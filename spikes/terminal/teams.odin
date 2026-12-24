package main

// Line-ups and shirt numbers: Liverpool 4-0 Manchester United, 22 Nov 2026,
// from the cached official feed (research/.../raw_feed/fx/129029.json). Both
// sides were listed 4-2-3-1.
//
// Shapes are hand-authored from the club notes in the tactics paper, not
// measured. Skills (0-7, as in the original) are placeholders by position.

Skills :: struct {
	speed, control, passing, shooting, finishing, tackling: int,
}

Player_Data :: struct {
	name:   string,
	number: int,
	skills: Skills,
}

// u: -1 left touchline .. +1 right touchline, seen by the attacking team.
// v: 0 own goal line .. 1 opponent's goal line. Ball on the centre spot.
Spot :: [2]f32

Team_Data :: struct {
	name, short: string,
	formation:   string,
	players:     [11]Player_Data, // GK RB RCB LCB LB RDM LDM RW AM LW ST
	shape_ip:    [10]Spot,        // in possession
	shape_oop:   [10]Spot,        // out of possession
	press_line:  f32,             // v beyond which a second player closes the ball down
	shirt, shorts, socks: Colour,
}

LIVERPOOL :: 0
MAN_UTD :: 1

TEAMS := [2]Team_Data {
	{
		name = "LIVERPOOL", short = "LIV", formation = "4-2-3-1",
		players = {
			{"Alisson", 1, {3, 4, 4, 0, 0, 3}},
			{"Araujo", 33, {5, 3, 3, 2, 1, 6}},
			{"Jacquet", 5, {4, 3, 3, 1, 1, 6}},
			{"van Dijk", 4, {4, 4, 5, 2, 2, 7}},
			{"Kerkez", 6, {6, 4, 4, 2, 1, 5}},
			{"Szoboszlai", 8, {5, 5, 6, 6, 4, 4}},
			{"Mac Allister", 10, {3, 6, 6, 4, 4, 5}},
			{"Barcola", 29, {7, 6, 4, 4, 5, 2}},
			{"Wirtz", 7, {5, 7, 7, 5, 5, 2}},
			{"Ngumoha", 73, {6, 6, 4, 4, 4, 2}},
			{"Isak", 9, {6, 5, 4, 6, 7, 1}},
		},
		// Left-back high, right-back (a centre-back) tucked in, Mac Allister
		// dropping to build.
		shape_ip = {
			{0.62, 0.36}, {0.24, 0.29}, {-0.26, 0.29}, {-0.84, 0.50},
			{0.30, 0.52}, {-0.08, 0.40},
			{0.82, 0.70}, {0.06, 0.67}, {-0.66, 0.73}, {-0.04, 0.80},
		},
		// High press: the block starts in the opponent's half.
		shape_oop = {
			{0.62, 0.35}, {0.20, 0.31}, {-0.20, 0.31}, {-0.62, 0.35},
			{0.24, 0.47}, {-0.24, 0.47},
			{0.62, 0.60}, {0.02, 0.60}, {-0.62, 0.60}, {0.00, 0.72},
		},
		press_line = 0.35,
		shirt = .Red, shorts = .Red_Dark, socks = .Red,
	},
	{
		name = "MAN UTD", short = "MUN", formation = "4-2-3-1",
		players = {
			{"Lammens", 1, {3, 3, 3, 0, 0, 3}},
			{"Dalot", 2, {5, 4, 4, 3, 2, 5}},
			{"Yoro", 15, {5, 4, 4, 1, 1, 6}},
			{"de Ligt", 4, {4, 3, 4, 2, 2, 6}},
			{"Martinez", 6, {4, 4, 5, 2, 1, 6}},
			{"Tielemans", 18, {3, 5, 6, 5, 4, 4}},
			{"Mainoo", 37, {5, 6, 5, 3, 3, 5}},
			{"Mbeumo", 19, {6, 5, 5, 5, 5, 2}},
			{"B. Fernandes", 8, {4, 6, 7, 6, 5, 3}},
			{"Dorgu", 13, {6, 4, 3, 3, 3, 4}},
			{"Cunha", 10, {6, 6, 5, 5, 5, 2}},
		},
		shape_ip = {
			{0.82, 0.44}, {0.26, 0.26}, {-0.22, 0.26}, {-0.62, 0.34},
			{0.22, 0.42}, {-0.20, 0.44},
			{0.74, 0.67}, {0.06, 0.62}, {-0.82, 0.66}, {-0.10, 0.78},
		},
		// Mid block, only the front line presses: Fernandes joins Cunha.
		shape_oop = {
			{0.56, 0.24}, {0.18, 0.20}, {-0.18, 0.20}, {-0.56, 0.24},
			{0.20, 0.36}, {-0.20, 0.36},
			{0.62, 0.42}, {0.12, 0.52}, {-0.62, 0.42}, {-0.10, 0.56},
		},
		press_line = 0.70,
		// Change strip so the two red sides can be told apart; colours are a
		// placeholder, not the club's real one.
		shirt = .White, shorts = .Navy, socks = .White,
	},
}

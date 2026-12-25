package main

// Original pixel art in the manner of the 16-bit era: sixteen colours, each
// with four bits per channel as on the Amiga, and players twelve pixels high
// with three running frames.

Colour :: enum u8 {
	Black, White, Grass, Fleck, Shadow, Grey, Dark_Grey, Red, Brick,
	Blue, Skin, Skin_Dark, Ginger, Yellow, Cyan, Net,
}

PALETTE := [Colour][3]u8 {
	.Black = {0, 0, 0}, .White = {255, 255, 255},
	.Grass = {51, 153, 0}, .Fleck = {85, 153, 0}, .Shadow = {0, 51, 0},
	.Grey = {153, 153, 153}, .Dark_Grey = {68, 68, 68},
	.Red = {221, 0, 0}, .Brick = {119, 34, 17}, .Blue = {0, 0, 238},
	.Skin = {238, 119, 51}, .Skin_Dark = {170, 68, 17}, .Ginger = {204, 85, 17},
	.Yellow = {255, 221, 0}, .Cyan = {0, 187, 204}, .Net = {204, 221, 204},
}

// Upper bodies: h hair, s skin, d dark skin, S shirt, T shorts. Nine wide.
// North round to south by way of east; the western ones are mirrored.
UPPER := [5][9]string{
	{"...hhh...", "..hhhhh..", "..hhhhh..", "...hhh...", ".SSSSSSS.", "SSSSSSSSS", "s.SSSSS.s", "..TTTTT..", "..TTTTT.."},
	{"...hhh...", "..hhhhh..", "..hhhhs..", "...hhs...", "..SSSSS..", ".SSSSSSS.", ".sSSSSSs.", "..TTTT...", "..TTTTT.."},
	{"...hhh...", "..hhhhh..", "..hhsds..", "...sss...", "...SSS...", "..SSSSS..", "..SSsSS..", "...TsT...", "...TTTT.."},
	{"...hhh...", "..hhhhh..", "..hsdss..", "...sss...", "..SSSSS..", ".SSSSSSS.", ".sSSSSSs.", "...TTTT..", "..TTTTT.."},
	{"...hhh...", "..hhhhh..", "..hdsdh..", "...sss...", ".SSSSSSS.", "SSSSSSSSS", "s.SSSSS.s", "..TTTTT..", "..TTTTT.."},
}

// Three frames: legs together, right leg forward, left leg forward.
LEGS_UP := [3][3]string{{"..s...s..", "..k...k..", "..b...b.."}, {"..s...k..", "..k...b..", "..b......"}, {"..k...s..", "..b...k..", "......b.."}}
LEGS_SIDE := [3][3]string{{"....s....", "....k....", "....bb..."}, {"..s..s...", ".k....k..", ".b....bb."}, {"...s.s...", "...kk....", "..b.bb..."}}
STRIDE := [4]int{0, 1, 0, 2}

// Sliding, falling, diving: along the pitch and across it.
FLAT := [6]string{".........bb..", "hhh.SSSTTkk..", "hhssSSSSTTs..", "hhssSSSSTTTkb", "hhh.SSSSTTskb", "....ss......."}

STEWARD := [11]string{"..xxx..", "..xxx..", "...x...", ".xxxxx.", "xxxxxxx", "xxxxxxx", "x.xxx.x", "..xxx..", "..x.x..", "..x.x..", "..x.x.."}

BALL := [4]string{".ww.", "wbww", "wwbw", ".ww."}

FONT_5: [128][5]u8

build_font :: proc() {
	f := &FONT_5
	f['A'] = {2, 5, 7, 5, 5}; f['C'] = {7, 4, 4, 4, 7}; f['D'] = {6, 5, 5, 5, 6}
	f['E'] = {7, 4, 6, 4, 7}; f['L'] = {4, 4, 4, 4, 7}; f['N'] = {7, 5, 5, 5, 5}
	f['O'] = {7, 5, 5, 5, 7}; f['R'] = {7, 5, 6, 5, 5}; f['S'] = {7, 4, 7, 1, 7}
	f['0'] = {7, 5, 5, 5, 7}; f['1'] = {2, 6, 2, 2, 7}; f['2'] = {7, 1, 7, 4, 7}
	f['3'] = {7, 1, 7, 1, 7}; f['4'] = {5, 5, 7, 1, 1}; f['5'] = {7, 4, 7, 1, 7}
	f['6'] = {7, 4, 7, 5, 7}; f['7'] = {7, 1, 1, 1, 1}; f['8'] = {7, 5, 7, 5, 7}
	f['9'] = {7, 5, 7, 1, 7}
}

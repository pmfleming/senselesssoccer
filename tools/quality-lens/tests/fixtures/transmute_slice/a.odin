package transmute_slice

import "core:slice"

Vertex :: struct {
	x, y: f32,
}

Mesh :: struct {
	vertices: [dynamic]Vertex,
	raw:      []u8,
}

fires :: proc(m: ^Mesh, floats: []f32, text: string) {
	_ = transmute([]u8)floats // want: odin.safety.transmute-slice-length
	_ = transmute([]u8)m.vertices[:] // want: odin.safety.transmute-slice-length
	_ = transmute([]Vertex)m.raw // want: odin.safety.transmute-slice-length
	_ = transmute([]u16)text // want: odin.safety.transmute-slice-length
	local: [4]u32
	_ = transmute([]u8)local[1:] // want: odin.safety.transmute-slice-length
}

clean :: proc(m: ^Mesh, floats: []f32, text: string, any_slice: []$T) {
	_ = transmute([]u8)text
	_ = transmute([]u32)floats
	_ = transmute([]i8)m.raw
	_ = slice.reinterpret([]u8, floats)
	_ = transmute(u32)floats[0]
	_ = transmute([]u8)any_slice // unknown size
	_ = transmute([4]u8)floats[0]
}

use :: proc() {
	clean(nil, nil, "", []int{})
}

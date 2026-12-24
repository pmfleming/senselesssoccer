package partial_switch

Light :: enum {
	Red,
	Yellow,
	Green,
}

Value :: union {
	int,
	bool,
}

fires :: proc(l: Light) -> int {
	#partial switch l { // want: odin.switch.needless-partial
	case .Red: return 1
	case .Yellow, .Green: return 2
	}
	#partial switch l { // want: odin.switch.needless-partial
	case Light.Red:
	case .Yellow:
	case .Green:
	case:
	}
	return 0
}

clean :: proc(l: Light, v: Value) -> int {
	#partial switch l {
	case .Red: return 1
	case .Yellow: return 2
	}
	#partial switch l {
	case .Red: return 1
	case:
	}
	switch l {
	case .Red, .Yellow, .Green:
	}
	#partial switch _ in v {
	case int:
	case bool:
	}
	return 0
}

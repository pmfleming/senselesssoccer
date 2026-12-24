package clones

Thing :: struct {
	x, y, w, h: int,
}

first :: proc(things: []Thing, limit: int) -> (total: int) {
	for thing in things {
		if thing.x > limit {
			total += thing.x * 2
		} else if thing.y > limit {
			total += thing.y * 3
		}
		area := thing.w * thing.h
		if area > 100 do total -= area
	}
	return total + 1
}

// The same code with other local names and literals.
second :: proc(items: []Thing, maximum: int) -> (sum: int) {
	for item in items {
		if item.x > maximum {
			sum += item.x * 4
		} else if item.y > maximum {
			sum += item.y * 5
		}
		size := item.w * item.h
		if size > 900 do sum -= size
	}
	return sum + 7
}

// The same shape about other fields: not a copy.
third :: proc(items: []Thing, maximum: int) -> (sum: int) {
	for item in items {
		if item.w > maximum {
			sum += item.w * 4
		} else if item.h > maximum {
			sum += item.h * 5
		}
		size := item.x * item.y
		if size > 900 do sum -= size
	}
	return sum + 7
}

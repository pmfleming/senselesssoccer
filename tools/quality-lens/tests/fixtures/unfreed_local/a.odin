package unfreed_local

import "core:fmt"
import "core:slice"
import "core:strings"

Node :: struct {
	next:  ^Node,
	value: int,
	name:  string,
}

fires :: proc(n: int) -> int {
	scratch := make([]int, n) // want: odin.memory.unfreed-local
	for i in 0 ..< n do scratch[i] = i
	slice.sort(scratch[:])

	node := new(Node) // want: odin.memory.unfreed-local
	node.value = scratch[0]

	text := fmt.aprintf("%d", n) // want: odin.memory.unfreed-local
	fmt.println(text)

	list: [dynamic]int // want: odin.memory.unfreed-local
	append(&list, n)
	return node.value + len(list)
}

freed :: proc(n: int) {
	scratch := make([]int, n)
	defer delete(scratch)
	node := new(Node)
	node.value = 1
	free(node)
	list: [dynamic]int
	defer delete(list)
	append(&list, n)
}

moved :: proc(head: ^Node, n: int) -> []int {
	node := new(Node)
	head.next = node
	named := new(Node)
	named.name = strings.clone("x")
	keep(named)
	list: [dynamic]int
	append(&list, n)
	other := make([]int, n)
	alias := other
	delete(alias)
	return list[:]
}

keep :: proc(n: ^Node) {
	kept = n
}

kept: ^Node // want: odin.state.mutable-global

elsewhere :: proc(n: int) {
	scratch := make([]int, n, context.temp_allocator)
	scratch[0] = 1
	text := strings.clone("x", allocator = context.temp_allocator)
	fmt.println(text)
	never_grown: [dynamic]int
	fmt.println(len(never_grown))
	fixed: [4]int
	fixed[0] = 1
}

inner_values :: proc(n: int) -> int {
	nodes := make([]^Node, n) // want: odin.memory.unfreed-local
	first := nodes[0]
	return first.value
}

into_another :: proc(all: ^[dynamic]^Node, n: int, allocator := context.allocator) {
	node := new(Node)
	append(all, node)
	list: [dynamic]int
	list.allocator = allocator
	append(&list, n)
}

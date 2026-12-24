package main

import "core:path/filepath"
import "core:strings"
import "core:testing"

SOURCE_DIR :: #directory + "/../../tests/source"

@(test)
advice_follows_the_frame :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	path, _ := filepath.clean(SOURCE_DIR)
	a, problem := advise(path, {"run"}, nil)
	expect(t, problem, "")
	if !testing.expect_value(t, len(a), 3) do return
	expect(t, a[0].text, "new allocates on the heap")
	expect(t, a[0].procedure, "run")
	expect(t, a[0].guarded, false)
	expect(t, a[1].procedure, "tick")
	expect(t, a[1].guarded, true)
	expect(t, a[2].procedure, "resize")
	expect(t, a[2].guarded, true)

	a, problem = advise(path, {"leaky"}, nil)
	if !testing.expect_value(t, len(a), 1) do return
	testing.expect(t, strings.contains(a[0].text, "never calls free_all"))

	_, problem = advise(path, {"gone"}, nil)
	testing.expect(t, problem != "")
}

package discarded_error

import "core:fmt"
import "core:io"
import "core:os"
import "core:strings"
import "core:sys/posix"

Parse_Error :: enum {
	None,
	Bad,
}

parse :: proc(s: string) -> (value: int, err: Parse_Error) {
	return len(s), .None
}

Codec :: struct {
	flush: proc(self: ^Codec) -> Parse_Error,
}

fires :: proc(c: ^Codec) {
	parse("1") // want: odin.error.discarded
	os.remove("x") // want: odin.error.discarded
	c.flush(c) // want: odin.error.discarded
	c->flush() // want: odin.error.discarded
	posix.ftruncate(0, 1) // want: odin.error.discarded
}

clean :: proc(c: ^Codec, b: ^strings.Builder, f: ^os.File) -> Parse_Error {
	defer os.close(f)
	_, _ = parse("1")
	_ = os.remove("x")
	if _, err := parse("2"); err != .None do return err
	value := parse("3") or_return
	fmt.println(value) // returns only a count
	strings.write_string(b, "x") // an allocator error, not reported
	list: [dynamic]int
	defer delete(list)
	append(&list, 1)
	return .None
}

conventional :: proc(f: ^os.File, w: io.Writer) {
	os.close(f)
	io.write_string(w, "x")
	io.flush(w) // want: odin.error.discarded
}

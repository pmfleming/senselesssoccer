package tests

import "../lens"
import "core:mem/virtual"
import "core:strings"
import "core:fmt"
import "core:testing"

// oqlens allocates from one arena for the life of the command; each test does
// the same, so that the runner's memory report stays meaningful.
Arena :: virtual.Arena

@(test)
glob_segments :: proc(t: ^testing.T) {
	Case :: struct {
		pattern, path: string,
		want:          bool,
	}
	cases := [?]Case {
		{"src/*.odin", "src/a.odin", true},
		{"src/*.odin", "src/sub/a.odin", false},
		{"src/**", "src/sub/a.odin", true},
		{"src/**", "src", true},
		{"**/tests/**", "a/b/tests/c.odin", true},
		{"**/tests/**", "tests/c.odin", true},
		{"**/*_test.odin", "a_test.odin", true},
		{"**/*_test.odin", "a_tests.odin", false},
		{"vendor:raylib", "vendor:raylib/rlgl", false},
		{"vendor:*", "vendor:raylib", true},
		{"vendor:**", "vendor:raylib/rlgl", true},
		{"vendor:*/**", "vendor:raylib/rlgl", true},
		{"vendor:*/**", "vendor:raylib", true},
		{"s?m.odin", "sim.odin", true},
		{"a*b*c", "axxbyyc", true},
		{"a*b*c", "axxbyy", false},
	}
	for c in cases {
		testing.expectf(t, lens.glob_match(c.pattern, c.path) == c.want, "%q against %q", c.pattern, c.path)
	}
}

@(test)
config_overrides_defaults :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)

	config := lens.default_config()
	problem := lens.parse_config(
		&config,
		`{
			version: 1, // comments are allowed
			limits: {cognitive: 9},
			gates: {test: "optional"},
			architecture: [{id: "sim", files: ["sim.odin"], deny_imports: ["core:os"]}],
		}`,
	)
	testing.expect_value(t, problem, "")
	testing.expect_value(t, config.limits.cognitive, 9)
	testing.expect_value(t, config.limits.cyclomatic, 20)
	testing.expect_value(t, config.gates.test, "optional")
	testing.expect_value(t, config.gates.check, "required")
	testing.expect_value(t, config.architecture[0].level, "error")
}

@(test)
config_rejects_mistakes :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)

	Case :: struct {
		text, want: string,
	}
	cases := [?]Case {
		{`{limts: {}}`, `unknown field "limts"`},
		{`{limits: {cognitve: 3}}`, `unknown field "limits.cognitve"`},
		{`{architecture: [{id: "a", files: ["a"], deny_import: ["b"]}]}`, `unknown field "architecture[0].deny_import"`},
		{`{rules: {"odin.no.such-rule": {level: "off"}}}`, "unknown rule"},
		{`{gates: {test: "maybe"}}`, "gates.test"},
		{`{version: 2}`, "version 2"},
		{`{architecture: [{id: "a", files: ["a"]}]}`, "denies nothing"},
		{`{limits: `, "not valid JSON5"},
		{`{timeout_seconds: "ten"}`, "wrong type"},
	}
	for c in cases {
		config := lens.default_config()
		problem := lens.parse_config(&config, c.text)
		testing.expectf(t, strings.contains(problem, c.want), "%s gave %q, want %q", c.text, problem, c.want)
	}
}

@(test)
example_configs_are_valid :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	for name in ([?]string{"examples/oqlens", "examples/senselesssoccer", "oqlens"}) {
		_, problem := lens.load_config(fmt.aprintf("%s/../%s.json5", #directory, name))
		testing.expect_value(t, problem, "")
	}
}

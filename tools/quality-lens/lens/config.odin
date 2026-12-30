package lens

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:reflect"
import "core:strings"

CONFIG_VERSION :: 1
CONFIG_NAME :: "oqlens.json5"

// Every field is optional in the file. Unknown fields are rejected, because a
// misspelt setting that is silently ignored looks like one that is in force.
Config :: struct {
	version:              int `json:"version"`,
	project_root:         string `json:"project_root"`,
	output_dir:           string `json:"output_dir"`,
	packages:             []string `json:"packages"`,
	exclude:              []string `json:"exclude"`,
	test_files:           []string `json:"test_files"`,
	debug_files:          []string `json:"debug_files"`, // tools for developers that ship inside the program
	collections:          map[string]string `json:"collections"`,
	odin_args:            []string `json:"odin_args"`,
	timeout_seconds:      int `json:"timeout_seconds"`,
	baseline:             string `json:"baseline"`,
	fail_on:              string `json:"fail_on"`, // new findings of this level or above fail the command
	require_complete:     bool `json:"require_complete"`, // missing evidence is not a pass
	gates:                Gate_Config `json:"gates"`,
	coverage:             Coverage_Config `json:"coverage"`,
	limits:               Limits `json:"limits"`,
	clones:               Clone_Config `json:"clones"`,
	rules:                map[string]Rule_Setting `json:"rules"`,
	architecture:         []Architecture_Rule `json:"architecture"`,
}

// Each gate is "required", "optional" or "off".
Gate_Config :: struct {
	format:             string `json:"format"`,
	check:              string `json:"check"`,
	vet:                string `json:"vet"`,
	test:               string `json:"test"`,
	test_sanitized:     string `json:"test_sanitized"`,
	vet_flags:          []string `json:"vet_flags"`,
	sanitizer:          string `json:"sanitizer"`,
	fail_on_bad_memory: bool `json:"fail_on_bad_memory"`,
}

// Which tests to run under kcov: every @(test), and programs that test
// themselves when they are given some arguments.
Coverage_Config :: struct {
	mode:     string `json:"mode"`, // "required", "optional" or "off"
	per_test: bool `json:"per_test"`, // run each @(test) by itself, to tell what it adds
	runs:     []Coverage_Run `json:"runs"`,
}

Coverage_Run :: struct {
	name:         string `json:"name"`,
	package_path: string `json:"package"`,
	args:         []string `json:"args"`,
	file:         string `json:"file"`, // left out in revisions that do not have this file
}

// A measurement above its limit is a signal: a reason to look, not a defect.
// Zero switches a limit off.
Limits :: struct {
	level:                string `json:"level"`,
	cyclomatic:           int `json:"cyclomatic"`,
	cognitive:            int `json:"cognitive"`,
	effort:               f64 `json:"effort"`,
	locality:             f64 `json:"locality"`, // the least a product file should have
	nesting:              int `json:"nesting"`,
	parameters:           int `json:"parameters"`,
	statements:           int `json:"statements"`,
	file_lines:           int `json:"file_lines"`,
	duplication_percent:  f64 `json:"duplication_percent"`,
}

Clone_Config :: struct {
	min_tokens: int `json:"min_tokens"`,
	min_lines:  int `json:"min_lines"`,
}

Rule_Setting :: struct {
	level:   string `json:"level"`, // "error", "warning", "info" or "off"; empty keeps the default
	exclude: []string `json:"exclude"`, // files the rule does not report on
}

// Files matching `files` must not import packages matching `deny_imports`, nor
// use declarations from files matching `deny_files`.
Architecture_Rule :: struct {
	id:           string `json:"id"`,
	files:        []string `json:"files"`,
	except:       []string `json:"except"`,
	deny_imports: []string `json:"deny_imports"`,
	deny_files:   []string `json:"deny_files"`,
	reason:       string `json:"reason"`,
	level:        string `json:"level"`,
}

DEFAULT_VET_FLAGS := []string {
	"-vet",
	"-vet-style",
	"-vet-semicolon",
	"-vet-using-param",
	"-vet-uninitialized",
	"-vet-nil-deref",
	"-vet-atomic-access",
	"-vet-unused-procedures",
}

DEFAULT_TEST_FILES := []string{"**/*_test.odin", "**/tests/**"}

default_config :: proc() -> Config {
	return Config {
		version = CONFIG_VERSION,
		project_root = ".",
		test_files = DEFAULT_TEST_FILES,
		timeout_seconds = 120,
		fail_on = "warning",
		require_complete = true,
		gates = {
			format = "required",
			check = "required",
			vet = "required",
			test = "required",
			test_sanitized = "off",
			vet_flags = DEFAULT_VET_FLAGS,
			sanitizer = "address",
			fail_on_bad_memory = true,
		},
		coverage = {mode = "optional", per_test = true},
		limits = {
			level = "info",
			cyclomatic = 20,
			cognitive = 11,
			effort = 100_000,
			locality = 97,
			nesting = 4,
			parameters = 7,
			statements = 60,
			file_lines = 1000,
			duplication_percent = 5,
		},
		clones = {min_tokens = 60, min_lines = 4},
	}
}

load_config :: proc(path: string) -> (config: Config, problem: string) {
	config = default_config()
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil do return config, fmt.aprintf("cannot read %s: %v", path, read_err)
	problem = parse_config(&config, string(data))
	if problem != "" do problem = fmt.aprintf("%s: %s", path, problem)
	return
}

parse_config :: proc(config: ^Config, text: string) -> (problem: string) {
	value, parse_err := json.parse_string(text, .JSON5, true)
	if parse_err != .None do return fmt.aprintf("not valid JSON5: %v", parse_err)
	if _, is_object := value.(json.Object); !is_object do return "the config must be an object"
	if unknown := unknown_field(value, type_info_of(Config), ""); unknown != "" {
		return fmt.aprintf("unknown field %q", unknown)
	}
	if err := json.unmarshal_string(text, config, .JSON5); err != nil {
		return fmt.aprintf("a field has the wrong type: %v", err)
	}
	return validate_config(config)
}

@(private = "file")
validate_config :: proc(config: ^Config) -> (problem: string) {
	one_of :: proc(field, value: string, allowed: ..string) -> string {
		for a in allowed do if a == value do return ""
		return fmt.aprintf("%s is %q, expected one of %s", field, value, strings.join(allowed, ", "))
	}
	if config.version != CONFIG_VERSION {
		return fmt.aprintf("version %d is not supported, expected %d", config.version, CONFIG_VERSION)
	}
	if config.timeout_seconds <= 0 do return "timeout_seconds must be positive"
	if config.clones.min_tokens < 20 do return "clones.min_tokens must be at least 20"
	if config.clones.min_lines < 1 do return "clones.min_lines must be at least 1"
	problem = one_of("fail_on", config.fail_on, "error", "warning")
	if problem != "" do return
	problem = one_of("limits.level", config.limits.level, "error", "warning", "info")
	if problem != "" do return
	gates := [?][2]string {
		{"gates.format", config.gates.format},
		{"gates.check", config.gates.check},
		{"gates.vet", config.gates.vet},
		{"gates.test", config.gates.test},
		{"gates.test_sanitized", config.gates.test_sanitized},
		{"coverage.mode", config.coverage.mode},
	}
	for gate in gates {
		problem = one_of(gate[0], gate[1], "required", "optional", "off")
		if problem != "" do return
	}
	problem = one_of("gates.sanitizer", config.gates.sanitizer, "address", "memory", "thread")
	if problem != "" do return
	for id, setting in config.rules {
		if !rule_exists(id) do return fmt.aprintf("rules names an unknown rule %q", id)
		problem = one_of(fmt.aprintf("rules[%q].level", id), setting.level, "", "error", "warning", "info", "off")
		if problem != "" do return
	}
	for run in config.coverage.runs do if run.name == "" || run.package_path == "" do return "each of coverage.runs needs a name and a package"
	ids := make(map[string]bool)
	for &rule, i in config.architecture {
		if rule.id == "" do return fmt.aprintf("architecture[%d] has no id", i)
		if ids[rule.id] do return fmt.aprintf("architecture rule %q is defined twice", rule.id)
		ids[rule.id] = true
		if len(rule.files) == 0 do return fmt.aprintf("architecture rule %q has no files", rule.id)
		if len(rule.deny_imports) + len(rule.deny_files) == 0 {
			return fmt.aprintf("architecture rule %q denies nothing", rule.id)
		}
		if rule.level == "" do rule.level = "error"
		problem = one_of(fmt.aprintf("architecture rule %q level", rule.id), rule.level, "error", "warning", "info")
		if problem != "" do return
	}
	return ""
}

// Returns the dotted path of the first object key that no struct field reads.
@(private = "file")
unknown_field :: proc(value: json.Value, type: ^runtime.Type_Info, path: string) -> string {
	#partial switch v in value {
	case json.Object:
		#partial switch info in runtime.type_info_base(type).variant {
		case runtime.Type_Info_Struct:
			keys: for key, child in v {
				child_path := key if path == "" else fmt.aprintf("%s.%s", path, key)
				for field in reflect.struct_fields_zipped(type.id) {
					if reflect.struct_tag_get(field.tag, "json") != key do continue
					if found := unknown_field(child, field.type, child_path); found != "" do return found
					continue keys
				}
				return child_path
			}
		case runtime.Type_Info_Map:
			for key, child in v {
				if found := unknown_field(child, info.value, fmt.aprintf("%s[%q]", path, key)); found != "" do return found
			}
		}
	case json.Array:
		if info, is_slice := runtime.type_info_base(type).variant.(runtime.Type_Info_Slice); is_slice {
			for child, i in v {
				if found := unknown_field(child, info.elem, fmt.aprintf("%s[%d]", path, i)); found != "" do return found
			}
		}
	}
	return ""
}

// Finds the config in `start` or the nearest parent directory.
find_config :: proc(start: string) -> (path: string, ok: bool) {
	dir := start
	for {
		path = fmt.aprintf("%s/%s", dir, CONFIG_NAME)
		if os.is_file(path) do return path, true
		parent := os.dir(dir)
		if parent == dir || parent == "" || parent == "." do return "", false
		dir = parent
	}
}

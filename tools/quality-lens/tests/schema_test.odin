package tests

import "../lens"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:reflect"
import "core:strings"
import "core:testing"

@(private = "file")
read_schema :: proc(t: ^testing.T, name: string) -> json.Value {
	data, read_err := os.read_entire_file(fmt.aprintf("%s/../contracts/%s.schema.json", #directory, name), context.allocator)
	testing.expectf(t, read_err == nil, "%s: %v", name, read_err)
	value, parse_err := json.parse(data, .JSON, true)
	testing.expectf(t, parse_err == .None, "%s: %v", name, parse_err)
	return value
}

// The part of JSON Schema that the contracts use. Returns the first mismatch.
@(private = "file")
mismatch :: proc(value, schema, root: json.Value, path: string) -> string {
	rules := schema.(json.Object)
	if ref, has_ref := rules["$ref"].(string); has_ref {
		return mismatch(value, root.(json.Object)["$defs"].(json.Object)[strings.trim_prefix(ref, "#/$defs/")], root, path)
	}
	if expected, has_const := rules["const"]; has_const && fmt.aprint(expected) != fmt.aprint(value) {
		return fmt.aprintf("%s is %v, want %v", path, value, expected)
	}
	if allowed, has_enum := rules["enum"].(json.Array); has_enum {
		found := false
		for a in allowed do found ||= fmt.aprint(a) == fmt.aprint(value)
		if !found do return fmt.aprintf("%s is %v, want one of %v", path, value, allowed)
	}
	#partial switch v in value {
	case json.Object:
		if type := rules["type"].(string); type != "object" do return fmt.aprintf("%s is an object, want %s", path, type)
		if required, has_required := rules["required"].(json.Array); has_required {
			for name in required do if name.(string) not_in v do return fmt.aprintf("%s.%v is missing", path, name)
		}
		properties := rules["properties"].(json.Object) or_else nil
		for key, child in v {
			child_path := fmt.aprintf("%s.%s", path, key)
			child_schema, known := properties[key]
			if !known do child_schema = rules["additionalProperties"]
			if _, is_object := child_schema.(json.Object); !is_object do return fmt.aprintf("%s is not in the schema", child_path)
			if problem := mismatch(child, child_schema, root, child_path); problem != "" do return problem
		}
	case json.Array:
		if type := rules["type"].(string); type != "array" do return fmt.aprintf("%s is an array, want %s", path, type)
		for child, i in v {
			if problem := mismatch(child, rules["items"], root, fmt.aprintf("%s[%d]", path, i)); problem != "" do return problem
		}
	case:
		type, has_type := rules["type"].(string)
		if !has_type do return ""
		ok: bool
		#partial switch _ in value {
		case json.Integer: ok = type == "integer" || type == "number"
		case json.Float: ok = type == "number"
		case json.String: ok = type == "string"
		case json.Boolean: ok = type == "boolean"
		}
		if !ok do return fmt.aprintf("%s is %v, want %s", path, value, type)
	}
	return ""
}

@(test)
reports_match_their_schema :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	defer lens.runner_destroy(&runner)
	schema := read_schema(t, "report")
	for name in ([?]string{"architecture", "gates_bad", "discarded_error"}) {
		project := load_fixture(t, &runner, name, fixture_config())
		report := lens.analyse(project, "check", {.Gates, .Measurements, .Findings})
		lens.decide(&report, project.config)
		path := fmt.aprintf("%s/report.json", runner.temp_dir)
		testing.expect_value(t, lens.write_json(path, report), "")
		testing.expect_value(t, file_mismatch(path, schema), "")
		testing.expect_value(t, lens.write_baseline(path, report.findings), "")
		testing.expect_value(t, file_mismatch(path, read_schema(t, "baseline")), "")
	}
}

@(private = "file")
file_mismatch :: proc(path: string, schema: json.Value) -> string {
	data, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil do return fmt.aprint(read_err)
	value, parse_err := json.parse(data, .JSON5, true)
	if parse_err != .None do return fmt.aprint(parse_err)
	return mismatch(value, schema, schema, "$")
}

@(test)
config_schema_names_every_setting :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	compare_fields(t, read_schema(t, "config"), type_info_of(lens.Config), "$")
}

@(private = "file")
compare_fields :: proc(t: ^testing.T, schema: json.Value, type: ^runtime.Type_Info, path: string) {
	rules := schema.(json.Object)
	#partial switch info in runtime.type_info_base(type).variant {
	case runtime.Type_Info_Struct:
		properties := rules["properties"].(json.Object) or_else nil
		testing.expectf(t, len(properties) == int(info.field_count), "%s has %d settings in the schema and %d in the code", path, len(properties), info.field_count)
		for field in reflect.struct_fields_zipped(type.id) {
			name := reflect.struct_tag_get(field.tag, "json")
			child, found := properties[name]
			testing.expectf(t, found, "%s.%s is not in the schema", path, name)
			if found do compare_fields(t, child, field.type, fmt.aprintf("%s.%s", path, name))
		}
	case runtime.Type_Info_Map: compare_fields(t, rules["additionalProperties"], info.value, path)
	case runtime.Type_Info_Slice: compare_fields(t, rules["items"], info.elem, path)
	}
}

@(test)
example_configs_are_valid :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	schema := read_schema(t, "config")
	for name in ([?]string{"oqlens", "senselesssoccer"}) {
		path := fmt.aprintf("%s/../examples/%s.json5", #directory, name)
		_, problem := lens.load_config(path)
		testing.expect_value(t, problem, "")
		testing.expect_value(t, file_mismatch(path, schema), "")
	}
}

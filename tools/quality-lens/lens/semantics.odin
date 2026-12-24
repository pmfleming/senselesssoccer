package lens

import "core:encoding/json"
import "core:fmt"
import tf "core:odin/tool-format"
import "core:odin/ast"
import "core:os"
import "core:strings"

// What the compiler resolved for one file, read from `odin check
// -export-semantics`. The parser alone cannot name a type or tell which
// declaration an identifier refers to.
File_Semantics :: struct {
	data:     ^tf.Semantics,
	exported: ^tf.Exported_File,
}

Diagnostics_Summary :: struct {
	errors:   [dynamic]tf.Diagnostic,
	warnings: [dynamic]tf.Diagnostic,
	parsed:   bool,
}

parse_diagnostics :: proc(text: string) -> (summary: Diagnostics_Summary) {
	if strings.trim_space(text) == "" {
		summary.parsed = true
		return
	}
	diagnostics: tf.Diagnostics
	if err := json.unmarshal_string(text, &diagnostics); err != nil do return
	summary.parsed = true
	for diagnostic in diagnostics.errors {
		append(&summary.warnings if diagnostic.type == "warning" else &summary.errors, diagnostic)
	}
	return
}

// Arguments every compiler run shares, so that all evidence is about the same
// build of the program.
compiler_arguments :: proc(p: ^Project, command: string, pkg: ^Package) -> [dynamic]string {
	arguments := make([dynamic]string)
	append(&arguments, "odin", command, pkg.fullpath)
	for name, path in p.config.collections {
		append(&arguments, fmt.aprintf("-collection:%s=%s", name, resolve_from_root(p, path)))
	}
	append(&arguments, ..p.config.odin_args)
	return arguments
}

resolve_from_root :: proc(p: ^Project, path: string) -> string {
	return path if os.is_absolute_path(path) else fmt.aprintf("%s/%s", p.root, path)
}

load_semantics :: proc(p: ^Project) {
	outputs := make([]string, len(p.packages))
	commands := make([][]string, len(p.packages))
	for pkg, i in p.packages {
		outputs[i] = temp_path(p.runner, ".json")
		arguments := compiler_arguments(p, "check", pkg)
		append(&arguments, "-export-semantics:json", fmt.aprintf("-export-semantics-file:%s", outputs[i]))
		append(&arguments, "-json-errors", "-max-error-count:10000")
		if !pkg.program do append(&arguments, "-no-entry-point")
		commands[i] = arguments[:]
	}
	for result, i in run_commands(p.runner, commands) do read_package_semantics(p, p.packages[i], result, outputs[i])
}

@(private = "file")
read_package_semantics :: proc(p: ^Project, pkg: ^Package, result: Command_Result, output: string) {
	if result.status != .Exited {
		add_gap(p, pkg.path, "no type information: %s", result.reason)
		return
	}
	text, readable := read_text(output)
	if !readable {
		add_gap(p, pkg.path, "no type information: %s", describe_failure(result))
		return
	}
	data := new(tf.Semantics)
	if err := tf.unmarshal_semantics(transmute([]u8)text, data); err != nil {
		add_gap(p, pkg.path, "no type information: the compiler's export could not be read (%v)", err)
		return
	}
	if result.exit_code != 0 {
		add_gap(p, pkg.path, "type information is incomplete: %s", describe_failure(result))
	}
	uncovered := 0
	files: for file in pkg.files {
		if file.broken || file.ignored do continue
		for &exported in data.exported {
			if exported.file < 0 || data.files[exported.file] != file.fullpath do continue
			file.semantics = new(File_Semantics)
			file.semantics^ = {data, &exported}
			continue files
		}
		uncovered += 1
	}
	if uncovered > 0 {
		add_gap(p, pkg.path, "%d of %d files are not part of this build target, so rules that need types skip them", uncovered, len(pkg.files))
	}
}

describe_failure :: proc(result: Command_Result) -> string {
	summary := parse_diagnostics(result.stderr)
	if summary.parsed && len(summary.errors) > 0 {
		first := summary.errors[0]
		message := first.msgs[0] if len(first.msgs) > 0 else "error"
		return fmt.aprintf("%d compiler errors, first: %s:%d: %s", len(summary.errors), os.base(first.pos.file), first.pos.line, message)
	}
	if line := first_line(result.stderr); line != "" do return line
	return fmt.aprintf("exit code %d", result.exit_code)
}

// The entities an identifier refers to. More than one when instantiations of
// a generic procedure disagree.
entities_at :: proc(file: ^Source_File, offset: int) -> []tf.Ident {
	if file.semantics == nil do return nil
	return tf.find_idents(file.semantics.exported.uses, offset)
}

// The single entity an identifier refers to, or nil when it is unknown or
// ambiguous.
entity_at :: proc(file: ^Source_File, offset: int) -> ^tf.Entity {
	if file.semantics == nil do return nil
	found: ^tf.Entity
	for pairs in ([2][]i32{file.semantics.exported.uses, file.semantics.exported.definitions}) {
		for ident in tf.find_idents(pairs, offset) {
			entity := &file.semantics.data.entities[ident.entity]
			if found != nil && found != entity do return nil
			found = entity
		}
	}
	return found
}

entity_type :: proc(file: ^Source_File, entity: ^tf.Entity) -> string {
	if entity == nil || entity.type < 0 do return ""
	return file.semantics.data.types[entity.type]
}

entity_key :: proc(file: ^Source_File, entity: ^tf.Entity) -> (key: Decl_Key, ok: bool) {
	if entity == nil || entity.file < 0 do return
	return {file.semantics.data.files[entity.file], entity.offset}, true
}

// Whether the compiler skipped this position, as in a `when` branch for
// another platform. Nothing is known about names there.
is_inactive :: proc(file: ^Source_File, offset: int) -> bool {
	if file.semantics == nil do return true
	ranges := file.semantics.exported.inactive
	for i := 0; i + 1 < len(ranges); i += 2 {
		if int(ranges[i]) <= offset && offset < int(ranges[i + 1]) do return true
	}
	return false
}

// The entity a call reaches, for `f()`, `pkg.f()` and `x->f()`.
callee_entity :: proc(file: ^Source_File, call: ^ast.Call_Expr) -> ^tf.Entity {
	ident := callee_ident(call)
	return entity_at(file, ident.pos.offset) if ident != nil else nil
}

callee_ident :: proc(call: ^ast.Call_Expr) -> ^ast.Ident {
	#partial switch callee in ast.unparen_expr(call.expr).derived {
	case ^ast.Ident: return callee
	case ^ast.Selector_Expr: return callee.field
	}
	return nil
}

// Splits a compiler type such as "proc(int, []T) -> (int, Error)".
Proc_Signature :: struct {
	params:  []string,
	results: []string,
}

parse_signature :: proc(type: string) -> (signature: Proc_Signature, ok: bool) {
	if !strings.has_prefix(type, "proc") do return
	open := strings.index_byte(type, '(')
	if open < 0 do return
	close := matching_bracket(type, open)
	if close < 0 do return
	signature.params = split_types(type[open + 1:close])
	rest := strings.trim_space(type[close + 1:])
	if strings.has_prefix(rest, "->") {
		results := strings.trim_space(rest[2:])
		if strings.has_prefix(results, "(") {
			end := matching_bracket(results, 0)
			if end < 0 do return
			results = results[1:end]
		}
		if results != "!" do signature.results = split_types(results)
	}
	return signature, true
}

@(private = "file")
matching_bracket :: proc(s: string, open: int) -> int {
	depth := 0
	for i in open ..< len(s) {
		switch s[i] {
		case '(', '[', '{': depth += 1
		case ')', ']', '}':
			depth -= 1
			if depth == 0 do return i
		}
	}
	return -1
}

@(private = "file")
split_types :: proc(s: string) -> []string {
	parts := make([dynamic]string)
	depth, start := 0, 0
	for i in 0 ..< len(s) {
		switch s[i] {
		case '(', '[', '{': depth += 1
		case ')', ']', '}': depth -= 1
		case ',':
			if depth == 0 {
				append(&parts, strings.trim_space(s[start:i]))
				start = i + 1
			}
		}
	}
	if last := strings.trim_space(s[start:]); last != "" do append(&parts, last)
	return parts[:]
}

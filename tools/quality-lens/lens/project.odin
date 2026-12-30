package lens

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:odin/tokenizer"
import "core:os"
import "core:slice"
import "core:strings"

// From strictest to most lenient: what the program ships, tools for its developers, tests.
Code_Class :: enum {
	Project,
	Debug,
	Test,
}

Source_File :: struct {
	path:         string, // relative to the project root, with forward slashes
	fullpath:     string,
	src:          string,
	pkg:          ^Package,
	ast:          ^ast.File,
	tree:         []Tree_Node,
	tokens:       []tokenizer.Token, // without comments and semicolons
	lines:        []Line_Kind,
	procs:        [dynamic]^Procedure,
	class:        Code_Class,
	source_lines: int, // lines that are not blank
	broken:       bool, // it does not parse, so its tree is not trusted
	ignored:      bool, // tagged #+build ignore: a script of its own, not part of the package
	semantics:    ^File_Semantics, // nil when the compiler did not cover the file
}

Procedure :: struct {
	file:        ^Source_File,
	name:        string, // qualified by enclosing procedures: "outer.inner"
	name_offset: int, // of the declaring identifier, or of the literal when anonymous
	line:        int,
	end_line:    int,
	node:        int, // index of the Proc_Lit in the file's tree
	lit:         ^ast.Proc_Lit,
	decl:        ^ast.Value_Decl, // nil when anonymous
	is_test:     bool,
	class:       Code_Class,
	metrics:     Procedure_Metrics,
}

Package :: struct {
	path:     string, // relative to the project root
	fullpath: string,
	name:     string,
	files:    [dynamic]^Source_File,
	program:  bool, // declares main
}

// Evidence that is missing. A gap makes the report partial; it is never
// counted as a clean result.
Gap :: struct {
	scope:  string `json:"scope"`,
	reason: string `json:"reason"`,
}

Decl_Key :: struct {
	path:   string, // absolute
	offset: int,
}

Project :: struct {
	root:         string,
	config:       Config,
	runner:       ^Runner,
	packages:     [dynamic]^Package,
	files:        [dynamic]^Source_File,
	procs:        [dynamic]^Procedure,
	proc_by_decl: map[Decl_Key]^Procedure,
	gaps:         [dynamic]Gap,
	excluding:    map[string]bool, // the exclude patterns that matched something
}

add_gap :: proc(p: ^Project, scope, format: string, args: ..any) {
	append(&p.gaps, Gap{scope = scope, reason = fmt.aprintf(format, ..args)})
}

load_project :: proc(root: string, config: Config, runner: ^Runner) -> (p: ^Project, problem: string) {
	p = new(Project)
	p.config, p.runner = config, runner
	absolute, err := os.get_absolute_path(root, context.allocator)
	if err != nil do return p, fmt.aprintf("cannot resolve %s: %v", root, err)
	if !os.is_directory(absolute) do return p, fmt.aprintf("%s is not a directory", absolute)
	p.root = strings.trim_right(absolute, "/")

	dirs, find_problem := package_directories(p)
	if find_problem != "" do return p, find_problem
	for dir in dirs {
		if problem = load_package(p, dir); problem != "" do return
	}
	if len(p.files) == 0 do return p, fmt.aprintf("no .odin files under %s", p.root)
	return
}

@(private = "file")
package_directories :: proc(p: ^Project) -> (dirs: []string, problem: string) {
	found := make([dynamic]string)
	if len(p.config.packages) > 0 {
		for path in p.config.packages {
			full := strings.trim_right(fmt.aprintf("%s/%s", p.root, path), "/")
			if path == "." do full = p.root
			if !os.is_directory(full) do return nil, fmt.aprintf("configured package %q is not a directory", path)
			append(&found, full)
		}
		return found[:], ""
	}
	pending := make([dynamic]string)
	append(&pending, p.root)
	for len(pending) > 0 {
		dir := pop(&pending)
		entries, err := os.read_all_directory_by_path(dir, context.allocator)
		if err != nil {
			add_gap(p, relative_path(p, dir), "directory could not be read: %v", err)
			continue
		}
		has_source := false
		for entry in entries {
			full := fmt.aprintf("%s/%s", dir, entry.name)
			if strings.has_prefix(entry.name, ".") || is_excluded(p, relative_path(p, full)) do continue
			#partial switch entry.type {
			case .Directory: append(&pending, full)
			case .Regular: has_source ||= strings.has_suffix(entry.name, ".odin")
			}
		}
		if has_source do append(&found, dir)
	}
	slice.sort(found[:])
	return found[:], ""
}

@(private = "file")
is_excluded :: proc(p: ^Project, path: string) -> (excluded: bool) {
	for pattern in p.config.exclude do if glob_match(pattern, path) do excluded, p.excluding[pattern] = true, true
	return
}

// Patterns of the config that match nothing. That can be meant, as for files
// of an older revision, or be a misspelling that switches the setting off.
idle_patterns :: proc(p: ^Project) -> []string {
	idle := make([dynamic]string)
	for pattern in p.config.exclude do if !p.excluding[pattern] do append(&idle, fmt.aprintf("exclude %q", pattern))
	note :: proc(p: ^Project, idle: ^[dynamic]string, setting: string, patterns: []string) {
		search: for pattern in patterns {
			for file in p.files do if glob_match(pattern, file.path) do continue search
			append(idle, fmt.aprintf("%s %q", setting, pattern))
		}
	}
	if raw_data(p.config.test_files) != raw_data(DEFAULT_TEST_FILES) do note(p, &idle, "test_files", p.config.test_files)
	note(p, &idle, "debug_files", p.config.debug_files)
	for run in p.config.coverage.runs do if run.file != "" do note(p, &idle, "coverage.runs file", {run.file})
	for id, setting in p.config.rules do note(p, &idle, fmt.aprintf("rules[%q].exclude", id), setting.exclude)
	slice.sort(idle[:])
	return idle[:]
}

relative_path :: proc(p: ^Project, full: string) -> string {
	if full == p.root do return "."
	if strings.has_prefix(full, p.root) && len(full) > len(p.root) && full[len(p.root)] == '/' {
		return full[len(p.root) + 1:]
	}
	return full
}

@(private = "file")
load_package :: proc(p: ^Project, dir: string) -> (problem: string) {
	entries, err := os.read_all_directory_by_path(dir, context.allocator)
	if err != nil do return fmt.aprintf("cannot read %s: %v", dir, err)
	names := make([dynamic]string)
	for entry in entries {
		if entry.type != .Directory && strings.has_suffix(entry.name, ".odin") do append(&names, entry.name)
	}
	slice.sort(names[:])

	pkg := new(Package)
	pkg.fullpath, pkg.path = dir, relative_path(p, dir)
	for name in names {
		full := fmt.aprintf("%s/%s", dir, name)
		path := relative_path(p, full)
		if is_excluded(p, path) do continue
		src, read_err := os.read_entire_file(full, context.allocator)
		if read_err != nil {
			add_gap(p, path, "could not be read: %v", read_err)
			continue
		}
		file := new(Source_File)
		file.path, file.fullpath, file.src, file.pkg = path, full, string(src), pkg
		file.class = .Test if glob_match_any(p.config.test_files, path) else .Debug if glob_match_any(p.config.debug_files, path) else .Project
		parse_source(p, file)
		append(&pkg.files, file)
		append(&p.files, file)
		if pkg.name == "" && file.ast.pkg_name != "" do pkg.name = file.ast.pkg_name
		for procedure in file.procs {
			append(&p.procs, procedure)
			if procedure.decl != nil do p.proc_by_decl[{full, procedure.name_offset}] = procedure
			if procedure.name == "main" && !file.ignored do pkg.program = true
		}
	}
	if len(pkg.files) > 0 do append(&p.packages, pkg)
	return ""
}

parse_source :: proc(p: ^Project, file: ^Source_File) {
	scan_source(file)
	errors := make([dynamic]string)
	{
		context.user_ptr = &errors
		handler :: proc(pos: tokenizer.Pos, format: string, args: ..any) {
			list := (^[dynamic]string)(context.user_ptr)
			append(list, fmt.aprintf("line %d: %s", pos.line, fmt.aprintf(format, ..args)))
		}
		odin_parser := parser.default_parser()
		odin_parser.err, odin_parser.warn = handler, nil
		file.ast = ast.new(ast.File, tokenizer.Pos{}, tokenizer.Pos{})
		file.ast.src, file.ast.fullpath = file.src, file.fullpath
		parsed := parser.parse_file(&odin_parser, file.ast)
		file.broken = !parsed || file.ast.syntax_error_count > 0
	}
	if file.broken {
		reason := errors[0] if len(errors) > 0 else "unknown syntax"
		add_gap(p, file.path, "does not parse with core:odin/parser (%s)", reason)
		return
	}
	file.ignored = parser.parse_file_tags(file.ast^).ignore
	file.tree = flatten_tree(file.ast)
	collect_procedures(file)
}

@(private = "file")
collect_procedures :: proc(file: ^Source_File) {
	owner := NO_NODE
	for i in 0 ..< len(file.tree) {
		for owner != NO_NODE && file.tree[file.procs[owner].node].end <= i {
			owner = file.tree[file.procs[owner].node].owner
		}
		file.tree[i].owner = owner
		lit, is_proc := file.tree[i].node.derived.(^ast.Proc_Lit)
		if !is_proc || lit.body == nil do continue

		procedure := new(Procedure)
		procedure.file, procedure.lit, procedure.node = file, lit, i
		procedure.line, procedure.end_line = lit.pos.line, lit.end.line
		procedure.name_offset = lit.pos.offset
		procedure.class = file.class
		name := "anonymous"
		if ident, decl := declaring_name(file.tree, i); ident != nil {
			name = ident.name
			procedure.decl, procedure.name_offset, procedure.line = decl, ident.pos.offset, ident.pos.line
			if has_attribute(decl, "test") do procedure.is_test, procedure.class = true, .Test
		}
		if owner != NO_NODE {
			name = fmt.aprintf("%s.%s", file.procs[owner].name, name)
			procedure.class = max(procedure.class, file.procs[owner].class)
		}
		procedure.name = name
		// The literal belongs to the enclosing procedure; its children to itself.
		owner = len(file.procs)
		append(&file.procs, procedure)
	}
}

// The identifier in `name :: proc() {}` for the literal at `index`.
@(private = "file")
declaring_name :: proc(tree: []Tree_Node, index: int) -> (^ast.Ident, ^ast.Value_Decl) {
	parent := tree[index].parent
	if parent == NO_NODE do return nil, nil
	decl, is_decl := tree[parent].node.derived.(^ast.Value_Decl)
	if !is_decl || decl.is_mutable do return nil, nil
	for value, i in decl.values {
		if &value.expr_base != tree[index].node || i >= len(decl.names) do continue
		if ident, is_ident := decl.names[i].derived.(^ast.Ident); is_ident do return ident, decl
	}
	return nil, nil
}

has_attribute :: proc(decl: ^ast.Value_Decl, name: string) -> bool {
	for attribute in decl.attributes {
		for elem in attribute.elems {
			expr := elem
			if field, is_field := elem.derived.(^ast.Field_Value); is_field do expr = field.field
			if ident, is_ident := expr.derived.(^ast.Ident); is_ident && ident.name == name do return true
		}
	}
	return false
}

is_package_level :: proc(tree: []Tree_Node, index: int) -> bool {
	for i := tree[index].parent; i != NO_NODE; i = tree[i].parent {
		#partial switch _ in tree[i].node.derived {
		case ^ast.File, ^ast.Block_Stmt, ^ast.When_Stmt, ^ast.Foreign_Block_Decl:
		case: return false
		}
	}
	return true
}

node_text :: proc(file: ^Source_File, node: ^ast.Node) -> string {
	start, end := node.pos.offset, node.end.offset
	if start < 0 || end > len(file.src) || start >= end do return ""
	return file.src[start:end]
}

package lens

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"
import "core:strings"

// Something declared at package level, or a field or enum member of it.
Declaration :: struct {
	file:       ^Source_File,
	index:      int, // of its node in the file's tree
	line:       int,
	name:       string, // members as "Type.member"
	kind:       string, // "procedure", "group", "type", "constant", "variable", "field" or "member"
	class:      Code_Class,
	parent:     ^Declaration, // of a member: the declaration it lies in
	root:       bool, // reached from outside the source: main, @(test), @(export), a library's public names
	settled:    bool, // it has a use that no identifier shows, so nothing is claimed about it
	used_by:    [dynamic]^Declaration,
	members:    int, // fields of a type
	type:       string, // of a field, as the compiler writes it
	written_by: int, // how often it is only written
	reach:      bit_set[Reach],
}

Reach :: enum {
	Product, // without passing through test or debug code
	Debug, // without passing through test code
	Any,
}

// One identifier that names a declaration of the project.
Declaration_Use :: struct {
	file:     ^Source_File,
	from, to: ^Declaration, // from is nil outside any declaration
}

Usage_Index :: struct {
	declarations: [dynamic]^Declaration,
	uses:         [dynamic]Declaration_Use,
	by_key:       map[Decl_Key]^Declaration,
	groups:       map[[2]string]^Declaration, // procedure groups by package directory and name
	aliases:      map[string][dynamic]^Declaration, // `name :: other_name`, which the compiler shows as a use of the other
	unseen:       map[string]bool, // names spelled in code the compiler skipped
}

Unused_Declaration :: struct {
	file:   string `json:"file"`,
	line:   int `json:"line"`,
	name:   string `json:"name"`,
	kind:   string `json:"kind"`,
	class:  string `json:"class"`,
	// "unused": nothing names it. "unreachable": only unused code does.
	// "write_only": set but never read. "test_only", "debug_only": product
	// code that only tests, or only debug tools, reach.
	status: string `json:"status"`,
	lines:  int `json:"lines"`, // code lines; 0 for a member, which belongs to its type
}

Usage_Report :: struct {
	known:          bool `json:"known"`, // false when some files have no type information
	declarations:   int `json:"declarations"`,
	undecided:      int `json:"undecided"`, // nothing names them, but they may be used in a way that does not show
	inactive_lines: int `json:"inactive_lines"`, // in `when` branches this build never takes
	unused:         []Unused_Declaration `json:"unused"`,
}

unused_text :: proc(status: string) -> string {
	switch status {
	case "write_only": return "set but never read"
	case "unreachable": return "reached only from unused code"
	case "test_only": return "reached only from tests"
	case "debug_only": return "reached only from debug tools"
	}
	return "unused"
}

index_usage :: proc(p: ^Project) -> ^Usage_Index {
	index := new(Usage_Index)
	open := library_packages(p)
	for file in p.files do if !file.ignored do for node, i in file.tree {
		decl, is_decl := node.node.derived.(^ast.Value_Decl)
		if is_decl && is_package_level(file.tree, i) do collect_declaration(index, file, i, decl, open[file.pkg])
	}
	for file in p.files {
		if file.semantics == nil do for token in file.tokens do if token.kind == .Ident do index.unseen[token.text] = true
		if file.semantics != nil do collect_uses(index, file)
	}
	spread_reach(index)
	return index
}

// Packages no program of the project reaches: anyone may use their public names.
@(private = "file")
library_packages :: proc(p: ^Project) -> (open: map[^Package]bool) {
	imports := collect_imports(p)
	used := make(map[^Package]bool)
	pending := make([dynamic]^Package)
	for file in p.files do for procedure in file.procs {
		if procedure.name == "main" && procedure.class != .Test && !file.ignored do append(&pending, file.pkg)
	}
	for len(pending) > 0 {
		pkg := pop(&pending)
		if used[pkg] do continue
		used[pkg] = true
		for item in imports do if item.file.pkg == pkg && item.target != nil do append(&pending, item.target)
	}
	for pkg in p.packages do open[pkg] = !used[pkg]
	return
}

@(private = "file")
collect_declaration :: proc(index: ^Usage_Index, file: ^Source_File, at: int, decl: ^ast.Value_Decl, open: bool) {
	is_test := has_attribute(decl, "test")
	entry := is_test
	for name in ([?]string{"export", "init", "fini", "require", "linkage"}) do entry ||= has_attribute(decl, name)
	public := open && file.class == .Project && !has_attribute(decl, "private") && !is_private_file(file)
	for name, i in decl.names {
		ident, is_ident := name.derived.(^ast.Ident)
		if !is_ident || ident.name == "_" do continue
		value := decl.values[i] if i < len(decl.values) else nil
		d := add_declaration(index, file, at, ident, ident.name, declaration_kind(file, decl, value, ident))
		if is_test do d.class = .Test
		d.root = entry || public || (ident.name == "main" && d.kind == "procedure")
		if d.kind == "group" do index.groups[{file.pkg.fullpath, d.name}] = d
		if d.kind == "constant" && value != nil do #partial switch _ in ast.unparen_expr(value).derived {
		case ^ast.Ident, ^ast.Selector_Expr:
			same := index.aliases[d.name]
			append(&same, d)
			index.aliases[d.name] = same
		}
		if d.kind == "type" || d.kind == "variable" do collect_members(index, d, public)
	}
}

@(private = "file")
is_private_file :: proc(file: ^Source_File) -> bool {
	for tag in file.ast.tags do if strings.contains(tag.text, "+private") do return true
	return false
}

@(private = "file")
declaration_kind :: proc(file: ^Source_File, decl: ^ast.Value_Decl, value: ^ast.Expr, ident: ^ast.Ident) -> string {
	if decl.is_mutable do return "variable"
	if value != nil {
		#partial switch _ in ast.unparen_expr(value).derived {
		case ^ast.Proc_Lit: return "procedure"
		case ^ast.Proc_Group: return "group"
		}
	}
	if entity := entity_at(file, ident.pos.offset); entity != nil && entity.kind == .Type do return "type"
	return "constant"
}

@(private = "file")
add_declaration :: proc(index: ^Usage_Index, file: ^Source_File, at: int, ident: ^ast.Ident, name, kind: string) -> ^Declaration {
	d := new(Declaration)
	d.file, d.index, d.line, d.name, d.kind, d.class = file, at, ident.pos.line, name, kind, file.class
	append(&index.declarations, d)
	index.by_key[{file.fullpath, ident.pos.offset}] = d
	return d
}

// Fields and enum members. `using` fields and names like _pad are used without
// being named, tagged fields are read by reflection, and in C's layouts a field
// can only be there to take up room.
@(private = "file")
collect_members :: proc(index: ^Usage_Index, parent: ^Declaration, public: bool) {
	file := parent.file
	add :: proc(index: ^Usage_Index, parent: ^Declaration, at: int, name: ^ast.Expr, kind: string, settled: bool) {
		ident, is_ident := name.derived.(^ast.Ident)
		if !is_ident do return
		member := add_declaration(index, parent.file, at, ident, strings.concatenate({parent.name, ".", ident.name}), kind)
		member.parent, member.class = parent, parent.class
		parent.members += 1
		if parent.file.semantics != nil do member.type = entity_type(parent.file, entity_at(parent.file, ident.pos.offset))
		member.settled = settled || strings.has_prefix(ident.name, "_")
	}
	for i in parent.index ..< file.tree[parent.index].end {
		if file.tree[i].owner != NO_NODE do continue
		#partial switch n in file.tree[i].node.derived {
		case ^ast.Struct_Type:
			for field in n.fields.list do for name in field.names {
				add(index, parent, i, name, "field", public || n.is_raw_union || n.is_packed || .Using in field.flags || field.tag.text != "")
			}
		case ^ast.Bit_Field_Type: for field in n.fields do add(index, parent, i, field.name, "field", true)
		case ^ast.Enum_Type:
			for member in n.fields {
				name := member
				if field, has_value := member.derived.(^ast.Field_Value); has_value do name = field.field
				add(index, parent, i, name, "member", public)
			}
		}
	}
}

@(private = "file")
collect_uses :: proc(index: ^Usage_Index, file: ^Source_File) {
	from: ^Declaration
	from_end := 0
	for node, i in file.tree {
		if i >= from_end do from = nil
		// In `a, b := 1, f()` it is not worth telling whose f is; it counts as used.
		if decl, is_decl := node.node.derived.(^ast.Value_Decl); is_decl && from == nil && len(decl.names) == 1 {
			from, from_end = index.by_key[{file.fullpath, decl.names[0].pos.offset}], node.end
		}
		settle_indirect_uses(index, file, i)
		ident, is_ident := node.node.derived.(^ast.Ident)
		if !is_ident do continue
		offset := ident.pos.offset
		if is_inactive(file, offset) do index.unseen[ident.name] = true
		if index.by_key[{file.fullpath, offset}] != nil do continue
		for alias in index.aliases[ident.name] do if alias != from {
			append(&index.uses, Declaration_Use{file, from, alias})
			append(&alias.used_by, from)
		}
		for use in entities_at(file, offset) {
			entity := &file.semantics.data.entities[use.entity]
			key := entity_key(file, entity) or_continue
			to := index.by_key[key]
			if to == nil || to == from do continue
			append(&index.uses, Declaration_Use{file, from, to})
			// A call through a group names the procedure it chose.
			if group := index.groups[{to.file.pkg.fullpath, ident.name}]; group != nil && group != from do append(&group.used_by, from)
			if (to.kind == "field" || to.kind == "variable") && is_only_written(file, i) do to.written_by += 1
			else do append(&to.used_by, from)
		}
	}
}

// Whether the name at `index` is the target of an assignment or a key in a
// literal: `x.name = 1`, `x.name[i] += 1`, `T{name = 1}`.
@(private = "file")
is_only_written :: proc(file: ^Source_File, index: int) -> bool {
	child := index
	for parent := file.tree[index].parent; parent != NO_NODE; parent = file.tree[parent].parent {
		node := file.tree[child].node
		#partial switch n in file.tree[parent].node.derived {
		case ^ast.Selector_Expr: if &n.field.expr_base != node do return false
		case ^ast.Index_Expr: if &n.expr.expr_base != node do return false
		case ^ast.Field_Value: return &n.field.expr_base == node
		case ^ast.Assign_Stmt:
			for target in n.lhs do if &target.expr_base == node do return true
			return false
		case: return false
		}
		child = parent
	}
	return false
}

// Uses of all members at once: a struct that is compared or a map's key, an
// enum that is iterated, converted to or handed to a procedure, and any value
// that is filled by position or printed.
@(private = "file")
settle_indirect_uses :: proc(index: ^Usage_Index, file: ^Source_File, at: int) {
	settle :: proc(index: ^Usage_Index, type, kind: string) {
		name := strings.trim_left(type, "^")
		if strings.has_prefix(name, "[") do name = name[1:max(strings.index_byte(name, ']'), 1)]
		if name == "" do return
		for d in index.declarations do if d.parent != nil && d.parent.name == name && (kind == "" || d.kind == kind) do d.settled = true
	}
	// What is printed or encoded is read with everything it holds.
	settle_whole :: proc(index: ^Usage_Index, type: string, seen: ^map[string]bool) {
		for name in strings.fields_proc(type, proc(r: rune) -> bool { return !(r == '_' || r >= '0' && r <= '9' || r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z') }) {
			if seen[name] do continue
			seen[name] = true
			for d in index.declarations do if d.parent != nil && d.parent.name == name {
				d.settled = true
				settle_whole(index, d.type, seen)
			}
		}
	}
	settle_types :: proc(index: ^Usage_Index, file: ^Source_File, expr: ^ast.Expr) {
		if expr == nil do return
		if ident, is_ident := ast.unparen_expr(expr).derived.(^ast.Ident); is_ident {
			if entity := entity_at(file, ident.pos.offset); entity != nil && entity.kind == .Type do settle(index, entity.name, "")
		}
	}
	#partial switch n in file.tree[at].node.derived {
	case ^ast.Binary_Expr: if n.op.kind == .Cmp_Eq || n.op.kind == .Not_Eq {
			for side in ([2]^ast.Expr{n.left, n.right}) do if type := expr_type(file, side); !strings.has_prefix(type, "[") do settle(index, type, "field")
		}
	case ^ast.Map_Type: settle_types(index, file, n.key)
	case ^ast.Range_Stmt:
		settle_types(index, file, n.expr)
		if type := expr_type(file, n.expr); strings.has_prefix(type, "[") do settle(index, type, "member")
	case ^ast.Type_Cast: settle_types(index, file, n.type)
	case ^ast.Comp_Lit:
		// Values by position fill every field without naming one. When the type is
		// left out as well, it may be any with that many fields.
		if len(n.elems) == 0 do return
		if _, named := n.elems[0].derived.(^ast.Field_Value); named do return
		settle_types(index, file, n.type)
		if n.type == nil do for d in index.declarations do if d.parent != nil && d.kind == "field" && d.parent.members == len(n.elems) do d.settled = true
	case ^ast.Call_Expr:
		settle_types(index, file, n.expr)
		reads_whole := strings.contains(expr_type(file, n.expr), "any") // as fmt.println does
		for argument in n.args {
			settle_types(index, file, argument)
			if !reads_whole do continue
			seen: map[string]bool
			settle_whole(index, expr_type(file, argument), &seen)
			if literal, is_literal := argument.derived.(^ast.Comp_Lit); is_literal do settle_types(index, file, literal.type)
		}
	}
}

@(private = "file")
spread_reach :: proc(index: ^Usage_Index) {
	uses := make(map[^Declaration][dynamic]^Declaration)
	for use in index.uses {
		targets := uses[use.from]
		append(&targets, use.to.parent if use.to.parent != nil else use.to)
		uses[use.from] = targets
	}
	for d in index.declarations do if d.kind == "group" do for user in d.used_by {
		targets := uses[user]
		append(&targets, d)
		uses[user] = targets
	}
	strictest := [Reach]Code_Class{.Product = .Project, .Debug = .Debug, .Any = .Test}
	for limit, reach in strictest {
		pending := make([dynamic]^Declaration)
		for d in index.declarations do if d.root do append(&pending, d)
		append(&pending, ..uses[nil][:]) // from code outside any declaration
		for len(pending) > 0 {
			d := pop(&pending)
			if d.class > limit || reach in d.reach do continue
			d.reach += {reach}
			append(&pending, ..uses[d][:])
		}
	}
}

report_usage :: proc(p: ^Project, index: ^Usage_Index) -> (report: Usage_Report) {
	report.known = true
	report.declarations = len(index.declarations)
	for file in p.files {
		if file.semantics == nil {
			report.known &&= file.ignored
			continue
		}
		for kind, i in file.lines do if kind == .Code && line_is_inactive(file, i + 1) do report.inactive_lines += 1
	}
	unused := make([dynamic]Unused_Declaration)
	for d in index.declarations {
		if d.parent != nil && declaration_status(d.parent) != "" do continue // reported with its type
		status := declaration_status(d)
		if status == "" do continue
		name := d.name[strings.index_byte(d.name, '.') + 1:]
		if d.settled || index.unseen[name] {
			report.undecided += 1
			continue
		}
		lines := 0
		if d.parent == nil do lines, _ = declaration_volume(d.file, d.file.tree[d.index].node)
		append(&unused, Unused_Declaration{d.file.path, d.line, d.name, d.kind, class_name(d.class), status, lines})
	}
	report.unused = unused[:]
	return
}

@(private = "file")
line_is_inactive :: proc(file: ^Source_File, line: int) -> bool {
	if len(file.semantics.exported.inactive) == 0 do return false
	at, _ := slice.binary_search_by(file.tokens, line, proc(token: tokenizer.Token, line: int) -> slice.Ordering {return slice.cmp(token.pos.line, line)})
	return at < len(file.tokens) && is_inactive(file, file.tokens[at].pos.offset)
}

// "" for code that is used as its class should be.
@(private = "file")
declaration_status :: proc(d: ^Declaration) -> string {
	reach := d.reach
	if d.parent != nil {
		reach = {}
		for user in d.used_by do reach += user.reach if user != nil else {.Product, .Debug, .Any}
	}
	switch {
	case d.root && .Any in reach: return "" if d.class != .Project || .Product in reach else "test_only"
	case len(d.used_by) == 0: return "write_only" if d.written_by > 0 else "unused"
	case .Any not_in reach: return "unreachable"
	case d.class == .Project && .Debug not_in reach, d.class == .Debug && .Debug not_in reach: return "test_only"
	case d.class == .Project && .Product not_in reach: return "debug_only"
	}
	return ""
}

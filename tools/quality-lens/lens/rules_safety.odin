package lens

import "core:odin/ast"
import tf "core:odin/tool-format"
import "core:strings"

rule_transmute_slice :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			conversion, is_conversion := node.node.derived.(^ast.Type_Cast)
			if !is_conversion || conversion.tok.kind != .Transmute do continue
			target, is_array := conversion.type.derived.(^ast.Array_Type)
			if !is_array || target.len != nil do continue
			from := expr_type(file, conversion.expr)
			source_element: string
			switch {
			case from == "string": source_element = "u8"
			case from == "string16": source_element = "u16"
			case strings.has_prefix(from, "[]"): source_element = from[2:]
			case: continue
			}
			to := node_text(file, &target.elem.expr_base)
			from_size, from_known := type_size(file, source_element)
			to_size, to_known := type_size(file, to)
			if !from_known || !to_known || from_size == to_size do continue
			report(p, rule, out, file, i, "%s to []%s keeps the length in elements of %d bytes, but the new elements have %d", from, to, from_size, to_size)
		}
	}
	return
}

rule_bounds_check_disabled :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			lit, is_proc := node.node.derived.(^ast.Proc_Lit)
			if is_proc && lit.body != nil && .No_Bounds_Check in lit.tags {
				report(p, rule, out, file, i, "the whole procedure runs without bounds checks")
			} else if .No_Bounds_Check in node.node.state_flags {
				report(p, rule, out, file, i, "this code runs without bounds checks")
			}
		}
	}
	return
}

rule_needless_partial :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			statement, is_switch := node.node.derived.(^ast.Switch_Stmt)
			if !is_switch || !statement.partial do continue
			enum_name, members := covered_enum(file, statement)
			if enum_name != "" do report(p, rule, out, file, i, "all %d members of %s have a case", members, enum_name)
		}
	}
	return
}

// The enum whose members all have a case in the switch, or "".
@(private = "file")
covered_enum :: proc(file: ^Source_File, statement: ^ast.Switch_Stmt) -> (name: string, members: int) {
	body, is_block := statement.body.derived.(^ast.Block_Stmt)
	if !is_block do return
	named := make(map[string]bool)
	definition: ^tf.Entity
	for clause_statement in body.stmts {
		clause := clause_statement.derived.(^ast.Case_Clause) or_continue
		for value in clause.list {
			ident: ^ast.Ident
			#partial switch v in value.derived {
			case ^ast.Implicit_Selector_Expr: ident = v.field
			case ^ast.Selector_Expr: ident = v.field
			case: return "", 0
			}
			member := entity_at(file, ident.pos.offset)
			if member == nil || member.kind != .Constant do return "", 0
			if definition == nil do definition = enum_of(file, member)
			if definition == nil do return "", 0
			named[ident.name] = true
		}
	}
	if definition == nil do return
	for member in enum_members(entity_type(file, definition)) {
		if !named[member] do return "", 0
		members += 1
	}
	return definition.name, members
}

// The enum type that declares a member: the last type of its name declared
// before it in the same file.
@(private = "file")
enum_of :: proc(file: ^Source_File, member: ^tf.Entity) -> (found: ^tf.Entity) {
	type_name := entity_type(file, member)
	for &entity in file.semantics.data.entities {
		if entity.kind != .Type || entity.name != type_name || entity.file != member.file || entity.offset > member.offset do continue
		if !strings.has_prefix(entity_type(file, &entity), "enum") do continue
		if found == nil || entity.offset > found.offset do found = &entity
	}
	return
}

// The members in "enum int {A, B, C}".
@(private = "file")
enum_members :: proc(type: string) -> []string {
	open := strings.index_byte(type, '{')
	close := strings.last_index_byte(type, '}')
	if open < 0 || close < open do return nil
	members := strings.split(type[open + 1:close], ",")
	for &member in members do member = strings.trim_space(member)
	return members
}

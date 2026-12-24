package lens

import "core:fmt"
import "core:odin/ast"
import "core:odin/tokenizer"
import tf "core:odin/tool-format"
import "core:strings"

rule_unfreed_local :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	covered := procedures_under_own_allocator(p)
	if len(covered) > 0 {
		abstained = fmt.aprintf("skipped %d procedures that run under an allocator the project installs, where missing frees prove nothing", len(covered))
	}
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			decl, is_decl := node.node.derived.(^ast.Value_Decl)
			if !is_decl || !decl.is_mutable || node.owner == NO_NODE do continue
			procedure := file.procs[node.owner]
			if procedure.name == "main" || covered[procedure] || has_attribute(decl, "static") || len(decl.names) == 0 do continue
			ident, is_ident := decl.names[0].derived.(^ast.Ident)
			if !is_ident || ident.name == "_" do continue
			allocator := allocating_call(file, decl)
			grows := allocator == "" && is_empty_container(file, decl)
			if allocator == "" && !grows do continue
			entity := entity_at(file, ident.pos.offset)
			if entity == nil do continue
			fate := local_fate(file, procedure, entity, ident.pos.offset)
			if fate.escapes || fate.freed do continue
			if grows {
				if fate.grown_by == "" do continue
				report(p, rule, out, file, i, "%s grows through %s and is never deleted", ident.name, fate.grown_by)
			} else {
				report(p, rule, out, file, i, "%s is allocated by %s and never freed", ident.name, allocator)
			}
		}
	}
	return
}

// Code that installs an arena usually frees everything at once. Finds the
// procedures that do so and everything of the project they call. Passing on a
// caller's allocator, or tracking one, changes no ownership.
@(private = "file")
procedures_under_own_allocator :: proc(p: ^Project) -> map[^Procedure]bool {
	covered := make(map[^Procedure]bool)
	pending := make([dynamic]^Procedure)
	for file in p.files {
		if file.semantics == nil do continue
		for node in file.tree {
			if node.owner == NO_NODE do continue
			assign, is_assign := node.node.derived.(^ast.Assign_Stmt)
			if !is_assign do continue
			for left, i in assign.lhs {
				if i < len(assign.rhs) && installs_allocator(file, left, assign.rhs[i]) do append(&pending, file.procs[node.owner])
			}
		}
	}
	// Whoever calls through a procedure value may be one of those callers.
	if len(pending) > 0 do append(&pending, ..procedures_used_as_values(p))
	for len(pending) > 0 {
		procedure := pop(&pending)
		if covered[procedure] do continue
		covered[procedure] = true
		for site in calls_in_range(p, procedure.file, procedure.node, procedure.file.tree[procedure.node].end, procedure_index(procedure)) {
			if site.target != nil do append(&pending, site.target)
		}
	}
	return covered
}

@(private = "file")
installs_allocator :: proc(file: ^Source_File, left, right: ^ast.Expr) -> bool {
	selector, is_selector := left.derived.(^ast.Selector_Expr)
	if !is_selector || selector.field.name != "allocator" do return false
	base, is_implicit := selector.expr.derived.(^ast.Implicit)
	if !is_implicit || base.tok.kind != .Context do return false
	if is_temp_allocator(right) do return true
	return call_of(right) != nil && !strings.contains(node_text(file, &right.expr_base), "tracking")
}

// The name of the procedure whose fresh memory a declaration receives from
// the default allocator, or "".
@(private = "file")
allocating_call :: proc(file: ^Source_File, decl: ^ast.Value_Decl) -> string {
	if len(decl.values) != 1 do return ""
	value := ast.strip_or_return_expr(decl.values[0])
	if fallback, is_or_else := value.derived.(^ast.Or_Else_Expr); is_or_else do value = fallback.x
	call := call_of(value)
	if call == nil do return ""
	entity := callee_entity(file, call)
	if entity == nil || entity.kind != .Procedure do return ""
	signature, ok := parse_signature(entity_type(file, entity))
	if !ok || len(signature.results) == 0 do return ""
	is_builtin := entity.pkg == "runtime" && (strings.has_prefix(entity.name, "make") || strings.has_prefix(entity.name, "new"))
	if !is_builtin && !(is_known_allocator(entity)) do return ""
	parameter := -1
	for param, i in signature.params do if param == "Allocator" { parameter = i; break }
	if parameter < 0 do return ""
	for argument, i in call.args {
		if field, is_field := argument.derived.(^ast.Field_Value); is_field {
			if name, is_ident := field.field.derived.(^ast.Ident); is_ident && strings.contains(name.name, "allocator") do return ""
		} else if i >= parameter {
			return ""
		}
	}
	return entity.name
}

// Core procedures that hand new memory to the caller. A list, because an
// allocator parameter alone does not say who owns the result.
@(private = "file")
is_known_allocator :: proc(entity: ^tf.Entity) -> bool {
	switch entity.pkg {
	case "strings":
		switch entity.name {
		case "clone", "clone_safe", "clone_to_cstring", "clone_from_bytes", "clone_from_cstring", "clone_from_ptr", "join", "concatenate", "repeat", "split", "split_n", "split_lines", "fields", "reverse", "builder_make_none", "builder_make_len", "builder_make_len_cap": return true
		}
	case "fmt":
		switch entity.name {
		case "aprint", "aprintln", "aprintf", "aprintfln", "caprint", "caprintf": return true
		}
	case "slice":
		return entity.name == "clone" || entity.name == "clone_to_dynamic" || entity.name == "concatenate"
	}
	return false
}

@(private = "file")
is_empty_container :: proc(file: ^Source_File, decl: ^ast.Value_Decl) -> bool {
	if len(decl.values) != 0 || len(decl.names) != 1 || decl.type == nil do return false
	#partial switch _ in decl.type.derived {
	case ^ast.Dynamic_Array_Type, ^ast.Map_Type: return true
	}
	return false
}

Local_Fate :: struct {
	escapes:  bool, // it may outlive the procedure or be freed elsewhere
	freed:    bool,
	grown_by: string,
}

// Follows every use of a local. Anything not understood counts as an escape.
@(private = "file")
local_fate :: proc(file: ^Source_File, procedure: ^Procedure, entity: ^tf.Entity, declared_at: int) -> (fate: Local_Fate) {
	for i in procedure.node ..< file.tree[procedure.node].end {
		ident, is_ident := file.tree[i].node.derived.(^ast.Ident)
		if !is_ident || ident.name != entity.name || ident.pos.offset == declared_at do continue
		used := entity_at(file, ident.pos.offset)
		if used == nil {
			// A field or label of the same name has its own entity; an unknown one
			// could be this local.
			fate.escapes = true
			return
		}
		if used != entity do continue
		follow_use(file, i, &fate)
		if fate.escapes || fate.freed do return
	}
	return
}

@(private = "file")
follow_use :: proc(file: ^Source_File, index: int, fate: ^Local_Fate) {
	child, parent := index, file.tree[index].parent
	inside := false // looking at a part of the value, not the value itself
	address := false
	for parent != NO_NODE {
		node := file.tree[parent].node
		#partial switch n in node.derived {
		case ^ast.Paren_Expr, ^ast.Slice_Expr:
			if slice, ok := node.derived.(^ast.Slice_Expr); ok && &slice.expr.expr_base != file.tree[child].node do return
		case ^ast.Selector_Expr:
			if n.field.name == "allocator" {
				// Given an allocator of its own, likely an arena.
				fate.escapes = true
				return
			}
			inside = true
		case ^ast.Deref_Expr:
			inside = true
		case ^ast.Index_Expr:
			if &n.expr.expr_base != file.tree[child].node do return
			inside = true
		case ^ast.Unary_Expr:
			if n.op.kind != .And do return
			if inside { fate.escapes = true; return }
			address = true
		case ^ast.Call_Expr, ^ast.Field_Value:
			call, is_call := node.derived.(^ast.Call_Expr)
			if !is_call { fate.escapes = !inside; return }
			if &call.expr.expr_base == file.tree[child].node { fate.escapes = !inside; return }
			if inside && !address do return
			follow_argument(file, call, &call.args[0].expr_base == file.tree[child].node, fate)
			return
		case ^ast.Range_Stmt:
			return
		case ^ast.Assign_Stmt:
			if inside do return
			// `x[k] = v` was handled above; a map insertion through an index grows it.
			fate.escapes = true
			return
		case ^ast.Binary_Expr:
			return
		case ^ast.Selector_Call_Expr, ^ast.Ident:
		case:
			// Returned, stored, captured in a literal: the value leaves our sight.
			fate.escapes = !inside
			return
		}
		child, parent = parent, file.tree[parent].parent
	}
}

@(private = "file")
follow_argument :: proc(file: ^Source_File, call: ^ast.Call_Expr, is_first: bool, fate: ^Local_Fate) {
	entity := callee_entity(file, call)
	if entity == nil {
		fate.escapes = true
		return
	}
	name := entity.name
	switch {
	case entity.kind == .Builtin && (name == "len" || name == "cap" || name == "raw_data"):
		fate.escapes = name == "raw_data"
	case is_free_name(name):
		fate.freed = true
	case entity.pkg == "runtime":
		switch {
		case !is_first: fate.escapes = true // stored in another container
		case strings.has_prefix(name, "append") || strings.has_prefix(name, "inject") || strings.has_prefix(name, "assign"):
			fate.grown_by = "append"
		case strings.has_prefix(name, "reserve") || strings.has_prefix(name, "resize"):
			fate.grown_by = "reserve or resize"
		case strings.has_prefix(name, "clear") || strings.has_prefix(name, "copy") || strings.has_prefix(name, "pop") || strings.has_prefix(name, "ordered_remove") || strings.has_prefix(name, "unordered_remove"):
		case: fate.escapes = true
		}
	case entity.pkg == "fmt":
		// Printing copies. A procedure that prints into a builder grows it.
		if strings.has_prefix(name, "sb") do fate.escapes = true
	case entity.pkg == "slice" && strings.has_prefix(name, "sort"):
	case:
		fate.escapes = true
	}
}

rule_temp_in_main_loop :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) || !file.pkg.program || file.class == .Test do continue
		for node, i in file.tree {
			loop, is_loop := node.node.derived.(^ast.For_Stmt)
			if !is_loop || node.owner == NO_NODE || !is_open_ended(loop) || inside_loop(file, i) do continue
			site, allocates := reaches(p, file, i, node.end, node.owner, allocates_temporary)
			if !allocates do continue
			if _, frees := reaches(p, file, i, node.end, node.owner, frees_temporary); frees do continue
			report(p, rule, out, file, i, "the loop allocates temporary memory through %s and never calls free_all(context.temp_allocator)", callee_text(site))
		}
	}
	return
}

@(private = "file")
callee_text :: proc(site: Call_Site) -> string {
	return site.callee.name if site.callee != nil else "a call"
}

// A main loop runs until something says stop: `for {`, `for !quit`,
// `for running()`. A counter or comparison means it walks over something.
@(private = "file")
is_open_ended :: proc(loop: ^ast.For_Stmt) -> bool {
	if loop.init != nil || loop.post != nil do return false
	return loop.cond == nil || !compares(loop.cond)
}

@(private = "file")
compares :: proc(expr: ^ast.Expr) -> bool {
	#partial switch e in expr.derived {
	case ^ast.Paren_Expr: return compares(e.expr)
	case ^ast.Unary_Expr: return compares(e.expr)
	case ^ast.Binary_Expr:
		if e.op.kind == .Cmp_And || e.op.kind == .Cmp_Or do return compares(e.left) || compares(e.right)
		return e.op.kind > tokenizer.Token_Kind.B_Comparison_Begin && e.op.kind < tokenizer.Token_Kind.B_Comparison_End
	}
	return false
}

@(private = "file")
inside_loop :: proc(file: ^Source_File, index: int) -> bool {
	root := file.procs[file.tree[index].owner].node
	for i := file.tree[index].parent; i != NO_NODE && i != root; i = file.tree[i].parent {
		#partial switch _ in file.tree[i].node.derived {
		case ^ast.For_Stmt, ^ast.Range_Stmt: return true
		}
	}
	return false
}

@(private = "file")
allocates_temporary :: proc(file: ^Source_File, site: Call_Site) -> bool {
	if site.callee == nil || is_free_name(site.callee.name) do return false
	if site.callee.pkg == "fmt" && (strings.has_prefix(site.callee.name, "tprint") || strings.has_prefix(site.callee.name, "ctprint")) do return true
	for argument in site.call.args do if is_temp_allocator(argument) do return true
	return false
}

@(private = "file")
frees_temporary :: proc(file: ^Source_File, site: Call_Site) -> bool {
	if site.callee == nil do return false
	if strings.contains(site.callee.name, "TEMP_GUARD") do return true
	if site.callee.name != "free_all" && site.callee.name != "mem_free_all" do return false
	for argument in site.call.args do if is_temp_allocator(argument) do return true
	return false
}

@(private = "file")
is_temp_allocator :: proc(argument: ^ast.Expr) -> bool {
	expr := argument
	if field, is_field := expr.derived.(^ast.Field_Value); is_field do expr = field.value
	selector, is_selector := ast.unparen_expr(expr).derived.(^ast.Selector_Expr)
	return is_selector && selector.field.name == "temp_allocator"
}

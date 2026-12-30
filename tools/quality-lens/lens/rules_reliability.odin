package lens

import "core:fmt"
import "core:odin/ast"
import tf "core:odin/tool-format"
import "core:slice"
import "core:strings"

rule_discarded_error :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			statement, is_statement := node.node.derived.(^ast.Expr_Stmt)
			if !is_statement do continue
			if node.parent != NO_NODE {
				if _, deferred := file.tree[node.parent].node.derived.(^ast.Defer_Stmt); deferred do continue
			}
			entity, last := returned_error(file, statement.expr)
			if last == "" || is_conventionally_dropped(entity) do continue
			report(p, rule, out, file, i, "%s returns %s, which is dropped", entity.name, last)
		}
	}
	return
}

// The procedure an expression calls and the type of its error result, if it has one.
returned_error :: proc(file: ^Source_File, expr: ^ast.Expr) -> (entity: ^tf.Entity, type: string) {
	call := call_of(expr)
	if call == nil do return
	entity = callee_entity(file, call)
	if entity == nil do return
	signature, ok := parse_signature(entity_type(file, entity))
	if !ok || len(signature.results) == 0 do return
	last := signature.results[len(signature.results) - 1]
	return entity, last if is_error_type(last, entity.pkg) else ""
}

// Writers are mostly memory, which cannot fail, and there is rarely anything
// left to do when giving something back fails. Reporting these drowned the rest in core.
@(private = "file")
is_conventionally_dropped :: proc(entity: ^tf.Entity) -> bool {
	switch entity.name {
	case "close", "munmap", "shm_unlink": return true
	}
	return entity.pkg == "io" && strings.has_prefix(entity.name, "write")
}

@(private = "file")
is_error_type :: proc(type, callee_package: string) -> bool {
	if type == "Allocator_Error" do return false
	if callee_package == "posix" && type == "result" do return true
	return strings.has_suffix(type, "Error") || strings.has_suffix(type, "Err") || strings.has_suffix(type, "Errno")
}

call_of :: proc(expr: ^ast.Expr) -> ^ast.Call_Expr {
	#partial switch e in ast.unparen_expr(expr).derived {
	case ^ast.Call_Expr: return e
	case ^ast.Selector_Call_Expr: return e.call
	}
	return nil
}

rule_exit_skips_defer :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			call, is_call := node.node.derived.(^ast.Call_Expr)
			if !is_call || node.owner == NO_NODE do continue
			entity := callee_entity(file, call)
			if entity == nil || (entity.name != "exit" && entity.name != "_exit") do continue
			if entity.pkg != "os" && entity.pkg != "libc" && entity.pkg != "posix" && entity.pkg != "linux" do continue
			lines := pending_defers(file, i)
			if len(lines) == 0 do continue
			report(p, rule, out, file, i, "%s skips the defer on line %s", entity.name, strings.join(lines, ", "))
		}
	}
	return
}

// Lines of the defers that are waiting when the code at `index` runs.
@(private = "file")
pending_defers :: proc(file: ^Source_File, index: int) -> []string {
	lines := make([dynamic]string)
	call := file.tree[index].node
	root := file.procs[file.tree[index].owner].node
	for i := file.tree[index].parent; i != NO_NODE && i != root; i = file.tree[i].parent {
		statements: []^ast.Stmt
		#partial switch n in file.tree[i].node.derived {
		case ^ast.Block_Stmt: statements = n.stmts
		case ^ast.Case_Clause: statements = n.body
		case ^ast.Defer_Stmt: return nil // it is itself running as cleanup
		}
		for statement in statements {
			if statement.pos.offset >= call.pos.offset do break
			deferred, is_defer := statement.derived.(^ast.Defer_Stmt)
			if is_defer && !only_frees(deferred.stmt) do append(&lines, fmt.aprint(deferred.pos.line))
		}
	}
	return lines[:]
}

@(private = "file")
only_frees :: proc(statement: ^ast.Stmt) -> bool {
	#partial switch s in statement.derived {
	case ^ast.Block_Stmt:
		for inner in s.stmts do if !only_frees(inner) do return false
		return true
	case ^ast.Expr_Stmt:
		call := call_of(s.expr)
		if call == nil do return false
		ident := callee_ident(call)
		return ident != nil && is_free_name(ident.name)
	}
	return false
}

is_free_name :: proc(name: string) -> bool {
	return(
		strings.has_prefix(name, "delete") ||
		strings.has_prefix(name, "free") ||
		strings.has_prefix(name, "mem_free") ||
		strings.has_prefix(name, "destroy") ||
		strings.has_suffix(name, "destroy") \
	)
}

rule_defer_changes_result :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			assign, is_assign := node.node.derived.(^ast.Assign_Stmt)
			if !is_assign || node.owner == NO_NODE || !inside_outermost_defer(file, i) do continue
			results := file.procs[node.owner].lit.type.results
			if results == nil do continue
			for left in assign.lhs {
				ident := assigned_variable(file, left)
				if ident == nil do continue
				entity := entity_at(file, ident.pos.offset)
				if entity == nil || entity.kind != .Parameter do continue
				if entity.offset < results.pos.offset || entity.offset >= results.end.offset do continue
				report(p, rule, out, file, i, "%s is a result, and this defer runs after it was copied to the caller", ident.name)
			}
		}
	}
	return
}

// Only a defer in the outermost scope always runs at the return. One in an
// inner block also runs when that block ends, and then the write counts.
@(private = "file")
inside_outermost_defer :: proc(file: ^Source_File, index: int) -> bool {
	root := file.procs[file.tree[index].owner].node
	for i := file.tree[index].parent; i != NO_NODE && i != root; i = file.tree[i].parent {
		if _, is_defer := file.tree[i].node.derived.(^ast.Defer_Stmt); is_defer {
			body := file.tree[i].parent
			return body != NO_NODE && file.tree[body].parent == root
		}
	}
	return false
}

// The variable whose own memory an assignment changes, or nil when it writes
// through a reference.
@(private = "file")
assigned_variable :: proc(file: ^Source_File, left: ^ast.Expr) -> ^ast.Ident {
	base: ^ast.Expr
	#partial switch e in left.derived {
	case ^ast.Ident: return e
	case ^ast.Paren_Expr: return assigned_variable(file, e.expr)
	case ^ast.Selector_Expr: base = e.expr
	case ^ast.Index_Expr: base = e.expr
	case: return nil
	}
	type := expr_type(file, base)
	for prefix in ([?]string{"^", "[]", "[^]", "[dynamic", "map["}) do if strings.has_prefix(type, prefix) do return nil
	return assigned_variable(file, base) if type != "" else nil
}

rule_unimplemented :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for node, i in file.tree {
			call, is_call := node.node.derived.(^ast.Call_Expr)
			if !is_call do continue
			ident, is_ident := call.expr.derived.(^ast.Ident)
			if !is_ident || (ident.name != "unimplemented" && ident.name != "unimplemented_contextless") do continue
			// A procedure of the project may have the same name.
			if callee := entity_at(file, ident.pos.offset); file.semantics != nil && (callee == nil || callee.pkg != "runtime") do continue
			report(p, rule, out, file, i, "%s() stops the program here", ident.name)
		}
	}
	return
}

// Whether anything the test calls could fail it.
checks_something :: proc(p: ^Project, test: ^Procedure) -> bool {
	can_fail :: proc(file: ^Source_File, site: Call_Site) -> bool {
		if site.callee == nil do return true // unknown code may check
		name := site.callee.name
		switch site.callee.pkg {
		case "testing": return strings.has_prefix(name, "expect") || strings.has_prefix(name, "fail")
		case "log": return strings.has_prefix(name, "error") || strings.has_prefix(name, "fatal") || strings.has_prefix(name, "panic") || strings.has_prefix(name, "assert") || strings.has_prefix(name, "ensure")
		}
		if strings.has_prefix(name, "assert") || strings.has_prefix(name, "ensure") || strings.has_prefix(name, "panic") do return true
		if site.target != nil do return false
		// Code outside the project that receives the test may fail it.
		for argument in site.call.args do if expr_type(file, argument) == "^T" do return true
		return false
	}
	index, _ := slice.linear_search(test.file.procs[:], test)
	_, found := reaches(p, test.file, test.node, test.file.tree[test.node].end, index, can_fail)
	return found
}

rule_test_without_check :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for file in p.files {
		if !rule_covers(rule, file) do continue
		for procedure in file.procs {
			if !procedure.is_test || is_inactive(file, procedure.name_offset) || checks_something(p, procedure) do continue
			report(p, rule, out, file, procedure.node, "%s checks nothing", procedure.name)
		}
	}
	return
}

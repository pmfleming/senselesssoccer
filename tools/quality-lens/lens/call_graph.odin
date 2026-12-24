package lens

import "core:odin/ast"
import tf "core:odin/tool-format"

// Calls visit for each call a procedure makes itself.
Call_Site :: struct {
	call:   ^ast.Call_Expr,
	index:  int, // in the file's tree
	callee: ^tf.Entity, // nil when unknown
	target: ^Procedure, // nil when it is not one of the project's procedures
}

calls_in_range :: proc(p: ^Project, file: ^Source_File, start, end, owner: int) -> []Call_Site {
	sites := make([dynamic]Call_Site)
	for i in start ..< end {
		if file.tree[i].owner != owner do continue
		call, is_call := file.tree[i].node.derived.(^ast.Call_Expr)
		if !is_call do continue
		site := Call_Site{call = call, index = i, callee = callee_entity(file, call)}
		if key, ok := entity_key(file, site.callee); ok do site.target = p.proc_by_decl[key]
		append(&sites, site)
	}
	return sites[:]
}

// Whether a range of code, or any project procedure it calls, satisfies a
// predicate on its call sites.
reaches :: proc(p: ^Project, file: ^Source_File, start, end, owner: int, test: proc(file: ^Source_File, site: Call_Site) -> bool) -> (site: Call_Site, found: bool) {
	visited := make(map[^Procedure]bool)
	return reaches_visiting(p, file, start, end, owner, test, &visited)
}

@(private = "file")
reaches_visiting :: proc(
	p: ^Project,
	file: ^Source_File,
	start, end, owner: int,
	test: proc(file: ^Source_File, site: Call_Site) -> bool,
	visited: ^map[^Procedure]bool,
) -> (
	found_site: Call_Site,
	found: bool,
) {
	sites := calls_in_range(p, file, start, end, owner)
	for site in sites do if test(file, site) do return site, true
	for site in sites {
		target := site.target
		if target == nil || visited[target] do continue
		visited[target] = true
		_, found = reaches_visiting(p, target.file, target.node, target.file.tree[target.node].end, procedure_index(target), test, visited)
		if found do return site, true
	}
	return {}, false
}

procedure_index :: proc(procedure: ^Procedure) -> int {
	for candidate, i in procedure.file.procs do if candidate == procedure do return i
	return NO_NODE
}

// Procedures that are stored or passed on rather than called by name. Their
// callers cannot be followed.
procedures_used_as_values :: proc(p: ^Project) -> []^Procedure {
	found := make([dynamic]^Procedure)
	for file in p.files {
		if file.semantics == nil do continue
		for node, i in file.tree {
			ident, is_ident := node.node.derived.(^ast.Ident)
			if !is_ident || is_callee(file, i) do continue
			entity := entity_at(file, ident.pos.offset)
			if entity == nil || entity.kind != .Procedure || entity.offset == ident.pos.offset do continue
			key := entity_key(file, entity) or_continue
			if target := p.proc_by_decl[key]; target != nil do append(&found, target)
		}
	}
	return found[:]
}

@(private = "file")
is_callee :: proc(file: ^Source_File, index: int) -> bool {
	child, parent := index, file.tree[index].parent
	for parent != NO_NODE {
		#partial switch node in file.tree[parent].node.derived {
		case ^ast.Selector_Expr:
		case ^ast.Call_Expr: return &node.expr.expr_base == file.tree[child].node
		case: return false
		}
		child, parent = parent, file.tree[parent].parent
	}
	return false
}

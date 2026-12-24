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

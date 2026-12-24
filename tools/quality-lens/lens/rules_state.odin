package lens

import "core:odin/ast"
import tf "core:odin/tool-format"
import "core:strings"

Global :: struct {
	file:     ^Source_File,
	index:    int, // of its Value_Decl
	name:     string,
	type:     string,
	key:      Decl_Key,
	decl:     ^ast.Value_Decl,
	written:  bool,
	shared:   bool, // sliced: whoever receives the slice may write through it
	writer:   string, // the procedure that first writes
	unknown:  bool, // code that was not type-checked names it
}

rule_mutable_global :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for global in package_globals(p) {
		if !global.written do continue
		report(p, rule, out, global.file, global.index, "%s is package-level state, changed or handed out by address in %s", global.name, global.writer)
	}
	return
}

rule_global_never_written :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string) {
	for global in package_globals(p) {
		if global.written || global.shared || global.unknown || !is_plain_literal(global) do continue
		is_private := has_attribute(global.decl, "private")
		if !global.file.pkg.program && !is_private do continue
		report(p, rule, out, global.file, global.index, "%s is never written; @(rodata) would keep it that way", global.name)
	}
	return
}

@(private = "file")
package_globals :: proc(p: ^Project) -> []Global {
	globals := make([dynamic]Global)
	by_key := make(map[Decl_Key]int)
	by_name := make(map[string][dynamic]int)
	for file in p.files {
		if file.broken || file.semantics == nil do continue
		for node, i in file.tree {
			decl, is_decl := node.node.derived.(^ast.Value_Decl)
			if !is_decl || !decl.is_mutable || node.owner != NO_NODE || !is_package_level(file.tree, i) do continue
			if inside_foreign_block(file.tree, i) || has_attribute(decl, "rodata") || has_attribute(decl, "export") || has_attribute(decl, "link_name") do continue
			for name in decl.names {
				ident, is_ident := name.derived.(^ast.Ident)
				if !is_ident || ident.name == "_" do continue
				entity := entity_at(file, ident.pos.offset)
				if entity == nil || entity.kind != .Variable do continue
				key := Decl_Key{file.fullpath, ident.pos.offset}
				by_key[key] = len(globals)
				same := by_name[ident.name]
				append(&same, len(globals))
				by_name[ident.name] = same
				append(&globals, Global{file = file, index = i, name = ident.name, type = entity_type(file, entity), key = key, decl = decl})
			}
		}
	}
	for file in p.files {
		if file.broken do continue
		for node, i in file.tree {
			ident, is_ident := node.node.derived.(^ast.Ident)
			if !is_ident do continue
			candidates, is_candidate := by_name[ident.name]
			if !is_candidate do continue
			entity: ^tf.Entity
			if file.semantics != nil do entity = entity_at(file, ident.pos.offset)
			if entity == nil {
				for candidate in candidates do if globals[candidate].key != {file.fullpath, ident.pos.offset} do globals[candidate].unknown = true
				continue
			}
			key := entity_key(file, entity) or_continue
			index := by_key[key] or_continue
			global := &globals[index]
			if global.written || key == {file.fullpath, ident.pos.offset} do continue
			access := access_of(file, i, global.type)
			if access == .Slice do global.shared = true
			if access != .Write do continue
			global.written = true
			global.writer = file.procs[node.owner].name if node.owner != NO_NODE else file.path
		}
	}
	return globals[:]
}

@(private = "file")
inside_foreign_block :: proc(tree: []Tree_Node, index: int) -> bool {
	for i := tree[index].parent; i != NO_NODE; i = tree[i].parent {
		if _, is_foreign := tree[i].node.derived.(^ast.Foreign_Block_Decl); is_foreign do return true
	}
	return false
}

Global_Access :: enum {
	Read,
	Slice,
	Write, // an assignment to it or a part of it, its address, or a call with `->`
}

@(private = "file")
access_of :: proc(file: ^Source_File, index: int, type: string) -> Global_Access {
	through_reference := strings.has_prefix(type, "^") || strings.has_prefix(type, "[]") || strings.has_prefix(type, "[^]")
	child, parent := index, file.tree[index].parent
	inside := false
	for parent != NO_NODE {
		node := file.tree[parent].node
		#partial switch n in node.derived {
		case ^ast.Paren_Expr:
		case ^ast.Selector_Expr, ^ast.Deref_Expr:
			inside = true
		case ^ast.Index_Expr:
			if &n.expr.expr_base != file.tree[child].node do return .Read
			inside = true
		case ^ast.Matrix_Index_Expr:
			if &n.expr.expr_base != file.tree[child].node do return .Read
			inside = true
		case ^ast.Slice_Expr:
			return .Slice if &n.expr.expr_base == file.tree[child].node && !(inside && through_reference) else .Read
		case ^ast.Unary_Expr:
			return .Write if n.op.kind == .And else .Read
		case ^ast.Selector_Call_Expr:
			return .Write
		case ^ast.Assign_Stmt:
			for left in n.lhs do if &left.expr_base == file.tree[child].node do return .Write
			return .Read
		case:
			return .Read
		}
		child, parent = parent, file.tree[parent].parent
	}
	return .Read
}

// @(rodata) needs a value the compiler can lay out in advance.
@(private = "file")
is_plain_literal :: proc(global: Global) -> bool {
	if len(global.decl.names) != 1 || len(global.decl.values) != 1 do return false
	if strings.contains(global.type, "[dynamic") || strings.contains(global.type, "map[") do return false
	if _, is_literal := ast.unparen_expr(global.decl.values[0]).derived.(^ast.Comp_Lit); !is_literal do return false
	tree := global.file.tree
	for i in global.index ..< tree[global.index].end {
		#partial switch n in tree[i].node.derived {
		case ^ast.Call_Expr, ^ast.Unary_Expr:
			if unary, ok := tree[i].node.derived.(^ast.Unary_Expr); ok && unary.op.kind != .And do continue
			return false
		case ^ast.Ident:
			if entity := entity_at(global.file, n.pos.offset); entity != nil && entity.kind == .Variable && n.pos.offset != global.key.offset do return false
		}
	}
	return true
}

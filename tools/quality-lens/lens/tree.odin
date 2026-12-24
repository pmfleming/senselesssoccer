package lens

import "core:odin/ast"

NO_NODE :: -1

// A syntax tree flattened in source order. `end` is one past the last node of
// the subtree, so a subtree is a plain range and an ancestor walk is a loop.
Tree_Node :: struct {
	node:   ^ast.Node,
	parent: int,
	end:    int,
	owner:  int, // index into the file's procedures of the innermost enclosing one, or NO_NODE
}

@(private = "file")
Tree_Builder :: struct {
	nodes: [dynamic]Tree_Node,
	stack: [dynamic]int,
}

flatten_tree :: proc(file: ^ast.File) -> []Tree_Node {
	builder: Tree_Builder
	visitor := ast.Visitor {
		data = &builder,
		visit = proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
			b := (^Tree_Builder)(v.data)
			if node == nil {
				b.nodes[pop(&b.stack)].end = len(b.nodes)
				return nil
			}
			parent := b.stack[len(b.stack) - 1] if len(b.stack) > 0 else NO_NODE
			if parent != NO_NODE {
				// `x->f()` holds its selector twice, once inside the call.
				if arrow, ok := b.nodes[parent].node.derived.(^ast.Selector_Call_Expr); ok {
					if &arrow.expr.expr_base == node do return nil
				}
			}
			append(&b.stack, len(b.nodes))
			append(&b.nodes, Tree_Node{node = node, parent = parent, owner = NO_NODE})
			return v
		},
	}
	ast.walk(&visitor, file)
	return builder.nodes[:]
}

// The nearest ancestor that is not a pair of parentheses.
effective_parent :: proc(tree: []Tree_Node, index: int) -> int {
	parent := tree[index].parent
	for parent != NO_NODE {
		if _, is_paren := tree[parent].node.derived.(^ast.Paren_Expr); !is_paren do break
		parent = tree[parent].parent
	}
	return parent
}

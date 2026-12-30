package lens

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"

Procedure_Metrics :: struct {
	lines:      int,
	statements: int,
	parameters: int,
	nesting:    int,
	cyclomatic: int,
	cognitive:  int,
	effort:     f64, // Halstead
	tokens:     int, // Halstead length: grows with the code, not with its layout
	costs:      []Cost, // the largest parts of the cognitive complexity
}

// What one place adds to its procedure's cognitive complexity. More than 1
// means that it is nested: a level less, or an early return, removes it.
Cost :: struct {
	line:  int `json:"line"`,
	added: int `json:"added"`,
}

MAX_COSTS :: 3

// Measures each procedure's own code. A named or anonymous procedure inside
// its body is measured on its own and adds nothing here.
measure_procedures :: proc(p: ^Project) {
	for file in p.files {
		for procedure, index in file.procs {
			procedure.metrics = measure_procedure(file.tree, procedure, index)
			halstead := measure_halstead(file, procedure, index)
			procedure.metrics.effort = halstead_effort(&halstead)
			procedure.metrics.tokens = halstead.total_operators + halstead.total_operands
		}
	}
}

@(private = "file")
measure_procedure :: proc(tree: []Tree_Node, procedure: ^Procedure, index: int) -> (m: Procedure_Metrics) {
	costs := make([dynamic]Cost)
	m.lines = procedure.end_line - procedure.line + 1
	m.cyclomatic = 1
	if params := procedure.lit.type.params; params != nil {
		for field in params.list do m.parameters += max(len(field.names), 1)
	}
	for i in procedure.node + 1 ..< tree[procedure.node].end {
		if tree[i].owner != index do continue
		before := m.cognitive
		defer if line := tree[i].node.pos.line; m.cognitive > before {
			if len(costs) > 0 && costs[len(costs) - 1].line == line do costs[len(costs) - 1].added += m.cognitive - before
			else do append(&costs, Cost{line, m.cognitive - before})
		}
		#partial switch n in tree[i].node.derived {
		case ^ast.If_Stmt:
			m.cyclomatic += 1
			if is_else_branch(tree, i) {
				m.cognitive += 1
			} else {
				m.cognitive += 1 + nesting_at(tree, i, procedure.node)
			}
			if n.else_stmt != nil {
				if _, chained := n.else_stmt.derived.(^ast.If_Stmt); !chained do m.cognitive += 1
			}
		case ^ast.For_Stmt:
			if n.cond != nil do m.cyclomatic += 1
			m.cognitive += 1 + nesting_at(tree, i, procedure.node)
		case ^ast.Range_Stmt:
			m.cyclomatic += 1
			m.cognitive += 1 + nesting_at(tree, i, procedure.node)
		case ^ast.Switch_Stmt, ^ast.Type_Switch_Stmt:
			m.cognitive += 1 + nesting_at(tree, i, procedure.node)
		case ^ast.Case_Clause:
			if len(n.list) > 0 do m.cyclomatic += 1
		case ^ast.Ternary_If_Expr:
			m.cyclomatic += 1
			m.cognitive += 1 + nesting_at(tree, i, procedure.node)
		case ^ast.Or_Else_Expr, ^ast.Or_Return_Expr:
			m.cyclomatic += 1
		case ^ast.Or_Branch_Expr:
			m.cyclomatic += 1
			if n.label != nil do m.cognitive += 1
		case ^ast.Branch_Stmt:
			if n.label != nil do m.cognitive += 1
		case ^ast.Binary_Expr:
			if !is_logical(n.op.kind) do continue
			m.cyclomatic += 1
			// `a && b && c` reads as one condition; a change of operator does not.
			parent := effective_parent(tree, i)
			if parent != NO_NODE {
				if outer, ok := tree[parent].node.derived.(^ast.Binary_Expr); ok && outer.op.kind == n.op.kind do continue
			}
			m.cognitive += 1
		}
		if is_counted_statement(tree, i) do m.statements += 1
		if is_nesting(tree, i) do m.nesting = max(m.nesting, 1 + nesting_at(tree, i, procedure.node))
	}
	slice.stable_sort_by(costs[:], proc(a, b: Cost) -> bool {return a.added > b.added})
	m.costs = costs[:min(len(costs), MAX_COSTS)]
	return
}

@(private = "file")
is_logical :: proc(kind: tokenizer.Token_Kind) -> bool {
	return kind == .Cmp_And || kind == .Cmp_Or
}

@(private = "file")
is_else_branch :: proc(tree: []Tree_Node, index: int) -> bool {
	parent := tree[index].parent
	if parent == NO_NODE do return false
	outer, ok := tree[parent].node.derived.(^ast.If_Stmt)
	return ok && outer.else_stmt != nil && &outer.else_stmt.stmt_base == tree[index].node
}

// Structures that push their body one level deeper. An `else if` stays on the
// level of its chain, and `when` is decided at compile time.
@(private = "file")
is_nesting :: proc(tree: []Tree_Node, index: int) -> bool {
	#partial switch _ in tree[index].node.derived {
	case ^ast.If_Stmt: return !is_else_branch(tree, index)
	case ^ast.For_Stmt, ^ast.Range_Stmt, ^ast.Switch_Stmt, ^ast.Type_Switch_Stmt: return true
	}
	return false
}

@(private = "file")
nesting_at :: proc(tree: []Tree_Node, index, root: int) -> (depth: int) {
	child := index
	for i := tree[index].parent; i != root && i != NO_NODE; i = tree[i].parent {
		if is_nesting(tree, i) && !is_header(tree[i].node, tree[child].node) do depth += 1
		child = i
	}
	return
}

// The condition and initialiser of a structure are not inside it.
@(private = "file")
is_header :: proc(structure, child: ^ast.Node) -> bool {
	same :: proc(a: ^$T, b: ^ast.Node) -> bool {
		return a != nil && rawptr(a) == rawptr(b)
	}
	#partial switch n in structure.derived {
	case ^ast.If_Stmt: return same(n.init, child) || same(n.cond, child)
	case ^ast.For_Stmt: return same(n.init, child) || same(n.cond, child) || same(n.post, child)
	case ^ast.Range_Stmt: return same(n.init, child) || same(n.expr, child)
	case ^ast.Switch_Stmt: return same(n.init, child) || same(n.cond, child)
	case ^ast.Type_Switch_Stmt: return same(n.tag, child) || same(n.expr, child)
	}
	return false
}

// Counts statements rather than lines, because `do` bodies and `;` put
// several on one line.
@(private = "file")
is_counted_statement :: proc(tree: []Tree_Node, index: int) -> bool {
	#partial switch _ in tree[index].node.derived {
	case ^ast.Expr_Stmt,
	     ^ast.Assign_Stmt,
	     ^ast.Value_Decl,
	     ^ast.If_Stmt,
	     ^ast.When_Stmt,
	     ^ast.For_Stmt,
	     ^ast.Range_Stmt,
	     ^ast.Unroll_Range_Stmt,
	     ^ast.Switch_Stmt,
	     ^ast.Type_Switch_Stmt,
	     ^ast.Return_Stmt,
	     ^ast.Defer_Stmt,
	     ^ast.Branch_Stmt,
	     ^ast.Using_Stmt: return true
	}
	return false
}

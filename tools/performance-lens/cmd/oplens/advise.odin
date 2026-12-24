package main

import "core:fmt"
import "core:odin/ast"
import "core:odin/parser"
import "core:slice"
import "core:strings"

// Reads the source for heap allocation on the per-frame path. This is advice:
// it follows calls by name within one package, cannot see calls through
// procedure values, and cannot tell how often a branch is taken. The count of
// allocations that a run really made is what decides.

Advice :: struct {
	file:      string,
	line:      int,
	procedure: string,
	text:      string,
	guarded:   bool, // inside an if or after an early return: perhaps not every frame
}

Advisor :: struct {
	procs:     map[string]^ast.Proc_Lit,
	queue:     [dynamic]string,
	visited:   map[string]bool,
	advice:    [dynamic]Advice,
	early_return: map[string]bool,
	uses_temp: bool,
	frees_temp: bool,
}

@(private = "file")
Walk :: struct {
	a:         ^Advisor,
	procedure: string,
	guarded:   bool,
	collect_loops: ^[dynamic]^ast.Node,
}

@(private = "file")
visitor :: proc(w: Walk, visit: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor) -> ^ast.Visitor {
	return new_clone(ast.Visitor{visit = visit, data = new_clone(w)})
}

// "fmt.aprintf" for a call to a package's procedure, "draw" for a local one.
@(private = "file")
callee :: proc(call: ^ast.Call_Expr) -> string {
	#partial switch e in call.expr.derived_expr {
	case ^ast.Ident: return e.name
	case ^ast.Selector_Expr:
		if left, ok := e.expr.derived_expr.(^ast.Ident); ok do return fmt.aprintf("%s.%s", left.name, e.field.name)
	}
	return ""
}

@(private = "file")
is_temp :: proc(e: ^ast.Expr) -> bool {
	if s, ok := e.derived_expr.(^ast.Selector_Expr); ok do return s.field.name == "temp_allocator"
	return false
}

@(private = "file")
allocates :: proc(name: string) -> bool {
	switch name {
	case "make", "new", "new_clone", "slice.clone", "strings.concatenate", "strings.join", "strings.repeat", "strings.split", "strings.to_lower", "strings.to_upper": return true
	}
	for prefix in ([]string{"fmt.aprint", "fmt.caprint", "strings.clone", "os.read_entire_file"}) do if strings.has_prefix(name, prefix) do return true
	return false
}

@(private = "file")
visit_hot :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil do return nil
	w := (^Walk)(v.data)
	#partial switch n in node.derived {
	case ^ast.Proc_Lit: return nil // runs when called, not here
	case ^ast.If_Stmt:
		if w.guarded do return v
		inner := w^
		inner.guarded = true
		return visitor(inner, visit_hot)
	case ^ast.Return_Stmt:
		if w.guarded do w.a.early_return[w.procedure] = true
	case ^ast.Selector_Expr:
		if n.field.name == "temp_allocator" do w.a.uses_temp = true
	case ^ast.Call_Expr:
		name := callee(n)
		if name in w.a.procs do append(&w.a.queue, name)
		if strings.has_prefix(name, "fmt.tprint") || strings.has_prefix(name, "fmt.ctprint") do w.a.uses_temp = true
		temp := false
		for arg in n.args {
			if is_temp(arg) do temp = true
			if f, ok := arg.derived_expr.(^ast.Field_Value); ok && is_temp(f.value) do temp = true
		}
		if name == "free_all" && temp do w.a.frees_temp = true
		if allocates(name) && !temp {
			append(&w.a.advice, Advice{node.pos.file, node.pos.line, w.procedure, fmt.aprintf("%s allocates on the heap", name), w.guarded || w.a.early_return[w.procedure]})
		}
	}
	return v
}

@(private = "file")
visit_loops :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil do return nil
	w := (^Walk)(v.data)
	#partial switch n in node.derived {
	case ^ast.For_Stmt: append(w.collect_loops, n.body); return nil
	case ^ast.Range_Stmt: append(w.collect_loops, n.body); return nil
	case ^ast.Proc_Lit: return nil
	}
	return v
}

@(private = "file")
visit_procs :: proc(v: ^ast.Visitor, node: ^ast.Node) -> ^ast.Visitor {
	if node == nil do return nil
	w := (^Walk)(v.data)
	if d, ok := node.derived.(^ast.Value_Decl); ok && !d.is_mutable {
		for value, i in d.values {
			lit, is_proc := value.derived_expr.(^ast.Proc_Lit)
			if !is_proc || lit.body == nil || i >= len(d.names) do continue
			if name, named := d.names[i].derived_expr.(^ast.Ident); named do w.a.procs[name.name] = lit
		}
	}
	return v
}

advise :: proc(path: string, loops, hot: []string) -> (out: []Advice, problem: string) {
	pkg, ok := parser.parse_package_from_path(path)
	if !ok do return nil, fmt.aprintf("cannot parse %s", path)
	a: Advisor
	for _, file in pkg.files do for decl in file.decls do ast.walk(visitor({a = &a}, visit_procs), decl)

	for name in loops {
		lit, found := a.procs[name]
		if !found do return nil, fmt.aprintf("there is no procedure %s in %s", name, path)
		bodies: [dynamic]^ast.Node
		ast.walk(visitor({a = &a, collect_loops = &bodies}, visit_loops), lit.body)
		if len(bodies) == 0 do return nil, fmt.aprintf("%s has no loop", name)
		a.uses_temp, a.frees_temp = false, false
		for b in bodies do ast.walk(visitor({a = &a, procedure = name}, visit_hot), b)
		follow(&a)
		if a.uses_temp && !a.frees_temp do append(&a.advice, Advice{lit.pos.file, lit.pos.line, name, "the frame uses context.temp_allocator but never calls free_all on it, so it grows without end", false})
	}
	for name in hot {
		if name not_in a.procs do return nil, fmt.aprintf("there is no procedure %s in %s", name, path)
		append(&a.queue, name)
	}
	follow(&a)
	slice.sort_by(a.advice[:], proc(x, y: Advice) -> bool { return x.line < y.line if x.file == y.file else x.file < y.file })
	return a.advice[:], ""

	follow :: proc(a: ^Advisor) {
		for len(a.queue) > 0 {
			name := pop(&a.queue)
			if a.visited[name] do continue
			a.visited[name] = true
			ast.walk(visitor({a = a, procedure = name}, visit_hot), a.procs[name].body)
		}
	}
}

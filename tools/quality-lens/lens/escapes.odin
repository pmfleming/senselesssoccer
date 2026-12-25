package lens

import "core:odin/ast"
import "core:strings"

// A place where the code steps outside what the compiler or the runtime
// checks. A count of places to look at, not of mistakes.
Escape :: struct {
	kind:      string `json:"kind"`,
	file:      string `json:"file"`,
	line:      int `json:"line"`,
	procedure: string `json:"procedure"`,
	class:     string `json:"class"`,
}

// What each kind gives up. The kinds are listed even at zero, so that a report
// shows what was looked for.
ESCAPE_KINDS := [?][2]string {
	{"no_bounds_check", "indices are not checked"},
	{"no_type_assert", "failed type assertions are not caught"},
	{"transmute", "bits are read as another type"},
	{"pointer_cast", "a pointer is converted to another pointer type or from an integer"},
	{"pointer_arithmetic", "memory is reached by address, or by index into a [^]T without a length"},
	{"rawptr", "a declaration drops the type of what it points to"},
	{"uninitialised", "--- leaves memory unset"},
	{"raw_union", "fields share memory without a tag"},
	{"user_ptr", "context.user_ptr or user_index passes data past the signature"},
	{"foreign", "a foreign block is taken on trust"},
	{"inline_asm", "assembly is opaque to every check"},
	{"ignored_error", "an error is dropped on purpose, by _ or or_else"},
	{"disabled_call", "@(disabled) calls vanish, arguments included"},
	{"vet_exemption", "a file switches a vet check off"},
}

find_escapes :: proc(p: ^Project) -> []Escape {
	escapes := make([dynamic]Escape)
	for file in p.files {
		if file.broken do continue
		for tag in file.ast.tags {
			if strings.contains(tag.text, "+vet") && strings.contains(tag.text, "!") do append(&escapes, Escape{"vet_exemption", file.path, tag.pos.line, "", class_name(file.class)})
		}
		for node, i in file.tree {
			kind := escape_kind(file, i)
			if kind == "" do continue
			escape := Escape{kind, file.path, node.node.pos.line, "", class_name(file.class)}
			owner := node.owner
			if lit, is_proc := node.node.derived.(^ast.Proc_Lit); is_proc && lit.body != nil do for procedure, k in file.procs do if procedure.node == i do owner = k
			if owner != NO_NODE do escape.procedure, escape.class = file.procs[owner].name, class_name(file.procs[owner].class)
			append(&escapes, escape)
		}
	}
	return escapes[:]
}

@(private = "file")
escape_kind :: proc(file: ^Source_File, index: int) -> string {
	node := file.tree[index].node
	if .No_Bounds_Check in node.state_flags do return "no_bounds_check"
	if .No_Type_Assert in node.state_flags do return "no_type_assert"
	#partial switch n in node.derived {
	case ^ast.Proc_Lit: return "no_bounds_check" if n.body != nil && .No_Bounds_Check in n.tags else ""
	case ^ast.Struct_Type: return "raw_union" if n.is_raw_union else ""
	case ^ast.Undef: return "uninitialised"
	case ^ast.Foreign_Block_Decl: return "foreign"
	case ^ast.Asm_Template: return "inline_asm"
	case ^ast.Value_Decl: return "disabled_call" if has_attribute(n, "disabled") else "ignored_error" if n.is_mutable && drops_error(file, n.names, n.values) else ""
	case ^ast.Assign_Stmt: return "ignored_error" if drops_error(file, n.lhs, n.rhs) else ""
	case ^ast.Or_Else_Expr: return "ignored_error" if is_error(file, n.x) else ""
	case ^ast.Type_Cast: return "transmute" if n.tok.kind == .Transmute else conversion_kind(file, n.type, n.expr)
	case ^ast.Call_Expr: return call_escape(file, n)
	case ^ast.Index_Expr: return "pointer_arithmetic" if strings.has_prefix(expr_type(file, n.expr), "[^]") else ""
	case ^ast.Slice_Expr: return "pointer_arithmetic" if strings.has_prefix(expr_type(file, n.expr), "[^]") || is_multi_pointer(n.expr) else ""
	case ^ast.Selector_Expr:
		owner, is_context := n.expr.derived.(^ast.Implicit)
		return "user_ptr" if is_context && owner.tok.kind == .Context && strings.has_prefix(n.field.name, "user_") else ""
	case ^ast.Ident: return "rawptr" if n.name == "rawptr" && !is_converted_to(file, index) else ""
	}
	return ""
}

@(private = "file")
call_escape :: proc(file: ^Source_File, call: ^ast.Call_Expr) -> string {
	callee := ast.unparen_expr(call.expr)
	if len(call.args) == 1 do if kind := conversion_kind(file, callee, call.args[0]); kind != "" do return kind
	if ident := callee_ident(call); ident != nil {
		switch ident.name {
		case "ptr_offset", "ptr_sub", "ptr_to_bytes", "slice_ptr", "from_ptr", "byte_slice": return "pointer_arithmetic"
		}
	}
	return ""
}

// `(^T)(p)` and `cast(^T)p`. Conversions to rawptr are left out: they are
// harmless until something is made of the result.
@(private = "file")
conversion_kind :: proc(file: ^Source_File, type, value: ^ast.Expr) -> string {
	#partial switch t in ast.unparen_expr(type).derived {
	case ^ast.Pointer_Type, ^ast.Multi_Pointer_Type:
		from := expr_type(file, value)
		return "" if from == "untyped nil" else "pointer_cast"
	}
	return ""
}

@(private = "file")
is_multi_pointer :: proc(expr: ^ast.Expr) -> bool {
	call, is_call := ast.unparen_expr(expr).derived.(^ast.Call_Expr)
	if !is_call do return false
	_, found := ast.unparen_expr(call.expr).derived.(^ast.Multi_Pointer_Type)
	return found
}

@(private = "file")
is_converted_to :: proc(file: ^Source_File, index: int) -> bool {
	parent := effective_parent(file.tree, index)
	if parent == NO_NODE do return false
	#partial switch n in file.tree[parent].node.derived {
	case ^ast.Call_Expr: return true
	case ^ast.Type_Cast: return n.tok.kind == .Cast
	}
	return false
}

// `_ = f()` and `x, _ := f()` where the dropped result is f's error.
@(private = "file")
drops_error :: proc(file: ^Source_File, targets, values: []^ast.Expr) -> bool {
	if len(values) != 1 || len(targets) == 0 do return false
	ident, is_ident := targets[len(targets) - 1].derived.(^ast.Ident)
	return is_ident && ident.name == "_" && is_error(file, values[0])
}

@(private = "file")
is_error :: proc(file: ^Source_File, expr: ^ast.Expr) -> bool {
	_, type := returned_error(file, expr)
	return type != ""
}

count_escapes :: proc(escapes: []Escape, kind, class: string) -> (count: int) {
	for escape in escapes do if escape.kind == kind && escape.class == class do count += 1
	return
}

package lens

import "core:odin/ast"
import "core:strconv"
import "core:strings"

// The type of an expression as the compiler writes it, or "" when it cannot
// be told from the exported identifiers. Callers must treat "" as unknown.
expr_type :: proc(file: ^Source_File, expr: ^ast.Expr) -> string {
	if expr == nil do return ""
	#partial switch e in expr.derived {
	case ^ast.Paren_Expr: return expr_type(file, e.expr)
	case ^ast.Ident: return entity_type(file, entity_at(file, e.pos.offset))
	case ^ast.Selector_Expr: return entity_type(file, entity_at(file, e.field.pos.offset))
	case ^ast.Deref_Expr:
		if base := expr_type(file, e.expr); strings.has_prefix(base, "^") do return base[1:]
	case ^ast.Index_Expr:
		if element, ok := element_type(expr_type(file, e.expr)); ok do return element
	case ^ast.Slice_Expr:
		base := expr_type(file, e.expr)
		if base == "string" || base == "string16" do return base
		if element, ok := element_type(base); ok do return strings.concatenate({"[]", element})
	case ^ast.Call_Expr:
		entity := callee_entity(file, e)
		if entity == nil do return ""
		if entity.kind == .Type do return entity.name
		signature, ok := parse_signature(entity_type(file, entity))
		if ok && len(signature.results) > 0 && !strings.contains(signature.results[0], "$") do return signature.results[0]
	}
	return ""
}

// The element of an array, slice or dynamic array, also behind one pointer.
element_type :: proc(type: string) -> (element: string, ok: bool) {
	t := strings.trim_prefix(type, "^")
	t = strings.trim_prefix(t, "#soa")
	if !strings.has_prefix(t, "[") do return "", false
	close := strings.index_byte(t, ']')
	if close < 0 do return "", false
	return t[close + 1:], true
}

// The size of a type in bytes on a 64-bit target.
type_size :: proc(file: ^Source_File, type: string) -> (size: int, ok: bool) {
	switch type {
	case "u8", "i8", "byte", "bool", "b8": return 1, true
	case "u16", "i16", "f16", "b16": return 2, true
	case "u32", "i32", "f32", "b32", "rune": return 4, true
	case "u64", "i64", "f64", "b64", "int", "uint", "uintptr", "rawptr", "cstring", "typeid", "complex64": return 8, true
	case "u128", "i128", "string", "any", "complex128", "quaternion128": return 16, true
	}
	if strings.has_prefix(type, "[]") do return 16, true
	if strings.has_prefix(type, "^") || strings.has_prefix(type, "[^]") do return 8, true
	if strings.has_prefix(type, "[") {
		close := strings.index_byte(type, ']')
		if close < 0 do return 0, false
		count, is_number := strconv.parse_int(type[1:close])
		element, known := type_size(file, type[close + 1:])
		return count * element, is_number && known
	}
	if file.semantics == nil do return 0, false
	// Types are exported by bare name, so two packages can disagree on one.
	for entity in file.semantics.data.entities {
		if entity.kind != .Type || entity.name != type || entity.size == 0 do continue
		if ok && size != entity.size do return 0, false
		size, ok = entity.size, true
	}
	return
}

package lens

import "core:odin/ast"
import "core:reflect"
import "core:slice"
import "core:strings"

// A line that holds only a closing brace.
NO_STATEMENT :: -1

@(private = "file")
Edit :: struct {
	offset, remove: int,
	insert:         string,
}

// Writes each statement of a block on a line of its own and turns `do` into
// braces, unless told only to copy. `starts` holds the original offset of what each new line begins with.
split_statements :: proc(file: ^Source_File, split: bool) -> (text: string, starts: []int) {
	edits := make([dynamic]Edit)
	if split do for node, i in file.tree {
		#partial switch n in node.node.derived {
		case ^ast.Block_Stmt:
			if n.uses_do do split_do(file, i, n, &edits)
			else do split_list(file, n.stmts, "{;", &edits)
		case ^ast.Case_Clause: split_list(file, n.body, ":;", &edits)
		}
	}
	return apply_edits(file.src, edits[:])
}

// `do x` becomes `{`, x and `}` on three lines.
@(private = "file")
split_do :: proc(file: ^Source_File, index: int, block: ^ast.Block_Stmt, edits: ^[dynamic]Edit) {
	statement := block.stmts[0]
	before := strings.trim_right_space(file.src[:statement.pos.offset])
	if !strings.has_suffix(before, "do") do return
	end := len(strings.trim_right(file.src[:last_offset(file.tree[index:file.tree[index].end])], "; \t\r\n"))
	append(edits, Edit{len(before) - 2, 2, "{"}, Edit{statement.pos.offset, 0, "\n"}, Edit{end, 0, "\n}"})
	// `do x; else do y` may not keep its semicolon after a brace.
	rest := strings.trim_left_space(file.src[end:])
	if !strings.has_prefix(rest, ";") do return
	if strings.has_prefix(strings.trim_left_space(rest[1:]), "else") do append(edits, Edit{len(file.src) - len(rest), 1, ""})
}

// The parser gives `break` and its like no end unless they have a label, and
// what ends in one inherits the mistake.
@(private = "file")
last_offset :: proc(tree: []Tree_Node) -> (end: int) {
	for node in tree {
		end = max(end, node.node.end.offset)
		if branch, is_branch := node.node.derived.(^ast.Branch_Stmt); is_branch do end = max(end, branch.pos.offset + len(branch.tok.text))
	}
	return
}

// Whether new text parses to the same tree as the file it was made from.
same_shape :: proc(file: ^Source_File, text: string) -> bool {
	scratch: Project
	copy := Source_File{path = file.path, fullpath = file.fullpath, src = text}
	parse_source(&scratch, &copy)
	if len(copy.tree) != len(file.tree) do return false
	for node, i in copy.tree {
		original := file.tree[i]
		if node.parent != original.parent || reflect.union_variant_typeid(node.node.derived) != reflect.union_variant_typeid(original.node.derived) do return false
	}
	return true
}

// Starts a line for each statement that follows one of `separators`.
@(private = "file")
split_list :: proc(file: ^Source_File, statements: []^ast.Stmt, separators: string, edits: ^[dynamic]Edit) {
	for statement in statements {
		offset := statement.pos.offset
		before := strings.trim_right(file.src[:offset], " \t")
		if before == "" || strings.index_byte(separators, before[len(before) - 1]) < 0 do continue
		append(edits, Edit{offset, 0, "\n"})
	}
}

@(private = "file")
apply_edits :: proc(src: string, edits: []Edit) -> (text: string, starts: []int) {
	slice.stable_sort_by(edits, proc(a, b: Edit) -> bool {return a.offset < b.offset})
	b := strings.builder_make()
	lines := make([dynamic]int)
	append(&lines, first_visible(src, 0))
	at := 0
	copy_until :: proc(b: ^strings.Builder, lines: ^[dynamic]int, src: string, from, to: int) {
		for i in from ..< to do if src[i] == '\n' do append(lines, first_visible(src, i + 1))
		strings.write_string(b, src[from:to])
	}
	for edit in edits {
		if edit.offset < at do continue
		copy_until(&b, &lines, src, at, edit.offset)
		strings.write_string(&b, edit.insert)
		if strings.has_prefix(edit.insert, "\n") do append(&lines, edit.offset if edit.insert == "\n" else NO_STATEMENT)
		at = edit.offset + edit.remove
	}
	copy_until(&b, &lines, src, at, len(src))
	return strings.to_string(b), lines[:]
}

@(private = "file")
first_visible :: proc(src: string, offset: int) -> int {
	for i in offset ..< len(src) do if src[i] != ' ' && src[i] != '\t' do return i if src[i] != '}' else NO_STATEMENT
	return NO_STATEMENT
}

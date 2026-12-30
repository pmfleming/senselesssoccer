package lens

import "core:hash"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:slice"

Clone_Instance :: struct {
	file:       string `json:"file"`,
	start_line: int `json:"start_line"`,
	end_line:   int `json:"end_line"`,
	procedure:  string `json:"procedure"`,
}

Clone_Group :: struct {
	tokens:    int `json:"tokens"`,
	instances: []Clone_Instance `json:"instances"`,
}

Clone_Report :: struct {
	groups:           []Clone_Group `json:"groups"`,
	duplicated_lines: int `json:"duplicated_lines"`, // code lines, as are the next
	source_lines:     int `json:"source_lines"`,
	percent:          f64 `json:"percent"`,
}

@(private = "file")
Clone_Token :: struct {
	id:        i32, // equal for equal text; every procedure ends in an id of its own
	line:      i32,
	procedure: i32,
}

@(private = "file")
Match :: struct {
	a, b, length: int,
}

// A window repeated more often than this is boilerplate the compiler makes
// people write; comparing every pair of it would take quadratic time.
MAX_WINDOW_REPEATS :: 64

// Finds code inside procedures that repeats in shape and in the names that
// carry its meaning. Local names and literal values may differ, so a renamed
// copy is still a copy; fields, procedures and types must agree.
// Tests are looked through apart from all other code.
find_clones :: proc(p: ^Project, in_tests := false) -> (report: Clone_Report) {
	tokens := clone_tokens(p, in_tests)
	matches := repeated_ranges(tokens, p.config.clones.min_tokens, p.config.clones.min_lines)
	report.groups = group_matches(p, tokens, matches)

	for file in p.files do if (file.class == .Test) == in_tests do for kind, i in file.lines {
		if kind != .Code do continue
		report.source_lines += 1
		copied: for group in report.groups do for instance in group.instances {
			if instance.file != file.path || i + 1 < instance.start_line || i + 1 > instance.end_line do continue
			report.duplicated_lines += 1
			break copied
		}
	}
	if report.source_lines > 0 {
		report.percent = 100 * f64(report.duplicated_lines) / f64(report.source_lines)
	}
	return
}

@(private = "file")
clone_tokens :: proc(p: ^Project, in_tests: bool) -> []Clone_Token {
	tokens := make([dynamic]Clone_Token)
	ids := make(map[string]i32)
	separator := i32(-1)
	next_procedure := 0 // p.procs lists the files' procedures in file order
	for file in p.files {
		first := next_procedure
		next_procedure += len(file.procs)
		if file.broken || len(file.procs) == 0 do continue
		scanned := file.tokens
		at := 0
		for procedure, i in file.procs {
			// Inner procedures are part of the text of the outer one.
			if (procedure.class == .Test) != in_tests || file.tree[procedure.node].owner != NO_NODE do continue
			locals := local_names(file, procedure)
			body := procedure.lit.body
			for at < len(scanned) && scanned[at].pos.offset < body.pos.offset do at += 1
			previous := tokenizer.Token_Kind.Invalid
			for ; at < len(scanned) && scanned[at].pos.offset < body.end.offset; at += 1 {
				token := scanned[at]
				text := token.text
				#partial switch token.kind {
				case .Integer, .Float, .Imag: text = "0"
				case .String, .Rune: text = "\"\""
				case .Ident: if previous != .Period && locals[token.text] do text = "$local"
				}
				previous = token.kind
				id, known := ids[text]
				if !known {
					id = i32(len(ids))
					ids[text] = id
				}
				append(&tokens, Clone_Token{id, i32(token.pos.line), i32(first + i)})
			}
			append(&tokens, Clone_Token{separator, 0, -1})
			separator -= 1
		}
	}
	return tokens[:]
}

@(private = "file")
local_names :: proc(file: ^Source_File, procedure: ^Procedure) -> map[string]bool {
	names := make(map[string]bool)
	add :: proc(names: ^map[string]bool, exprs: []^ast.Expr) {
		for expr in exprs {
			if expr == nil do continue
			if ident, is_ident := expr.derived.(^ast.Ident); is_ident do names[ident.name] = true
		}
	}
	for i in procedure.node ..< file.tree[procedure.node].end {
		#partial switch n in file.tree[i].node.derived {
		case ^ast.Field: add(&names, n.names)
		case ^ast.Value_Decl: if n.is_mutable do add(&names, n.names)
		case ^ast.Range_Stmt: add(&names, n.vals)
		case ^ast.Type_Switch_Stmt:
			if assign, ok := n.tag.derived.(^ast.Assign_Stmt); ok do add(&names, assign.lhs)
		}
	}
	return names
}

@(private = "file")
repeated_ranges :: proc(tokens: []Clone_Token, min_tokens, min_lines: int) -> []Match {
	matches := make([dynamic]Match)
	seen := make(map[u64][dynamic]int)
	window := make([]i32, min_tokens)
	next_separator := 0
	for i in 0 ..< len(tokens) {
		if next_separator <= i {
			next_separator = i
			for next_separator < len(tokens) && tokens[next_separator].id >= 0 do next_separator += 1
		}
		if next_separator - i < min_tokens do continue
		for &id, k in window do id = tokens[i + k].id
		key := hash.fnv64a(slice.to_bytes(window))
		earlier := seen[key]
		if len(earlier) < MAX_WINDOW_REPEATS {
			for j in earlier {
				// A match that could start one token sooner was already found there.
				if i > 0 && j > 0 && tokens[i - 1].id == tokens[j - 1].id do continue
				length := 0
				for i + length < len(tokens) && j + length < i && tokens[i + length].id == tokens[j + length].id do length += 1
				if length < min_tokens do continue
				lines := min(tokens[i + length - 1].line - tokens[i].line, tokens[j + length - 1].line - tokens[j].line) + 1
				if int(lines) >= min_lines do append(&matches, Match{j, i, length})
			}
			append(&earlier, i)
			seen[key] = earlier
		}
	}
	return matches[:]
}

// Keeps the longest matches and drops those that lie inside them, then joins
// matches that share a copy into one group.
@(private = "file")
group_matches :: proc(p: ^Project, tokens: []Clone_Token, matches: []Match) -> []Clone_Group {
	slice.stable_sort_by(matches, proc(a, b: Match) -> bool {return a.length > b.length})
	covered := make([]bool, len(tokens))
	Group :: struct {
		length: int,
		starts: [dynamic]int,
	}
	groups := make([dynamic]Group)
	by_start := make(map[[2]int]int)
	for match in matches {
		a_group, a_known := by_start[{match.a, match.length}]
		b_group, b_known := by_start[{match.b, match.length}]
		if a_known && b_known do continue
		if !a_known && !b_known {
			if all_covered(covered, match.a, match.length) && all_covered(covered, match.b, match.length) do continue
			append(&groups, Group{length = match.length})
			index := len(groups) - 1
			append(&groups[index].starts, match.a, match.b)
			by_start[{match.a, match.length}], by_start[{match.b, match.length}] = index, index
		} else {
			index, start := a_group if a_known else b_group, match.b if a_known else match.a
			append(&groups[index].starts, start)
			by_start[{start, match.length}] = index
		}
		for i in match.a ..< match.a + match.length do covered[i] = true
		for i in match.b ..< match.b + match.length do covered[i] = true
	}
	result := make([]Clone_Group, len(groups))
	for group, i in groups {
		slice.sort(group.starts[:])
		instances := make([]Clone_Instance, len(group.starts))
		for start, k in group.starts {
			procedure := p.procs[tokens[start].procedure]
			instances[k] = {procedure.file.path, int(tokens[start].line), int(tokens[start + group.length - 1].line), procedure.name}
		}
		result[i] = {group.length, instances}
	}
	return result
}

@(private = "file")
all_covered :: proc(covered: []bool, start, length: int) -> bool {
	for i in start ..< start + length do if !covered[i] do return false
	return true
}

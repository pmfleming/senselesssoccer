package lens

import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

Line_Kind :: enum u8 {
	Blank,
	Comment,
	Code,
}

// Tokens tell code that shrank from code that was only laid out differently.
Volume :: struct {
	code:    int `json:"code"`,
	comment: int `json:"comment"`,
	blank:   int `json:"blank"`,
	tokens:  int `json:"tokens"`,
}

// Reads the file's tokens once and marks what each line holds. Semicolons are
// left out, because the layout decides whether one is written.
scan_source :: proc(file: ^Source_File) {
	file.lines = make([]Line_Kind, strings.count(file.src, "\n") + (0 if strings.has_suffix(file.src, "\n") else 1))
	tokens := make([dynamic]tokenizer.Token)
	t: tokenizer.Tokenizer
	tokenizer.init(&t, file.src, file.fullpath, nil)
	for {
		token := tokenizer.scan(&t)
		if token.kind == .EOF do break
		if token.kind == .Semicolon do continue
		kind := Line_Kind.Comment if token.kind == .Comment else .Code
		first := token.pos.line - 1
		for line in first ..= first + strings.count(strings.trim_right(token.text, "\n"), "\n") {
			if line < len(file.lines) do file.lines[line] = max(file.lines[line], kind)
		}
		if kind == .Code do append(&tokens, token)
	}
	file.tokens = tokens[:]
	for kind in file.lines do if kind != .Blank do file.source_lines += 1
}

// Lines and tokens by class. A @(test) procedure in a product file counts as
// test code from its attributes to its end.
measure_volume :: proc(p: ^Project) -> (volume: [Code_Class]Volume) {
	for file in p.files {
		classes := make([]Code_Class, len(file.lines))
		for &class in classes do class = file.class
		for procedure in file.procs {
			if procedure.class == file.class do continue
			start := procedure.line
			if procedure.decl != nil do for attribute in procedure.decl.attributes do start = min(start, attribute.pos.line)
			for line in start ..= min(procedure.end_line, len(classes)) do classes[line - 1] = procedure.class
		}
		for kind, i in file.lines {
			v := &volume[classes[i]]
			switch kind {
			case .Blank: v.blank += 1
			case .Comment: v.comment += 1
			case .Code: v.code += 1
			}
		}
		for token in file.tokens do volume[classes[min(token.pos.line, len(classes)) - 1]].tokens += 1
	}
	return
}

// Code lines and tokens of one declaration.
declaration_volume :: proc(file: ^Source_File, node: ^ast.Node) -> (code, tokens: int) {
	for line in node.pos.line ..= min(node.end.line, len(file.lines)) do if file.lines[line - 1] == .Code do code += 1
	return code, first_token_at(file.tokens, node.end.offset) - first_token_at(file.tokens, node.pos.offset)
}

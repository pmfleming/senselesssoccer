package lens

import "core:math"
import "core:odin/ast"
import "core:odin/tokenizer"
import "core:strings"

// Halstead's four counts. The convention is that of rust-quality-lens, so that
// effort means the same in both tools: keywords, punctuation and pairs of
// brackets are operators; names, literals and types are operands; attributes
// and the declarations inside a body are left out.
Halstead :: struct {
	operators, operands:             map[string]bool,
	total_operators, total_operands: int,
}

// `length * log2(vocabulary)`, times the difficulty `n1/2 * N2/n2`. Zero for
// code without operands, where the difficulty is not defined.
halstead_effort :: proc(h: ^Halstead) -> f64 {
	if len(h.operands) == 0 do return 0
	length := f64(h.total_operators + h.total_operands)
	volume := length * math.log2(f64(len(h.operators) + len(h.operands)))
	difficulty := f64(len(h.operators)) / 2 * f64(h.total_operands) / f64(len(h.operands))
	return difficulty * volume
}

// Counts a procedure's name, signature and body.
measure_halstead :: proc(file: ^Source_File, procedure: ^Procedure, index: int) -> (h: Halstead) {
	if procedure.decl != nil do count_operand(&h, procedure.name[strings.last_index_byte(procedure.name, '.') + 1:])
	skipped := inner_declarations(file, procedure, index)
	end := procedure.lit.end.offset
	at := first_token_at(file.tokens, procedure.lit.pos.offset)
	for at < len(file.tokens) && file.tokens[at].pos.offset < end {
		offset := file.tokens[at].pos.offset
		if len(skipped) > 0 && offset >= skipped[0][0] {
			for at < len(file.tokens) && file.tokens[at].pos.offset < skipped[0][1] do at += 1
			skipped = skipped[1:]
			continue
		}
		at += count_token(&h, file.tokens[at:])
	}
	return
}

// Source ranges that are not the procedure's own code: attributes, other
// procedures, and the constants and types it declares.
@(private = "file")
inner_declarations :: proc(file: ^Source_File, procedure: ^Procedure, index: int) -> [][2]int {
	ranges := make([dynamic][2]int)
	covered := 0
	for i in procedure.node + 1 ..< file.tree[procedure.node].end {
		if file.tree[i].owner != index do continue
		node := file.tree[i].node
		inner := false
		#partial switch n in node.derived {
		case ^ast.Proc_Lit: inner = n.body != nil
		case ^ast.Value_Decl: inner = !n.is_mutable
		case ^ast.Attribute: inner = true
		}
		if !inner || node.pos.offset < covered do continue
		covered = node.end.offset
		append(&ranges, [2]int{node.pos.offset, covered})
	}
	return ranges[:]
}

@(private = "file")
count_operand :: proc(h: ^Halstead, text: string) {
	h.operands[text] = true
	h.total_operands += 1
}

// Counts the first token and returns how many belong to it.
@(private = "file")
count_token :: proc(h: ^Halstead, tokens: []tokenizer.Token) -> (used: int) {
	token, used_tokens := tokens[0], 1
	text := token.text
	#partial switch token.kind {
	case .Ident, .Integer, .Float, .Imag, .Rune, .String, .Context, .Undef:
		count_operand(h, text)
		return 1
	case .Close_Paren, .Close_Bracket, .Close_Brace: return 1 // counted with its partner
	case .Hash:
		// `#partial` is one operator, not an operator and a name.
		if len(tokens) > 1 && tokens[1].kind == .Ident {
			text = strings.concatenate({"#", tokens[1].text})
			used_tokens = 2
		}
	case .Colon:
		// `:=` and `::` are two tokens each.
		if len(tokens) > 1 && (tokens[1].kind == .Eq || tokens[1].kind == .Colon) && tokens[1].pos.offset == token.pos.offset + 1 {
			text = ":=" if tokens[1].kind == .Eq else "::"
			used_tokens = 2
		}
	}
	h.operators[text] = true
	h.total_operators += 1
	return used_tokens
}

first_token_at :: proc(tokens: []tokenizer.Token, offset: int) -> int {
	low, high := 0, len(tokens)
	for low < high {
		middle := (low + high) / 2
		if tokens[middle].pos.offset < offset do low = middle + 1
		else do high = middle
	}
	return low
}

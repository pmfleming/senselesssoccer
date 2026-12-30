package lens

import "core:fmt"
import "core:hash"
import "core:odin/ast"
import "core:slice"
import "core:strings"
import "core:unicode"

// A rule's facts come from the syntax tree alone, or also from the types and
// names the compiler resolved. Without the latter a rule abstains.
Rule_Needs :: enum {
	Syntax,
	Types,
}

Rule :: struct {
	id:        string,
	level:     string, // default level
	needs:     Rule_Needs,
	summary:   string,
	rationale: string,
	source:    string,
	limits:    string, // what it knowingly misses or gets wrong
	// Returns what it skipped in files it otherwise covers, if anything.
	run:       proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding) -> (abstained: string),
}

Finding :: struct {
	rule:        string `json:"rule"`,
	level:       string `json:"level"`,
	kind:        string `json:"kind"`, // "static" or "signal"
	file:        string `json:"file"`,
	line:        int `json:"line"`,
	column:      int `json:"column"`,
	procedure:   string `json:"procedure"`,
	class:       string `json:"class"`, // "project" or "test"
	message:     string `json:"message"`,
	excess:      f64 `json:"excess"`, // of a signal: how far the measurement is beyond its limit
	fingerprint: string `json:"fingerprint"`,
	status:      string `json:"status"`, // "new" or "baseline"
}

// What a rule could look at. A rule that skipped files says so here instead
// of looking clean.
Rule_Result :: struct {
	id:              string `json:"id"`,
	level:           string `json:"level"`,
	status:          string `json:"status"`, // "evaluated", "partial", "not_evaluated" or "off"
	files_evaluated: int `json:"files_evaluated"`,
	files_total:     int `json:"files_total"`,
	findings:        int `json:"findings"`,
	reason:          string `json:"reason"`,
}

rule_exists :: proc(id: string) -> bool {
	for rule in RULES do if rule.id == id do return true
	return false
}

rule_level :: proc(config: ^Config, rule: ^Rule) -> string {
	setting := config.rules[rule.id]
	return setting.level if setting.level != "" else rule.level
}

run_rules :: proc(p: ^Project, findings: ^[dynamic]Finding, results: ^[dynamic]Rule_Result) {
	for &rule in RULES {
		result := Rule_Result{id = rule.id, level = rule_level(&p.config, &rule), files_total = len(p.files)}
		if result.level == "off" {
			result.status, result.reason = "off", "switched off in the config"
			append(results, result)
			continue
		}
		for file in p.files {
			if !file.broken && (rule.needs == .Syntax || file.semantics != nil) do result.files_evaluated += 1
		}
		before := len(findings)
		abstained := rule.run(p, &rule, findings)
		result.findings = len(findings) - before
		switch {
		case result.files_evaluated > 0 && abstained != "":
			result.status, result.reason = "partial", abstained
		case result.files_evaluated == result.files_total:
			result.status = "evaluated"
		case result.files_evaluated == 0:
			result.status, result.reason = "not_evaluated", "no file could be evaluated; see the gaps"
		case:
			result.status, result.reason = "partial", "some files could not be evaluated; see the gaps"
		}
		append(results, result)
	}
}

// Files a rule may look at, given what it needs.
rule_covers :: proc(rule: ^Rule, file: ^Source_File) -> bool {
	return !file.broken && (rule.needs == .Syntax || file.semantics != nil)
}

report :: proc(p: ^Project, rule: ^Rule, out: ^[dynamic]Finding, file: ^Source_File, index: int, format: string, args: ..any) {
	if glob_match_any(p.config.rules[rule.id].exclude, file.path) do return
	node := file.tree[index].node
	owner := file.tree[index].owner
	// A finding on a whole procedure sits on its declaration.
	if lit, is_proc := node.derived.(^ast.Proc_Lit); is_proc && lit.body != nil {
		for procedure, i in file.procs do if procedure.node == index do owner = i
	}
	finding := Finding {
		rule    = rule.id,
		level   = rule_level(&p.config, rule),
		kind    = "static",
		file    = file.path,
		line    = node.pos.line,
		column  = node.pos.column,
		class   = class_name(file.class),
		message = fmt.aprintf(format, ..args),
	}
	if owner != NO_NODE {
		finding.procedure = file.procs[owner].name
		finding.class = class_name(file.procs[owner].class)
	}
	append(out, finding)
}

class_name :: proc(class: Code_Class) -> string {
	names := [Code_Class]string{.Project = "project", .Debug = "debug", .Test = "test"}
	return names[class]
}

// Orders findings and gives each an identity that survives edits elsewhere in
// the file: the rule, file, procedure and message, not the line. Equal
// findings are told apart by their order.
finish_findings :: proc(findings: []Finding) {
	slice.sort_by(findings, proc(a, b: Finding) -> bool {
		if a.file != b.file do return a.file < b.file
		if a.line != b.line do return a.line < b.line
		if a.column != b.column do return a.column < b.column
		return a.rule < b.rule
	})
	seen := make(map[string]int)
	for &finding in findings {
		identity := strings.join({finding.rule, finding.file, finding.procedure, stable_message(finding.message)}, "\x00")
		count := seen[identity]
		seen[identity] = count + 1
		text := fmt.aprintf("%s\x00%d", identity, count)
		finding.fingerprint = fmt.aprintf("%016x", hash.fnv64a(transmute([]u8)text))
		if finding.status == "" do finding.status = "new"
	}
}

// Numbers in a message are measurements and line references, which move
// without the problem changing. Those inside a name are not.
@(private = "file")
stable_message :: proc(message: string) -> string {
	b := strings.builder_make()
	in_name, in_number := false, false
	for c in message {
		is_digit := c >= '0' && c <= '9'
		in_name = c == '_' || unicode.is_letter(c) || (in_name && is_digit)
		if in_name || !is_digit do strings.write_rune(&b, c)
		else if !in_number do strings.write_byte(&b, '#')
		in_number = is_digit && !in_name
	}
	return strings.to_string(b)
}

package lens

import "core:fmt"

SIGNAL_PREFIX :: "signal."

// Turns measurements above their limit into signals. Test code is measured
// but not judged: long, flat test procedures are normal.
limit_signals :: proc(p: ^Project, m: ^Measurements, findings: ^[dynamic]Finding) {
	limits := p.config.limits
	signal :: proc(level, name, file: string, line: int, procedure: string, excess: f64, format: string, args: ..any) -> Finding {
		return {rule = fmt.aprintf("%s%s", SIGNAL_PREFIX, name), level = level, kind = "signal", file = file, line = line, column = 1, excess = excess, procedure = procedure, class = "project", message = fmt.aprintf(format, ..args)}
	}
	for procedure in m.procedures {
		if procedure.class == "test" do continue
		checks := [?]struct {
			name, text:   string,
			value, limit: f64,
		} {
			{"cyclomatic", "cyclomatic complexity", f64(procedure.cyclomatic), f64(limits.cyclomatic)},
			{"cognitive", "cognitive complexity", f64(procedure.cognitive), f64(limits.cognitive)},
			{"effort", "Halstead effort", procedure.effort, limits.effort},
			{"nesting", "nesting depth", f64(procedure.nesting), f64(limits.nesting)},
			{"parameters", "parameter count", f64(procedure.parameters), f64(limits.parameters)},
			{"statements", "statement count", f64(procedure.statements), f64(limits.statements)},
		}
		for check in checks {
			if check.limit == 0 || check.value <= check.limit do continue
			append(findings, signal(limits.level, check.name, procedure.file, procedure.line, procedure.procedure, check.value - check.limit, "%s has %s %.0f, above %.0f", procedure.procedure, check.text, check.value, check.limit))
		}
	}
	for file in m.files {
		if file.class == "test" || limits.file_lines == 0 || file.source_lines <= limits.file_lines do continue
		append(findings, signal(limits.level, "file-lines", file.file, 1, "", f64(file.source_lines - limits.file_lines), "the file has %d source lines, above %d", file.source_lines, limits.file_lines))
	}
	for file in m.coupling.files {
		if file.class != "project" || !file.known || file.locality >= limits.locality do continue
		append(findings, signal(limits.level, "locality", file.file, 1, "", limits.locality - file.locality, "the file has locality %.1f, below %.1f: it uses %d files and %d use it", file.locality, limits.locality, len(file.uses), len(file.used_by)))
	}
	for item in m.usage.unused {
		append(findings, signal(limits.level, "unused", item.file, item.line, "", 0, "%s %s is %s", item.kind, item.name, unused_text(item.status)))
	}
	if limits.duplication_percent > 0 && m.clones.percent > limits.duplication_percent {
		first := m.clones.groups[0].instances[0]
		append(findings, signal(limits.level, "duplication", first.file, first.start_line, "", m.clones.percent - limits.duplication_percent, "%.1f%% of project code is duplicated, above %.1f%%; this is the longest copy", m.clones.percent, limits.duplication_percent))
	}
}

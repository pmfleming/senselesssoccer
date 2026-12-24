package lens

import "core:fmt"

SIGNAL_PREFIX :: "signal."

// Turns measurements above their limit into signals. Test code is measured
// but not judged: long, flat test procedures are normal.
limit_signals :: proc(p: ^Project, clones: Clone_Report, findings: ^[dynamic]Finding) {
	limits := p.config.limits
	for procedure in p.procs {
		if procedure.class == .Test do continue
		m := procedure.metrics
		checks := [?]struct {
			name, text:   string,
			value, limit: int,
		} {
			{"cyclomatic", "cyclomatic complexity", m.cyclomatic, limits.cyclomatic},
			{"cognitive", "cognitive complexity", m.cognitive, limits.cognitive},
			{"nesting", "nesting depth", m.nesting, limits.nesting},
			{"parameters", "parameter count", m.parameters, limits.parameters},
			{"statements", "statement count", m.statements, limits.statements},
		}
		for check in checks {
			if check.limit == 0 || check.value <= check.limit do continue
			append(
				findings,
				Finding {
					rule = fmt.aprintf("%s%s", SIGNAL_PREFIX, check.name),
					level = limits.level,
					kind = "signal",
					file = procedure.file.path,
					line = procedure.line,
					column = 1,
					procedure = procedure.name,
					class = "project",
					message = fmt.aprintf("%s has %s %d, above %d", procedure.name, check.text, check.value, check.limit),
				},
			)
		}
	}
	for file in p.files {
		if file.class == .Test || limits.file_lines == 0 || file.source_lines <= limits.file_lines do continue
		append(findings, Finding{rule = SIGNAL_PREFIX + "file-lines", level = limits.level, kind = "signal", file = file.path, line = 1, column = 1, class = "project", message = fmt.aprintf("the file has %d source lines, above %d", file.source_lines, limits.file_lines)})
	}
	if limits.duplication_percent > 0 && clones.percent > limits.duplication_percent {
		first := clones.groups[0].instances[0]
		append(findings, Finding{rule = SIGNAL_PREFIX + "duplication", level = limits.level, kind = "signal", file = first.file, line = first.start_line, column = 1, class = "project", message = fmt.aprintf("%.1f%% of project code is duplicated, above %.1f%%; this is the longest copy", clones.percent, limits.duplication_percent)})
	}
}

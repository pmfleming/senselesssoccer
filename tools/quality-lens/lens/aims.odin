package lens

import "core:fmt"
import "core:strings"

// The four directions a review looks in. They are never added up.
AIMS := [?][2]string {
	{"complexity", "Cognitive, cyclomatic and effort"},
	{"structure", "Leverage and locality"},
	{"reduction", "Dead code, cloning, escape hatches and lines"},
	{"tests", "Coverage and test volume"},
}

// One number under a heading, with the direction that improves it. `known` is
// false when the evidence is missing; the value then means nothing.
Aim_Metric :: struct {
	aim:    string `json:"aim"`,
	id:     string `json:"id"`,
	label:  string `json:"label"`,
	better: string `json:"better"`, // "lower", "higher", or "" for a number that only gives context
	known:  bool `json:"known"`,
	value:  f64 `json:"value"`,
	at:     string `json:"at"`, // where a worst case is
}

// Product code only, unless the label says otherwise.
summarise_aims :: proc(p: ^Project, m: ^Measurements) -> []Aim_Metric {
	metrics := make([dynamic]Aim_Metric)
	complexity_metrics(&metrics, m, p.config.limits)
	structure_metrics(&metrics, m)
	reduction_metrics(&metrics, m)
	test_metrics(&metrics, m)
	// Code that does not parse is missing from all but the counts of lines and tokens.
	for file in m.files do if !file.parsed {
		for &metric in metrics do if !strings.has_prefix(metric.id, "lines.") && !strings.has_prefix(metric.id, "tokens.") do metric.known = false
		break
	}
	return metrics[:]
}

@(private = "file")
complexity_metrics :: proc(out: ^[dynamic]Aim_Metric, m: ^Measurements, limits: Limits) {
	Tally :: struct {
		id, label:          string,
		total, over, limit: f64,
		worst:              f64,
		at:                 string,
	}
	tallies := [?]Tally {
		{id = "cognitive", label = "cognitive complexity", limit = f64(limits.cognitive)},
		{id = "cyclomatic", label = "cyclomatic complexity", limit = f64(limits.cyclomatic)},
		{id = "effort", label = "Halstead effort", limit = limits.effort},
	}
	procedures, decisions := 0, 0
	for procedure in m.procedures {
		if procedure.class != "project" do continue
		procedures += 1
		decisions += procedure.cyclomatic - 1
		values := [?]f64{f64(procedure.cognitive), f64(procedure.cyclomatic), procedure.effort}
		for &tally, i in tallies {
			tally.total += values[i]
			if tally.limit > 0 && values[i] > tally.limit do tally.over += 1
			if values[i] > tally.worst do tally.worst, tally.at = values[i], fmt.aprintf("%s:%d %s", procedure.file, procedure.line, procedure.procedure)
		}
	}
	add := proc(out: ^[dynamic]Aim_Metric, id, label: string, value: f64, better := "lower", at := "") {
		append(out, Aim_Metric{"complexity", id, label, better, true, value, at})
	}
	for tally in tallies {
		add(out, fmt.aprintf("%s.total", tally.id), fmt.aprintf("%s, total", tally.label), tally.total)
		add(out, fmt.aprintf("%s.worst", tally.id), fmt.aprintf("%s, worst procedure", tally.label), tally.worst, at = tally.at)
		if tally.limit > 0 do add(out, fmt.aprintf("%s.over", tally.id), fmt.aprintf("procedures above %v", tally.limit), tally.over)
	}
	add(out, "decisions", "decisions, total (not changed by splitting)", f64(decisions))
	add(out, "procedures", "procedures", f64(procedures), "")
}

@(private = "file")
structure_metrics :: proc(out: ^[dynamic]Aim_Metric, m: ^Measurements) {
	files, links, data_links, own, all, surface, lines, in_cycle: int
	locality, leverage: f64
	worst := Aim_Metric{value = 100}
	known := true
	for file in m.coupling.files {
		if file.class != "project" do continue
		known &&= file.known
		files += 1
		links += len(file.uses)
		data_links += file.data_only
		own += file.own
		all += file.all
		surface += file.surface
		lines += file.lines_behind
		in_cycle += 1 if file.in_cycle else 0
		locality += file.locality
		leverage += file.leverage
		if file.locality < worst.value do worst.value, worst.at = file.locality, file.file
	}
	count := f64(max(files, 1))
	add :: proc(out: ^[dynamic]Aim_Metric, known: bool, id, label: string, value: f64, better: string, at := "") {
		append(out, Aim_Metric{"structure", id, label, better, known, value, at})
	}
	add(out, known, "locality.mean", "locality of files, mean", locality / count, "higher")
	add(out, known, "locality.worst", "locality, worst file", worst.value, "higher", worst.at)
	add(out, known, "own_references", "references that stay in their file (%)", percent(own, all), "higher")
	add(out, known, "links", "links between files", f64(links), "lower")
	add(out, known, "links.data", "of which only for types and constants", f64(data_links), "")
	add(out, known, "cycles", "files that depend on each other in a circle", f64(in_cycle), "lower")
	add(out, known, "leverage.mean", "leverage of files, mean (rises with every link)", leverage / count, "")
	add(out, known, "depth", "code lines per declaration other files use", f64(lines) / f64(max(surface, 1)), "higher")
	add(out, true, "files", "files", f64(files), "")
	packages: f64
	for pkg in m.coupling.packages do packages += pkg.locality
	add(out, true, "packages.locality", "locality of packages, mean", packages / f64(max(len(m.coupling.packages), 1)), "higher")
}

@(private = "file")
reduction_metrics :: proc(out: ^[dynamic]Aim_Metric, m: ^Measurements) {
	add :: proc(out: ^[dynamic]Aim_Metric, id, label: string, value: int, better := "lower", known := true) {
		append(out, Aim_Metric{"reduction", id, label, better, known, f64(value), ""})
	}
	dead, dead_lines, tests_only, debug_only: int
	for item in m.usage.unused do switch item.status {
	case "test_only": tests_only += 1
	case "debug_only": debug_only += 1
	case:
		dead += 1
		dead_lines += item.lines
	}
	escapes := 0
	for escape in m.escapes do if escape.class == "project" do escapes += 1
	add(out, "dead", "dead declarations, fields and members (all code)", dead, known = m.usage.known)
	add(out, "dead.lines", "code lines in them", dead_lines, known = m.usage.known)
	add(out, "dead.tests_only", "product declarations only tests reach", tests_only, known = m.usage.known)
	add(out, "dead.debug_only", "product declarations only debug tools reach", debug_only, known = m.usage.known)
	add(out, "clones.lines", "duplicated lines", m.clones.duplicated_lines)
	add(out, "clones.groups", "groups of copies", len(m.clones.groups))
	add(out, "escapes", "escape hatches", escapes)
	add(out, "lines.product", "product code lines", m.volume.project.code)
	add(out, "lines.debug", "debug tool code lines", m.volume.debug.code)
	add(out, "tokens.product", "product and debug tool tokens (not changed by layout)", m.volume.project.tokens + m.volume.debug.tokens)
	add(out, "lines.comment", "comment lines in product code", m.volume.project.comment, "")
	add(out, "lines.blank", "blank lines in product code", m.volume.project.blank, "")
}

@(private = "file")
test_metrics :: proc(out: ^[dynamic]Aim_Metric, m: ^Measurements) {
	add :: proc(out: ^[dynamic]Aim_Metric, id, label: string, value: f64, better: string, known := true) {
		append(out, Aim_Metric{"tests", id, label, better, known, value, ""})
	}
	c := &m.coverage
	known := c.status == "complete"
	never := 0
	for procedure in c.procedures do if procedure.class == "project" && procedure.covered == 0 do never += 1
	idle, single := 0, 0
	for test in c.tests {
		if !test.whole do single += 1
		if test.removable do idle += 1
	}
	test_lines := m.volume.test.code
	add(out, "coverage", fmt.aprintf("product %ss run by tests (%%)", c.unit if c.unit != "" else "line"), percent(c.covered, c.units), "higher", known)
	add(out, "coverage.missed", "not run by any test", f64(c.units - c.covered), "lower", known)
	add(out, "coverage.never", "product procedures no test runs", f64(never), "lower", known)
	add(out, "test.lines", "test code lines", f64(test_lines), "lower")
	add(out, "test.tokens", "test tokens (not changed by layout)", f64(m.volume.test.tokens), "lower")
	add(out, "test.clones", "duplicated test lines", f64(m.test_clones.duplicated_lines), "lower")
	add(out, "test.procedures", "@(test) procedures", f64(m.test_procedures), "")
	add(out, "test.ratio", "product code lines per test code line", f64(m.volume.project.code) / f64(max(test_lines, 1)), "", test_lines > 0)
	add(out, "test.gain", "product units covered per test code line", f64(c.covered) / f64(max(test_lines, 1)), "higher", known && test_lines > 0)
	if known && single > 1 do add(out, "test.removable", "tests that could go together without losing coverage", f64(idle), "lower")
}

percent :: proc(part, whole: int) -> f64 {
	return 100 * f64(part) / f64(whole) if whole > 0 else 0
}

package lens

import "core:fmt"
import "core:math"
import "core:strings"
import "core:time"

TOOL_VERSION :: "0.2.0"
REPORT_SCHEMA :: "oqlens.report/2"

Section :: enum {
	Gates,
	Measurements,
	Findings,
}
Sections :: bit_set[Section]

Report :: struct {
	schema:       string `json:"schema"`,
	tool_version: string `json:"tool_version"`,
	generated_at: string `json:"generated_at"`,
	command:      string `json:"command"`,
	sections:     []string `json:"sections"`, // what this command looked at; the others are empty, not clean
	project:      Project_Summary `json:"project"`,
	toolchain:    string `json:"toolchain"`, // `odin version`, or empty when it did not run
	settings:     []string `json:"settings"`, // what decides the meaning of the numbers
	idle_patterns: []string `json:"idle_patterns"`, // of the config, matching no file
	complete:     bool `json:"complete"`,
	gaps:         []Gap `json:"gaps"`,
	gates:        []Gate_Result `json:"gates"`,
	rules:        []Rule_Result `json:"rules"`,
	findings:     []Finding `json:"findings"`,
	measurements: Measurements `json:"measurements"`,
	baseline:     Baseline_Result `json:"baseline"`,
	decision:     Decision `json:"decision"`,
}

Project_Summary :: struct {
	root:       string `json:"root"`,
	config:     string `json:"config"`,
	packages:   int `json:"packages"`,
	files:      int `json:"files"`,
	procedures: int `json:"procedures"`,
}

Measurements :: struct {
	aims:            []Aim_Metric `json:"aims"`,
	volume:          Volume_Report `json:"volume"`,
	usage:           Usage_Report `json:"usage"`,
	escapes:         []Escape `json:"escapes"`,
	coverage:        Coverage_Report `json:"coverage"`,
	test_procedures: int `json:"test_procedures"`,
	files:      []File_Measurement `json:"files"`,
	procedures: []Procedure_Measurement `json:"procedures"`,
	clones:     Clone_Report `json:"clones"`,
	test_clones:     Clone_Report `json:"test_clones"`,
	coupling:   Coupling_Report `json:"coupling"`,
}

Volume_Report :: struct {
	project: Volume `json:"project"`,
	debug:   Volume `json:"debug"`,
	test:    Volume `json:"test"`,
}

File_Measurement :: struct {
	file:         string `json:"file"`,
	class:        string `json:"class"`,
	source_lines: int `json:"source_lines"`,
	parsed:       bool `json:"parsed"`,
	typed:        bool `json:"typed"`,
}

Procedure_Measurement :: struct {
	file:       string `json:"file"`,
	line:       int `json:"line"`,
	procedure:  string `json:"procedure"`,
	class:      string `json:"class"`,
	lines:      int `json:"lines"`,
	statements: int `json:"statements"`,
	parameters: int `json:"parameters"`,
	nesting:    int `json:"nesting"`,
	cyclomatic: int `json:"cyclomatic"`,
	cognitive:  int `json:"cognitive"`,
	effort:     f64 `json:"effort"`,
	tokens:     int `json:"tokens"`,
	costs:      []Cost `json:"costs"`,
}

Decision :: struct {
	status:    string `json:"status"`, // "pass", "fail" or "incomplete"
	exit_code: int `json:"exit_code"`,
	reasons:   []string `json:"reasons"`,
}

EXIT_PASS :: 0
EXIT_FAIL :: 1
EXIT_USAGE :: 2
EXIT_INCOMPLETE :: 3

analyse :: proc(p: ^Project, command: string, sections: Sections) -> (report: Report) {
	report.schema, report.tool_version, report.command = REPORT_SCHEMA, TOOL_VERSION, command
	report.generated_at, _ = time.time_to_rfc3339(time.now(), 0, false)
	names := make([dynamic]string)
	for section in sections do append(&names, strings.to_lower(fmt.aprint(section)))
	report.sections = names[:]
	report.project = {root = p.root, packages = len(p.packages), files = len(p.files), procedures = len(p.procs)}
	report.settings, report.idle_patterns = describe_settings(p.config), idle_patterns(p)
	version := run_command(p.runner, {"odin", "version"})
	if version.status == .Exited && version.exit_code == 0 do report.toolchain = first_line(version.stdout)
	else do add_gap(p, "toolchain", "%s", version.reason if version.reason != "" else "odin version failed")

	findings := make([dynamic]Finding)
	rules := make([dynamic]Rule_Result)
	if .Gates in sections do report.gates = run_gates(p)
	if .Measurements in sections || .Findings in sections {
		load_semantics(p)
		imports, uses := collect_imports(p), collect_file_uses(p)
		if .Measurements in sections do report.measurements = measure(p, imports, uses, &findings)
		if .Findings in sections {
			run_rules(p, &findings, &rules)
			run_architecture_rules(p, imports, uses, &findings, &rules)
		}
	}
	finish_findings(findings[:])
	report.findings, report.rules = findings[:], rules[:]
	report.gaps = p.gaps[:]
	return
}

@(private = "file")
measure :: proc(p: ^Project, imports: []Import, uses: []File_Use, findings: ^[dynamic]Finding) -> (m: Measurements) {
	measure_procedures(p)
	files := make([]File_Measurement, len(p.files))
	for file, i in p.files do files[i] = {file.path, class_name(file.class), file.source_lines, !file.broken, file.semantics != nil}
	procedures := make([]Procedure_Measurement, len(p.procs))
	for procedure, i in p.procs {
		if procedure.is_test do m.test_procedures += 1
		pm := procedure.metrics
		procedures[i] = {procedure.file.path, procedure.line, procedure.name, class_name(procedure.class), pm.lines, pm.statements, pm.parameters, pm.nesting, pm.cyclomatic, pm.cognitive, math.round(pm.effort), pm.tokens, pm.costs}
	}
	m.files, m.procedures = files, procedures
	m.clones, m.test_clones = find_clones(p), find_clones(p, in_tests = true)
	index := index_usage(p)
	m.coupling = measure_coupling(p, imports, uses, index)
	m.usage = report_usage(p, index)
	m.escapes = find_escapes(p)
	volume := measure_volume(p)
	m.volume = {volume[.Project], volume[.Debug], volume[.Test]}
	m.coverage = collect_coverage(p)
	m.aims = summarise_aims(p, &m)
	limit_signals(p, &m, findings)
	return
}

@(private = "file")
describe_settings :: proc(c: Config) -> []string {
	settings := make([]string, 8)
	settings[0] = fmt.aprintf("packages %q", c.packages)
	settings[1] = fmt.aprintf("exclude %q", c.exclude)
	settings[2] = fmt.aprintf("test_files %q", c.test_files)
	settings[3] = fmt.aprintf("debug_files %q", c.debug_files)
	settings[4] = fmt.aprintf("odin_args %q", c.odin_args)
	settings[5] = fmt.aprintf("limits %v", c.limits)
	settings[6] = fmt.aprintf("clones %v", c.clones)
	settings[7] = fmt.aprintf("coverage %v", c.coverage)
	return settings
}

// Failure wins over missing evidence, and missing evidence is never a pass.
decide :: proc(report: ^Report, config: Config) {
	failures, missing: [dynamic]string
	for gate in report.gates {
		if !gate.required || gate.status == "pass" do continue
		text := fmt.aprintf("%s of %s: %s", gate.gate, gate.package_path, gate.reason)
		append(&failures if gate.status == "fail" else &missing, text)
	}
	blocking := 0
	for finding in report.findings do if blocks(finding, config) do blocking += 1
	if blocking > 0 do append(&failures, fmt.aprintf("%d new findings at level %s or above", blocking, config.fail_on))
	for rule in report.rules {
		if rule.status == "evaluated" || rule.status == "off" || rule.level != "error" do continue
		append(&missing, fmt.aprintf("%s was not fully evaluated: %s", rule.id, rule.reason))
	}
	for gap in report.gaps do append(&missing, fmt.aprintf("%s: %s", gap.scope, gap.reason))
	report.complete = len(missing) == 0
	reasons := make([dynamic]string)
	append(&reasons, ..failures[:])
	append(&reasons, ..missing[:])
	switch {
	case len(failures) > 0: report.decision = {"fail", EXIT_FAIL, reasons[:]}
	case len(missing) > 0: report.decision = {"incomplete", EXIT_INCOMPLETE if config.require_complete else EXIT_PASS, reasons[:]}
	case: report.decision = {"pass", EXIT_PASS, reasons[:]}
	}
}

blocks :: proc(finding: Finding, config: Config) -> bool {
	if finding.status != "new" do return false
	return finding.level == "error" || (finding.level == "warning" && config.fail_on == "warning")
}

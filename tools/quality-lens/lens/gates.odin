package lens

import "core:fmt"
import tf "core:odin/tool-format"
import "core:os"
import "core:strconv"
import "core:strings"

Gate_Result :: struct {
	gate:         string `json:"gate"`,
	package_path: string `json:"package"`,
	status:       string `json:"status"`, // "pass", "fail" or "not_run"
	required:     bool `json:"required"`,
	reason:       string `json:"reason"`,
	details:      []string `json:"details"`,
	command:      string `json:"command"`,
	seconds:      f64 `json:"seconds"`,
}

MAX_DETAILS :: 50

// Runs the authoritative tools. Nothing here writes to the measured project:
// odinfmt prints to its standard output and test binaries go to a temporary
// directory.
run_gates :: proc(p: ^Project) -> []Gate_Result {
	gates := make([dynamic]Gate_Result)
	setting := p.config.gates
	any_tests := false
	for pkg in p.packages {
		if setting.format != "off" do append(&gates, format_gate(p, pkg))
		checked := Gate_Result{status = "not_run"}
		if setting.check != "off" {
			checked = check_gate(p, pkg)
			append(&gates, checked)
		}
		if setting.vet != "off" do append(&gates, vet_gate(p, pkg, checked))
		if len(active_tests(pkg)) == 0 do continue
		any_tests = true
		if setting.test != "off" do append(&gates, test_gate(p, pkg, false))
		if setting.test_sanitized != "off" do append(&gates, test_gate(p, pkg, true))
	}
	names := [?][2]string {
		{"format", setting.format},
		{"check", setting.check},
		{"vet", setting.vet},
		{"test", setting.test},
		{"test_sanitized", setting.test_sanitized},
	}
	for name in names {
		if name[1] == "off" {
			append(&gates, Gate_Result{gate = name[0], package_path = "*", status = "not_run", reason = "switched off in the config"})
		} else if !any_tests && strings.has_prefix(name[0], "test") {
			append(&gates, Gate_Result{gate = name[0], package_path = "*", status = "not_run", required = name[1] == "required", reason = "no package has @(test) procedures"})
		}
	}
	return gates[:]
}

// Without the ones in `when` branches this build never takes: the runner does not know them.
active_tests :: proc(pkg: ^Package) -> []^Procedure {
	tests := make([dynamic]^Procedure)
	for file in pkg.files do for procedure in file.procs {
		if procedure.is_test && (file.semantics == nil || !is_inactive(file, procedure.name_offset)) do append(&tests, procedure)
	}
	return tests[:]
}

@(private = "file")
format_gate :: proc(p: ^Project, pkg: ^Package) -> (gate: Gate_Result) {
	gate = {gate = "format", package_path = pkg.path, required = p.config.gates.format == "required", command = "odinfmt <file>"}
	unformatted, unknown: [dynamic]string
	commands := make([][]string, len(pkg.files))
	for file, i in pkg.files {
		command := make([]string, 2)
		command[0], command[1] = "odinfmt", file.fullpath
		commands[i] = command
	}
	for result, i in run_commands(p.runner, commands) {
		file := pkg.files[i]
		gate.seconds += result.seconds
		switch {
		case result.status != .Exited:
			gate.status, gate.reason = "not_run", result.reason
			return
		case result.exit_code != 0 || strings.trim_space(result.stderr) != "" || result.stdout == "":
			// It reports syntax it does not know on stderr and still exits with 0.
			append(&unknown, fmt.aprintf("%s: %s", file.path, first_line(result.stderr)))
		case result.stdout != file.src:
			append(&unformatted, fmt.aprintf("%s:%d", file.path, first_difference(result.stdout, file.src)))
		}
	}
	switch {
	case len(unformatted) > 0:
		gate.status, gate.reason = "fail", fmt.aprintf("%d of %d files are not formatted (first difference shown)", len(unformatted), len(pkg.files))
		gate.details = limit_details(unformatted[:])
	case len(unknown) > 0:
		gate.status, gate.reason = "not_run", fmt.aprintf("odinfmt could not parse %d files", len(unknown))
		gate.details = limit_details(unknown[:])
	case:
		gate.status = "pass"
	}
	return
}

@(private = "file")
first_difference :: proc(a, b: string) -> int {
	line := 1
	for i in 0 ..< min(len(a), len(b)) {
		if a[i] != b[i] do return line
		if a[i] == '\n' do line += 1
	}
	return line
}

@(private = "file")
check_gate :: proc(p: ^Project, pkg: ^Package) -> Gate_Result {
	return compiler_gate(p, pkg, "check", p.config.gates.check == "required", nil, "")
}

@(private = "file")
vet_gate :: proc(p: ^Project, pkg: ^Package, checked: Gate_Result) -> (gate: Gate_Result) {
	gate = {gate = "vet", package_path = pkg.path, status = "not_run", required = p.config.gates.vet == "required"}
	if checked.status == "fail" {
		gate.reason = "odin check failed"
		return
	}
	flags := make([dynamic]string)
	note := ""
	for flag in p.config.gates.vet_flags {
		// A library's public procedures are used by programs we do not see.
		if flag == "-vet-unused-procedures" && !pkg.program {
			note = "-vet-unused-procedures left out: the package has no main"
			continue
		}
		append(&flags, flag)
	}
	append(&flags, fmt.aprintf("-vet-packages:%s", pkg.name))
	return compiler_gate(p, pkg, "vet", gate.required, flags[:], note)
}

@(private = "file")
compiler_gate :: proc(p: ^Project, pkg: ^Package, name: string, required: bool, flags: []string, note: string) -> (gate: Gate_Result) {
	arguments := compiler_arguments(p, "check", pkg)
	append(&arguments, ..flags)
	append(&arguments, "-json-errors", "-max-error-count:1000")
	if !pkg.program do append(&arguments, "-no-entry-point")
	gate = {gate = name, package_path = pkg.path, required = required, reason = note}
	gate.command = strings.join(arguments[:], " ")
	result := run_command(p.runner, arguments[:])
	gate.seconds = result.seconds
	if result.status != .Exited {
		gate.status, gate.reason = "not_run", result.reason
		return
	}
	summary := parse_diagnostics(result.stderr)
	if !summary.parsed {
		gate.status, gate.reason = "not_run", fmt.aprintf("unexpected output from odin: %s", first_line(result.stderr))
		return
	}
	errors := make([dynamic]string)
	for diagnostic in summary.errors {
		if name == "vet" && is_unused_test(pkg, diagnostic) do continue
		append(&errors, describe_diagnostic(p, diagnostic))
	}
	switch {
	case len(errors) > 0:
		gate.status, gate.reason = "fail", fmt.aprintf("%d errors", len(errors))
		gate.details = limit_details(errors[:])
	case result.exit_code != 0 && len(summary.errors) == 0:
		gate.status, gate.reason = "not_run", fmt.aprintf("odin exited with %d without a diagnostic", result.exit_code)
	case:
		gate.status = "pass"
		warnings := make([dynamic]string)
		for diagnostic in summary.warnings do append(&warnings, describe_diagnostic(p, diagnostic))
		if len(warnings) > 0 do gate.reason = fmt.aprintf("%d warnings", len(warnings))
		gate.details = limit_details(warnings[:])
	}
	return
}

// `odin check` does not know that `odin test` calls @(test) procedures.
@(private = "file")
is_unused_test :: proc(pkg: ^Package, diagnostic: tf.Diagnostic) -> bool {
	if len(diagnostic.msgs) == 0 || !strings.contains(diagnostic.msgs[0], "declared but not used") do return false
	for file in pkg.files {
		if file.fullpath != diagnostic.pos.file do continue
		for procedure in file.procs do if procedure.is_test && procedure.name_offset == diagnostic.pos.offset do return true
	}
	return false
}

@(private = "file")
describe_diagnostic :: proc(p: ^Project, diagnostic: tf.Diagnostic) -> string {
	return fmt.aprintf("%s:%d:%d: %s", relative_path(p, diagnostic.pos.file), diagnostic.pos.line, diagnostic.pos.column, strings.join(diagnostic.msgs, " "))
}

@(private = "file")
limit_details :: proc(details: []string) -> []string {
	if len(details) <= MAX_DETAILS do return details
	kept := make([dynamic]string)
	append(&kept, ..details[:MAX_DETAILS])
	append(&kept, fmt.aprintf("and %d more", len(details) - MAX_DETAILS))
	return kept[:]
}

@(private = "file")
test_gate :: proc(p: ^Project, pkg: ^Package, sanitized: bool) -> (gate: Gate_Result) {
	setting := p.config.gates.test_sanitized if sanitized else p.config.gates.test
	gate = {gate = "test_sanitized" if sanitized else "test", package_path = pkg.path, status = "not_run", required = setting == "required"}
	binary := temp_path(p.runner, ".test")
	// Built and run separately, so that a compile error is not mistaken for a
	// failed test and a hanging test is stopped itself, not just its parent.
	arguments := compiler_arguments(p, "build", pkg)
	append(&arguments, "-build-mode:test", fmt.aprintf("-out:%s", binary), "-define:ODIN_TEST_FANCY=false")
	if sanitized do append(&arguments, "-debug", fmt.aprintf("-sanitize:%s", p.config.gates.sanitizer))
	if p.config.gates.fail_on_bad_memory do append(&arguments, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true")
	gate.command = strings.join(arguments[:], " ")
	build := run_command(p.runner, arguments[:])
	gate.seconds = build.seconds
	if build.status != .Exited {
		gate.reason = build.reason
		return
	}
	if build.exit_code != 0 || !os.is_file(binary) {
		gate.status = "fail"
		gate.reason = fmt.aprintf("the test build failed: %s", first_line(build.stderr))
		return
	}
	run := run_command(p.runner, {binary})
	gate.seconds += run.seconds
	output := strings.concatenate({run.stdout, run.stderr})
	summary := summarise_tests(output)
	switch {
	case run.status == .Timed_Out:
		gate.status, gate.reason = "fail", run.reason
	case run.status == .Not_Started:
		gate.reason = run.reason
	case summary.finished == "":
		gate.status = "fail"
		gate.reason = fmt.aprintf("the test run ended early with exit code %d: %s", run.exit_code, first_problem(output))
	case:
		gate.status = "pass" if run.exit_code == 0 else "fail"
		gate.reason = summary.finished
		if summary.leaks > 0 do gate.reason = fmt.aprintf("%s %d leaks or bad frees reported.", gate.reason, summary.leaks)
		gate.details = limit_details(summary.details)
	}
	return
}

Test_Summary :: struct {
	finished: string, // "Finished 3 tests in 5 ms. 2 tests failed."
	count:    int,
	leaks:    int,
	details:  []string,
}

// Reads the runner's text. Its JSON report does not compile in dev-2026-11.
summarise_tests :: proc(output: string) -> (summary: Test_Summary) {
	details := make([dynamic]string)
	for line in strings.split_lines(output) {
		trimmed := strings.trim_space(line)
		switch {
		case strings.has_prefix(trimmed, "Finished "):
			// The tests may print lines of their own that start like the runner's.
			words := strings.fields(trimmed)
			count, is_number := strconv.parse_int(words[1])
			if is_number && len(words) > 3 && strings.has_prefix(words[2], "test") && words[3] == "in" do summary.finished, summary.count = trimmed, count
		case strings.has_prefix(trimmed, "+++ leak") || strings.has_prefix(trimmed, "+++ bad free"):
			summary.leaks += 1
			append(&details, trimmed)
		case summary.finished != "" && strings.has_prefix(trimmed, "- "): append(&details, trimmed[2:])
		}
	}
	summary.details = details[:]
	return
}

@(private = "file")
first_problem :: proc(output: string) -> string {
	for line in strings.split_lines(output) {
		if strings.contains(line, "ERROR") || strings.contains(line, "FATAL") || strings.contains(line, "Sanitizer") do return strings.trim_space(line)
	}
	return "no summary was printed"
}

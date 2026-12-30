package lens

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

// Odin has no coverage tool. kcov reads the debug information of a normal
// build and notes which lines run, without changing the program. A line counts
// as run as soon as its first instruction does, which says nothing about `if x
// do y()`; so the tests are built from a copy with one statement per line.
Coverage_Report :: struct {
	status:             string `json:"status"`, // "complete", "partial" or "not_run"
	reason:             string `json:"reason"`,
	unit:               string `json:"unit"`, // "statement", or "line" when the split copy did not build
	units:              int `json:"units"`, // of product code, as are the next three
	covered:            int `json:"covered"`,
	estimated:          int `json:"estimated"`, // of the units: in procedures no test program contains
	unknown_procedures: int `json:"unknown_procedures"`, // left out of the numbers
	procedures:         []Procedure_Coverage `json:"procedures"`,
	tests:              []Test_Coverage `json:"tests"`,
}

Procedure_Coverage :: struct {
	file:      string `json:"file"`,
	line:      int `json:"line"`,
	procedure: string `json:"procedure"`,
	class:     string `json:"class"`,
	built:     bool `json:"built"`, // some test program contains it; if not, its units are estimated
	units:     int `json:"units"`,
	covered:   int `json:"covered"`,
	missed:    []int `json:"missed"`, // source lines with something that did not run
}

Test_Coverage :: struct {
	name:      string `json:"name"`,
	whole:     bool `json:"whole"`, // a program's self-test or a package's tests in one run, which cannot be split
	lines:     int `json:"lines"`, // code lines of the test itself, without its helpers
	covered:   int `json:"covered"`, // product units it runs
	own:       int `json:"own"`, // of those, the ones no other test runs
	checks:    bool `json:"checks"`, // whether something in it can fail
	within:    string `json:"within"`, // another test that runs all it runs
	removable: bool `json:"removable"`, // it and all others so marked could go without losing a covered unit
	seconds:   f64 `json:"seconds"`,
}

@(private = "file")
Unit :: struct {
	procedure: ^Procedure,
	line:      int,
	tests:     [dynamic]int,
}

@(private = "file")
Test_Run :: struct {
	command:   []string,
	output:    string,
	result:    Test_Coverage,
	test:      ^Procedure, // nil when the run is a whole
}

@(private = "file")
Session :: struct {
	p:         ^Project,
	mirror:    Project, // the copy the tests are built from
	starts:    map[string][]int, // for each split file, the original offset of each line
	runs:      [dynamic]Test_Run,
	units:     map[Unit_Key]^Unit,
	undivided: [dynamic]string, // files whose lines count as a whole
	failure:   string,
}

@(private = "file")
Unit_Key :: struct {
	path: string,
	line: int, // in the copy
}

collect_coverage :: proc(p: ^Project) -> (report: Coverage_Report) {
	report.status = "not_run"
	if p.config.coverage.mode == "off" {
		report.reason = "switched off in the config"
		return
	}
	defer if report.status != "complete" && p.config.coverage.mode == "required" do add_gap(p, "coverage", "%s", report.reason)
	// A process has one tracer at most, and kcov is one.
	if status, ok := read_text("/proc/self/status"); ok && strings.contains(status, "TracerPid:") && !strings.contains(status, "TracerPid:\t0\n") {
		report.reason = "this process is itself being traced, which rules out kcov"
		return
	}
	if version := run_command(p.runner, {"kcov", "--version"}); version.status != .Exited {
		report.reason = version.reason
		return
	}
	session: Session
	split_failure := ""
	for unit in ([?]string{"statement", "line"}) {
		split_failure = session.failure
		session = {p = p}
		report.unit = unit
		if session.failure = make_mirror(&session, unit == "statement"); session.failure != "" do break
		if prepare_runs(&session); session.failure == "" do break
	}
	if len(session.runs) == 0 {
		report.reason = session.failure if session.failure != "" else "no package has @(test) procedures and none of coverage.runs applies"
		return
	}
	execute_runs(&session)
	report.status = "complete" if session.failure == "" else "partial"
	report.reason = session.failure
	if session.failure == "" && len(session.undivided) > 0 do report.reason = fmt.aprintf("whole lines only in %s, which could not be divided safely", strings.join(session.undivided[:], ", "))
	if session.failure == "" && split_failure != "" do report.reason = fmt.aprintf("whole lines only, because the copy with one statement per line failed: %s", split_failure)
	summarise_procedures(&session, &report)
	report.tests = summarise_tests_run(&session)
	return
}

// Builds every test program. A build that fails is remembered, so that code
// only it contains is reported as unknown instead of as not covered.
@(private = "file")
prepare_runs :: proc(s: ^Session) {
	for pkg in s.p.packages {
		tests := active_tests(pkg)
		if len(tests) == 0 do continue
		binary := build_for_coverage(s, pkg, "-build-mode:test", "-define:ODIN_TEST_FANCY=false")
		if binary == "" do continue
		if !s.p.config.coverage.per_test {
			add_run(s, binary, nil, {name = pkg.path, whole = true, checks = true})
			continue
		}
		for test in tests {
			result := Test_Coverage{name = fmt.aprintf("%s.%s", pkg.name, test.name)}
			result.lines, _ = declaration_volume(test.file, &test.lit.expr_base)
			result.checks = test.file.semantics == nil || checks_something(s.p, test)
			add_run(s, binary, {fmt.aprintf("-tests:%s", result.name)}, result, test)
		}
	}
	for run in s.p.config.coverage.runs {
		if run.file != "" && !os.exists(fmt.tprintf("%s/%s", s.p.root, run.file)) do continue
		found := false
		for pkg in s.p.packages {
			if pkg.path != run.package_path do continue
			found = true
			if binary := build_for_coverage(s, pkg); binary != "" do add_run(s, binary, run.args, {name = run.name, whole = true, checks = true})
		}
		if !found do s.failure = fmt.aprintf("coverage.runs names %q, which is not a measured package", run.package_path)
	}
}

@(private = "file")
build_for_coverage :: proc(s: ^Session, pkg: ^Package, flags: ..string) -> (binary: string) {
	copied := pkg^
	copied.fullpath = fmt.aprintf("%s%s", s.mirror.root, pkg.fullpath[len(s.p.root):])
	binary = temp_path(s.p.runner, ".cov")
	arguments := compiler_arguments(&s.mirror, "build", &copied)
	append(&arguments, "-debug", fmt.aprintf("-out:%s", binary))
	append(&arguments, ..flags)
	result := run_command(s.p.runner, arguments[:])
	if result.status == .Exited && result.exit_code == 0 && os.is_file(binary) do return
	s.failure = fmt.aprintf("%s does not build for coverage: %s", pkg.path, result.reason if result.status != .Exited else first_line(result.stderr))
	return ""
}

@(private = "file")
add_run :: proc(s: ^Session, binary: string, arguments: []string, result: Test_Coverage, test: ^Procedure = nil) {
	output := temp_path(s.p.runner, ".kcov")
	command := make([dynamic]string)
	append(&command, "kcov", fmt.aprintf("--include-path=%s", s.mirror.root), fmt.aprintf("--strip-path=%s", s.mirror.root), output, binary)
	append(&command, ..arguments)
	append(&s.runs, Test_Run{command[:], fmt.aprintf("%s/%s/codecov.json", output, os.base(binary)), result, test})
}

// kcov now and then records nothing of a run that went well, about 1 in 300
// with version 43. That is noticed, because a test runs at least itself.
@(private = "file")
MAX_ATTEMPTS :: 3

@(private = "file")
Trace :: struct {
	coverage: map[string]map[string]string `json:"coverage"`,
}

@(private = "file")
execute_runs :: proc(s: ^Session) {
	files := make(map[string]^Source_File)
	for file in s.p.files do files[file.path] = file
	pending := make([dynamic]int)
	for _, i in s.runs do append(&pending, i)
	for attempt := 1; len(pending) > 0; attempt += 1 {
		commands := make([][]string, len(pending))
		for run, i in pending do commands[i] = s.runs[run].command
		again := make([dynamic]int)
		for result, i in run_commands(s.p.runner, commands) {
			run := &s.runs[pending[i]]
			run.result.seconds = result.seconds
			trace, problem := read_trace(s, files, run, result)
			if problem != "" {
				if attempt < MAX_ATTEMPTS && result.status == .Exited && result.exit_code == 0 do append(&again, pending[i])
				else do s.failure = problem
				// kcov would add the next attempt to what this one left.
				_ = os.remove_all(os.dir(os.dir(run.output)))
				continue
			}
			for path, lines in trace.coverage {
				file := files[path]
				if file == nil || file.class == .Test do continue
				for number, hits in lines do note_unit(s, file, strconv.parse_int(number) or_else 0, was_run(hits), pending[i])
			}
		}
		pending = again
	}
}

@(private = "file")
was_run :: proc(hits: string) -> bool {
	return !strings.has_prefix(hits, "0/")
}

// What kcov saw, or why that cannot be believed.
@(private = "file")
read_trace :: proc(s: ^Session, files: map[string]^Source_File, run: ^Test_Run, result: Command_Result) -> (trace: Trace, problem: string) {
	name := run.result.name
	if result.status != .Exited do return trace, fmt.aprintf("%s did not pass under kcov: %s", name, result.reason)
	if result.exit_code != 0 do return trace, fmt.aprintf("%s did not pass under kcov: exit code %d", name, result.exit_code)
	if run.test != nil && summarise_tests(strings.concatenate({result.stdout, result.stderr})).count != 1 do return trace, fmt.aprintf("the test runner did not finish %s", name)
	text, readable := read_text(run.output)
	if !readable || json.unmarshal_string(text, &trace) != nil do return trace, fmt.aprintf("kcov left no result for %s", name)
	for path, lines in trace.coverage {
		file := files[path]
		if file == nil || (run.test != nil && run.test.file != file) do continue
		starts := s.starts[path]
		for number, hits in lines {
			line := strconv.parse_int(number) or_else 0
			if !was_run(hits) || line < 1 || line > len(starts) || starts[line - 1] == NO_STATEMENT do continue
			if run.test == nil || procedure_at(file, starts[line - 1]) == run.test do return trace, ""
		}
	}
	return trace, fmt.aprintf("kcov saw nothing run in %s", name)
}

@(private = "file")
note_unit :: proc(s: ^Session, file: ^Source_File, line: int, ran: bool, test: int) {
	key := Unit_Key{file.path, line}
	unit := s.units[key]
	if unit == nil {
		starts := s.starts[file.path]
		if line < 1 || line > len(starts) || starts[line - 1] == NO_STATEMENT do return
		procedure := procedure_at(file, starts[line - 1])
		if procedure == nil || procedure.class == .Test do return
		unit = new(Unit)
		unit.procedure = procedure
		unit.line = 1 + strings.count(file.src[:starts[line - 1]], "\n")
		s.units[key] = unit
	}
	if ran do append(&unit.tests, test)
}

// The innermost procedure around an offset; inner ones come later.
@(private = "file")
procedure_at :: proc(file: ^Source_File, offset: int) -> (found: ^Procedure) {
	for procedure in file.procs {
		if min(procedure.name_offset, procedure.lit.pos.offset) <= offset && offset < procedure.lit.end.offset do found = procedure
	}
	return
}

@(private = "file")
summarise_procedures :: proc(s: ^Session, report: ^Coverage_Report) {
	by_procedure := make(map[^Procedure][dynamic]^Unit)
	for _, unit in s.units {
		units := by_procedure[unit.procedure]
		append(&units, unit)
		by_procedure[unit.procedure] = units
	}
	rows := make([dynamic]Procedure_Coverage)
	for procedure in s.p.procs {
		file := procedure.file
		if procedure.class == .Test || file.ignored do continue
		units := by_procedure[procedure]
		if len(units) == 0 {
			// The compiler leaves out what the program does not use, so nothing ran it.
			if file.semantics != nil && is_inactive(file, procedure.lit.pos.offset) do continue
			if file.semantics == nil || s.failure != "" {
				report.unknown_procedures += 1
				continue
			}
		}
		row := Procedure_Coverage{procedure.file.path, procedure.line, procedure.name, class_name(procedure.class), len(units) > 0, len(units), 0, nil}
		if !row.built do row.units = procedure.metrics.statements + 1
		missed := make([dynamic]int)
		for unit in units {
			if len(unit.tests) > 0 do row.covered += 1
			else if !slice.contains(missed[:], unit.line) do append(&missed, unit.line)
		}
		slice.sort(missed[:])
		row.missed = missed[:]
		append(&rows, row)
		if procedure.class != .Project do continue
		report.units += row.units
		report.covered += row.covered
		if !row.built do report.estimated += row.units
	}
	report.procedures = rows[:]
}

@(private = "file")
summarise_tests_run :: proc(s: ^Session) -> []Test_Coverage {
	tests := make([]Test_Coverage, len(s.runs))
	for run, i in s.runs do tests[i] = run.result
	for _, unit in s.units {
		if unit.procedure.class != .Project do continue
		for test in unit.tests do tests[test].covered += 1
		if len(unit.tests) == 1 do tests[unit.tests[0]].own += 1
	}
	if s.failure == "" do mark_removable(s, tests)
	return tests
}

// Takes away each test whose units others still run: first those that check
// nothing, then the longest.
@(private = "file")
mark_removable :: proc(s: ^Session, tests: []Test_Coverage) {
	left := make(map[^Unit]int)
	for _, unit in s.units do if unit.procedure.class == .Project do left[unit] = len(unit.tests)
	order := make([dynamic][2]int)
	for &test, i in tests do if test.own == 0 && !test.whole {
		append(&order, [2]int{-test.lines if test.checks else min(int), i})
		shared := make([]int, len(tests)) // units it has in common with each test
		for unit in left do if slice.contains(unit.tests[:], i) do for other in unit.tests do shared[other] += 1
		for other, k in tests do if k != i && shared[k] > 0 && shared[k] == test.covered do test.within = other.name
	}
	slice.sort_by(order[:], proc(a, b: [2]int) -> bool {return a[0] < b[0] || (a[0] == b[0] && a[1] < b[1])})
	next: for entry in order {
		i := entry[1]
		for unit, count in left do if count < 2 && slice.contains(unit.tests[:], i) do continue next
		tests[i].removable = true
		for unit, &count in left do if slice.contains(unit.tests[:], i) do count -= 1
	}
}

// Copies the project's product code with one statement per line and links
// everything else, so that files the code loads by path are still found.
@(private = "file")
make_mirror :: proc(s: ^Session, split: bool) -> (problem: string) {
	s.mirror = s.p^
	s.mirror.root = temp_path(s.p.runner, ".src")
	copies := make(map[string]^Source_File)
	parents := make(map[string]bool)
	for file in s.p.files {
		copies[file.fullpath] = file
		for dir := os.dir(file.fullpath); len(dir) >= len(s.p.root) && !parents[dir]; dir = os.dir(dir) do parents[dir] = true
	}
	pending := make([dynamic]string)
	append(&pending, s.p.root)
	for len(pending) > 0 {
		dir := pop(&pending)
		target := fmt.aprintf("%s%s", s.mirror.root, dir[len(s.p.root):])
		if err := os.make_directory(target); err != nil do return fmt.aprintf("cannot create %s: %v", target, err)
		entries, read_err := os.read_all_directory_by_path(dir, context.allocator)
		if read_err != nil do return fmt.aprintf("cannot read %s: %v", dir, read_err)
		for entry in entries {
			full, copy := fmt.aprintf("%s/%s", dir, entry.name), fmt.aprintf("%s/%s", target, entry.name)
			err: os.Error
			if parents[full] {
				append(&pending, full)
			} else if file := copies[full]; file != nil {
				divide := split && !file.broken && file.class != .Test
				text, starts := split_statements(file, divide)
				if divide && !same_shape(file, text) {
					append(&s.undivided, file.path)
					text, starts = split_statements(file, false)
				}
				s.starts[file.path] = starts
				err = os.write_entire_file_from_string(copy, text)
			} else {
				err = os.symlink(full, copy)
			}
			if err != nil do return fmt.aprintf("cannot write %s: %v", copy, err)
		}
	}
	return ""
}

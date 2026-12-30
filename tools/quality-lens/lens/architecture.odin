package lens

import "core:fmt"
import "core:strings"

ARCHITECTURE_PREFIX :: "architecture."

run_architecture_rules :: proc(p: ^Project, imports: []Import, uses: []File_Use, findings: ^[dynamic]Finding, results: ^[dynamic]Rule_Result) {
	for &setting in p.config.architecture {
		// The rule reports like a built-in one, under its own id.
		rule := Rule{id = strings.concatenate({ARCHITECTURE_PREFIX, setting.id}), level = setting.level}
		result := Rule_Result{id = rule.id, level = setting.level, status = "evaluated"}
		before := len(findings)
		skipped, unmeasured := 0, ""
		for file in p.files {
			if !glob_match_any(setting.files, file.path) || glob_match_any(setting.except, file.path) do continue
			result.files_total += 1
			if file.broken || (len(setting.deny_files) > 0 && file.semantics == nil) do skipped += 1
			else do result.files_evaluated += 1
			if len(setting.deny_imports) > 0 do if path := check_imports(p, &rule, &setting, file, imports, findings); path != "" do unmeasured = path
			check_file_uses(p, &rule, &setting, file, uses, findings)
		}
		result.findings = len(findings) - before
		switch {
		case result.files_total == 0:
			// Most likely a renamed file or a typo; a rule about nothing must not pass.
			result.status, result.reason = "not_evaluated", "no measured file matches its `files`"
		case result.files_evaluated == 0:
			result.status, result.reason = "not_evaluated", "its files could not be evaluated; see the gaps"
		case skipped > 0:
			result.status, result.reason = "partial", fmt.aprintf("%d files could not be evaluated; see the gaps", skipped)
		case unmeasured != "":
			result.status, result.reason = "partial", fmt.aprintf("%s is imported but not measured, so what it reaches is unknown", unmeasured)
		}
		append(results, result)
	}
}

// Returns a package on the way whose own imports are not known, if there is one.
@(private = "file")
check_imports :: proc(p: ^Project, rule: ^Rule, setting: ^Architecture_Rule, file: ^Source_File, imports: []Import, findings: ^[dynamic]Finding) -> (unmeasured: string) {
	for item in imports {
		if item.file != file do continue
		if glob_match_any(setting.deny_imports, item.path) {
			report(p, rule, findings, file, item.index, "imports %s%s", item.path, because(setting))
		} else if item.target != nil {
			visited := make(map[^Package]bool)
			if route := denied_route(setting, item.target, imports, &visited, &unmeasured); route != "" {
				report(p, rule, findings, file, item.index, "imports %s, which reaches %s%s", item.path, route, because(setting))
			}
		} else if item.local {
			unmeasured = item.path
		}
	}
	return
}

// How a local package reaches a denied import: "vendor:raylib (in ui)".
@(private = "file")
denied_route :: proc(setting: ^Architecture_Rule, pkg: ^Package, imports: []Import, visited: ^map[^Package]bool, unmeasured: ^string) -> string {
	if visited[pkg] do return ""
	visited[pkg] = true
	for item in imports {
		if item.file.pkg != pkg || item.file.class == .Test do continue
		if glob_match_any(setting.deny_imports, item.path) do return fmt.aprintf("%s (in %s)", item.path, pkg.path)
	}
	for item in imports {
		if item.file.pkg != pkg || item.file.class == .Test do continue
		if item.target == nil {
			if item.local do unmeasured^ = item.path
			continue
		}
		if route := denied_route(setting, item.target, imports, visited, unmeasured); route != "" do return route
	}
	return ""
}

@(private = "file")
check_file_uses :: proc(p: ^Project, rule: ^Rule, setting: ^Architecture_Rule, file: ^Source_File, uses: []File_Use, findings: ^[dynamic]Finding) {
	// Naming a type also touches its fields; those are reported only when no
	// package-level declaration of that file is used.
	named := make(map[^Source_File]bool)
	for use in uses do if use.from == file && use.exported do named[use.to] = true
	for use in uses {
		if use.from != file || !glob_match_any(setting.deny_files, use.to.path) do continue
		if !use.exported {
			if named[use.to] do continue
			named[use.to] = true
		}
		report(p, rule, findings, file, use.index, "uses %s from %s%s", use.name, use.to.path, because(setting))
	}
}

@(private = "file")
because :: proc(setting: ^Architecture_Rule) -> string {
	return fmt.aprintf(": %s", setting.reason) if setting.reason != "" else ""
}

package tests

import "../lens"
import "core:fmt"
import "core:mem/virtual"
import "core:testing"

@(private = "file")
findings_of :: proc(t: ^testing.T, runner: ^lens.Runner, name: string) -> (^lens.Project, lens.Report) {
	project := load_fixture(t, runner, name, fixture_config())
	return project, lens.analyse(project, "findings", {.Findings})
}

@(test)
baseline_accepts_old_findings_only :: proc(t: ^testing.T) {
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)
	runner: lens.Runner
	project, report := findings_of(t, &runner, "discarded_error")
	defer lens.runner_destroy(&runner)
	lens.decide(&report, project.config)
	testing.expect_value(t, report.decision.status, "fail")
	testing.expect_value(t, report.decision.exit_code, 1)

	// Accept all but the last finding, plus one that is gone.
	path := fmt.aprintf("%s/baseline.json", runner.temp_dir)
	kept := make([dynamic]lens.Finding)
	append(&kept, ..report.findings[:len(report.findings) - 1])
	append(&kept, lens.Finding{rule = "gone", fingerprint = "0000000000000000"})
	testing.expect_value(t, lens.write_baseline(path, kept[:]), "")
	baseline, problem := lens.load_baseline(path)
	testing.expect_value(t, problem, "")
	accepted, stale := lens.apply_baseline(baseline, report.findings)
	testing.expect_value(t, accepted, len(report.findings) - 1)
	testing.expect_value(t, stale, 1)
	lens.decide(&report, project.config)
	testing.expect_value(t, report.decision.status, "fail")

	testing.expect_value(t, lens.write_baseline(path, report.findings), "")
	baseline, problem = lens.load_baseline(path)
	lens.apply_baseline(baseline, report.findings)
	lens.decide(&report, project.config)
	testing.expect_value(t, report.decision.status, "pass")
	testing.expect_value(t, report.decision.exit_code, 0)
}

@(test)
baseline_accepts_no_more_than_it_saw :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	baseline := lens.Baseline{findings = {{fingerprint = "a", excess = 5}}}
	findings := []lens.Finding{{fingerprint = "a", excess = 6, status = "new"}, {fingerprint = "a", excess = 4, status = "new"}}
	accepted, stale := lens.apply_baseline(baseline, findings)
	testing.expect_value(t, findings[0].status, "new")
	testing.expect_value(t, findings[1].status, "baseline")
	testing.expect_value(t, accepted, 1)
	testing.expect_value(t, stale, 0)
}

@(test)
missing_evidence_is_not_a_pass :: proc(t: ^testing.T) {
	config := lens.default_config()
	arena: Arena
	context.allocator = virtual.arena_allocator(&arena)
	defer virtual.arena_destroy(&arena)

	report := lens.Report {
		gates = []lens.Gate_Result{{gate = "test", status = "not_run", required = true, reason = "no compiler"}},
	}
	lens.decide(&report, config)
	testing.expect_value(t, report.decision.status, "incomplete")
	testing.expect_value(t, report.decision.exit_code, 3)
	testing.expect(t, !report.complete)

	report.gates[0].required = false
	report.gaps = []lens.Gap{{"a.odin", "does not parse"}}
	lens.decide(&report, config)
	testing.expect_value(t, report.decision.exit_code, 3)

	// Tolerated gaps change the exit code, never the claim.
	config.require_complete = false
	lens.decide(&report, config)
	testing.expect_value(t, report.decision.exit_code, 0)
	testing.expect_value(t, report.decision.status, "incomplete")

	report.gates[0] = {gate = "vet", status = "fail", required = true}
	lens.decide(&report, config)
	testing.expect_value(t, report.decision.exit_code, 1)
}

@(test)
levels_decide_what_blocks :: proc(t: ^testing.T) {
	config := lens.default_config()
	testing.expect(t, lens.blocks({level = "warning", status = "new"}, config))
	testing.expect(t, !lens.blocks({level = "info", status = "new"}, config))
	testing.expect(t, !lens.blocks({level = "error", status = "baseline"}, config))
	config.fail_on = "error"
	testing.expect(t, !lens.blocks({level = "warning", status = "new"}, config))
	testing.expect(t, lens.blocks({level = "error", status = "new"}, config))
}

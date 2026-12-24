package lens

import "core:fmt"
import "core:slice"
import "core:strings"

// Below this many commits a ranking by change frequency says little.
SHORT_HISTORY :: 10

Churn_Report :: struct {
	status:  string `json:"status"`, // "available", "limited" or "unavailable"
	reason:  string `json:"reason"`,
	commits: int `json:"commits"`,
	files:   map[string]int `json:"files"`,
}

// Procedures that are both hard to follow and often changed come first.
Hotspot :: struct {
	file:      string `json:"file"`,
	line:      int `json:"line"`,
	procedure: string `json:"procedure"`,
	cognitive: int `json:"cognitive"`,
	commits:   int `json:"commits"`, // that touched the file
	score:     int `json:"score"`, // cognitive * commits, only for ranking
}

measure_churn :: proc(p: ^Project) -> (report: Churn_Report) {
	unavailable :: proc(p: ^Project, reason: string) -> Churn_Report {
		add_gap(p, "churn", "no change history: %s", reason)
		return {status = "unavailable", reason = reason}
	}
	shallow := run_command(p.runner, {"git", "-C", p.root, "rev-parse", "--is-shallow-repository"})
	if shallow.status != .Exited do return unavailable(p, shallow.reason)
	if shallow.exit_code != 0 do return unavailable(p, first_line(shallow.stderr))
	log := run_command(p.runner, {"git", "-C", p.root, "-c", "core.quotepath=off", "log", "--format=%x01", "--name-only", "--relative", "--", "."})
	if log.status != .Exited do return unavailable(p, log.reason)
	if log.exit_code != 0 do return unavailable(p, first_line(log.stderr))

	touched := make(map[string]int)
	for line in strings.split_lines(log.stdout) {
		if line == "\x01" do report.commits += 1
		else if strings.has_suffix(line, ".odin") do touched[line] += 1
	}
	untracked := 0
	for file in p.files {
		if count, known := touched[file.path]; known do report.files[file.path] = count
		else do untracked += 1
	}
	report.status = "available"
	switch {
	case strings.trim_space(shallow.stdout) == "true":
		report.status, report.reason = "limited", "the clone is shallow"
	case report.commits < SHORT_HISTORY:
		report.status, report.reason = "limited", fmt.aprintf("only %d commits", report.commits)
	case untracked > 0:
		report.status = "limited"
	}
	if untracked > 0 {
		report.reason = strings.join({report.reason, fmt.aprintf("%d files have no history", untracked)}, "; " if report.reason != "" else "")
	}
	return
}

rank_hotspots :: proc(p: ^Project, churn: Churn_Report) -> []Hotspot {
	hotspots := make([dynamic]Hotspot)
	for procedure in p.procs {
		if procedure.class == .Test || procedure.metrics.cognitive == 0 do continue
		commits, known := churn.files[procedure.file.path]
		if !known do continue
		cognitive := procedure.metrics.cognitive
		append(&hotspots, Hotspot{procedure.file.path, procedure.line, procedure.name, cognitive, commits, cognitive * commits})
	}
	slice.stable_sort_by(hotspots[:], proc(a, b: Hotspot) -> bool {return a.score > b.score})
	return hotspots[:]
}

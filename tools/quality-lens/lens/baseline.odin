package lens

import "core:encoding/json"
import "core:fmt"
import "core:os"

BASELINE_SCHEMA :: "oqlens.baseline/2"

// Accepted findings. The text beside each fingerprint is for the reader of a
// diff; only the fingerprint and the excess are compared.
Baseline :: struct {
	schema:   string `json:"schema"`,
	findings: []Baseline_Entry `json:"findings"`,
}

Baseline_Entry :: struct {
	fingerprint: string `json:"fingerprint"`,
	rule:        string `json:"rule"`,
	file:        string `json:"file"`,
	procedure:   string `json:"procedure"`,
	message:     string `json:"message"`,
	excess:      f64 `json:"excess"`,
}

Baseline_Result :: struct {
	path:     string `json:"path"`, // empty when no baseline is in use
	accepted: int `json:"accepted"`, // findings of this run that it covers
	stale:    int `json:"stale"`, // entries nothing matches any more
}

load_baseline :: proc(path: string) -> (baseline: Baseline, problem: string) {
	if !os.is_file(path) do return baseline, fmt.aprintf("cannot read the baseline %s; create it with `oqlens baseline`", path)
	problem = read_json(path, &baseline, &baseline.schema, BASELINE_SCHEMA)
	return
}

// Reads one of this tool's own files into `value`, whose field `found` names its format.
read_json :: proc(path: string, value: ^$T, found: ^string, schema: string) -> (problem: string) {
	text, ok := read_text(path)
	if !ok do return fmt.aprintf("cannot read %s", path)
	if err := json.unmarshal_string(text, value); err != nil do return fmt.aprintf("cannot decode %s: %v", path, err)
	if found^ != schema do return fmt.aprintf("%s has schema %q, expected %q", path, found^, schema)
	return ""
}

apply_baseline :: proc(baseline: Baseline, findings: []Finding) -> (accepted, stale: int) {
	known := make(map[string]f64)
	for entry in baseline.findings do known[entry.fingerprint] = entry.excess
	matched := make(map[string]bool)
	for &finding in findings {
		excess := known[finding.fingerprint] or_continue
		matched[finding.fingerprint] = true
		// What was accepted may get better, not worse.
		if finding.excess <= excess do finding.status = "baseline"
		else do finding.message = fmt.aprintf("%s (worse than the baseline accepts)", finding.message)
	}
	return len(matched), len(known) - len(matched)
}

write_baseline :: proc(path: string, findings: []Finding) -> (problem: string) {
	entries := make([]Baseline_Entry, len(findings))
	for finding, i in findings do entries[i] = {finding.fingerprint, finding.rule, finding.file, finding.procedure, finding.message, finding.excess}
	return write_json(path, Baseline{BASELINE_SCHEMA, entries})
}

write_json :: proc(path: string, value: any) -> (problem: string) {
	data, err := json.marshal(value, {pretty = true, sort_maps_by_key = true})
	if err != nil do return fmt.aprintf("cannot encode %s: %v", path, err)
	text := fmt.aprintf("%s\n", string(data))
	if write_err := os.write_entire_file(path, text); write_err != nil do return fmt.aprintf("cannot write %s: %v", path, write_err)
	return ""
}

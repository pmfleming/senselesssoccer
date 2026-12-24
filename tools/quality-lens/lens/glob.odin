package lens

import "core:strings"

// Matches a project-relative path against a pattern. `*` and `?` stay inside
// one path segment, `**` matches any number of segments, including none.
// The colon of an import path separates like a slash, so "vendor:**" is every
// vendor package.
glob_match :: proc(pattern, path: string) -> bool {
	pattern_head, pattern_rest, pattern_more := split_segment(pattern)
	if pattern_head == "**" {
		if !pattern_more do return true
		rest := path
		for {
			if glob_match(pattern_rest, rest) do return true
			_, next, more := split_segment(rest)
			if !more do return false
			rest = next
		}
	}
	path_head, path_rest, path_more := split_segment(path)
	if !segment_match(pattern_head, path_head) do return false
	if !pattern_more do return !path_more
	// "dir/**" also matches "dir" itself.
	if !path_more do return pattern_rest == "**"
	return glob_match(pattern_rest, path_rest)
}

glob_match_any :: proc(patterns: []string, path: string) -> bool {
	for pattern in patterns {
		if glob_match(pattern, path) do return true
	}
	return false
}

@(private = "file")
split_segment :: proc(s: string) -> (head, rest: string, more: bool) {
	i := strings.index_any(s, "/:")
	if i < 0 do return s, "", false
	return s[:i], s[i + 1:], true
}

@(private = "file")
segment_match :: proc(pattern, s: string) -> bool {
	p, i := 0, 0
	star, mark := -1, 0
	for i < len(s) {
		if p < len(pattern) && pattern[p] == '*' {
			star, mark = p, i
			p += 1
		} else if p < len(pattern) && (pattern[p] == '?' || pattern[p] == s[i]) {
			p += 1
			i += 1
		} else if star >= 0 {
			mark += 1
			p, i = star + 1, mark
		} else {
			return false
		}
	}
	for p < len(pattern) && pattern[p] == '*' do p += 1
	return p == len(pattern)
}

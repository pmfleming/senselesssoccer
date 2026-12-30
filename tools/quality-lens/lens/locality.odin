package lens

import "core:slice"

// Rust-quality-lens's two dependency measures, with a file as the module: an
// Odin package has no modules inside. The same formulas serve for packages.
Reuse :: struct {
	locality: f64 `json:"locality"`, // 100, less 3 for each dependency above 5 (8 with main) and 0.75 for each user above 12
	leverage: f64 `json:"leverage"`, // 10 for each user, at most 100
}

measure_reuse :: proc(uses, used_by: int, entry: bool) -> Reuse {
	allowance := 8 if entry else 5
	risk := f64(max(uses - allowance, 0) * 3) + f64(max(used_by - 12, 0)) * 0.75
	return {100 - min(risk, 100), min(f64(used_by) * 10, 100)}
}

// How much of a file's work stays inside it, and how much it offers for what
// others have to know about it.
File_Interface :: struct {
	class:         string `json:"class"`,
	data_only:     int `json:"data_only"`, // files it uses only for types, fields and constants
	own_percent:   f64 `json:"own_percent"`, // of its references to the project's declarations, those to its own
	own, all:      int `json:"-"`,
	surface:       int `json:"surface"`, // package-level declarations other files name
	lines_behind:  int `json:"lines_behind"`, // its code lines
}

// A struct or enum that several procedures share. A wide one of which each
// needs little ties files together that have nothing else in common.
Shared_Type :: struct {
	name:        string `json:"name"`,
	file:        string `json:"file"`,
	line:        int `json:"line"`,
	members:     int `json:"members"`,
	files:       int `json:"files"`, // that name a member
	procedures:  int `json:"procedures"`, // that name a member
	median_used: int `json:"median_used"`, // members one such procedure names
}

measure_interfaces :: proc(p: ^Project, index: ^Usage_Index, uses: []File_Use, files: []File_Coupling) {
	at := make(map[^Source_File]int)
	for file, i in p.files do at[file] = i
	surface := make(map[^Declaration]bool)
	for use in index.uses {
		from := &files[at[use.file]]
		from.all += 1
		if use.to.file == use.file do from.own += 1
		else if use.file.class != .Test do surface[use.to.parent if use.to.parent != nil else use.to] = true
	}
	for d in surface do files[at[d.file]].surface += 1
	for file, i in p.files {
		row := &files[i]
		row.class = class_name(file.class)
		row.own_percent = 100 * f64(row.own) / f64(row.all) if row.all > 0 else 100
		for kind in file.lines do if kind == .Code do row.lines_behind += 1
		behaviour, seen: map[^Source_File]bool
		for use in uses do if use.from == file {
			seen[use.to] = true
			if !use.data do behaviour[use.to] = true
		}
		row.data_only = len(seen) - len(behaviour)
		entry := false
		for procedure in file.procs do entry ||= procedure.name == "main"
		reuse := measure_reuse(len(row.uses), len(row.used_by), entry)
		row.locality, row.leverage = reuse.locality, reuse.leverage
	}
}

shared_types :: proc(index: ^Usage_Index) -> []Shared_Type {
	Users :: map[^Declaration]map[^Declaration]bool // procedure to the members it names
	users := make(map[^Declaration]Users)
	members := make(map[^Declaration]int)
	for d in index.declarations do if d.parent != nil do members[d.parent] += 1
	for use in index.uses {
		if use.to.parent == nil || use.from == nil || use.from.kind != "procedure" do continue
		procedures := users[use.to.parent]
		named := procedures[use.from]
		named[use.to] = true
		procedures[use.from] = named
		users[use.to.parent] = procedures
	}
	types := make([dynamic]Shared_Type)
	for d in index.declarations {
		procedures := users[d]
		if len(procedures) < 2 do continue
		files := make(map[^Source_File]bool)
		counts := make([dynamic]int)
		for procedure, named in procedures {
			files[procedure.file] = true
			append(&counts, len(named))
		}
		slice.sort(counts[:])
		append(&types, Shared_Type{d.name, d.file.path, d.line, members[d], len(files), len(procedures), counts[len(counts) / 2]})
	}
	slice.stable_sort_by(types[:], proc(a, b: Shared_Type) -> bool {return a.members * a.files > b.members * b.files})
	return types[:]
}

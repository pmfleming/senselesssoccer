package lens

import "core:fmt"
import "core:odin/ast"
import tf "core:odin/tool-format"
import "core:slice"
import "core:strings"

Import :: struct {
	file:   ^Source_File,
	index:  int, // in the file's tree, or NO_NODE
	path:   string, // "core:os", "system:c", or relative to the project root for local packages
	target: ^Package, // nil when it is not one of the project's packages
	local:  bool, // given by a path, so it is source of the project even without a target
}

// A use, in one file, of something another file of the project declares.
File_Use :: struct {
	from, to: ^Source_File,
	index:    int, // of the first use in from's tree
	name:     string,
	exported: bool, // a package-level declaration, not a field or enum member
	data:     bool, // a type, a constant or a part of one, which runs no code
}

Package_Coupling :: struct {
	package_path: string `json:"package"`,
	name:         string `json:"name"`,
	program:      bool `json:"program"`,
	files:        int `json:"files"`,
	uses:         []string `json:"uses"`,
	used_by:      []string `json:"used_by"`,
	external:     []string `json:"external"`,
	using _:      Reuse,
}

File_Coupling :: struct {
	file:     string `json:"file"`,
	known:    bool `json:"known"`, // false when the compiler did not cover the file
	uses:     []string `json:"uses"`,
	used_by:  []string `json:"used_by"`,
	in_cycle: bool `json:"in_cycle"`,
	using _: Reuse,
	using _: File_Interface,
}

Coupling_Report :: struct {
	packages: []Package_Coupling `json:"packages"`,
	files:    []File_Coupling `json:"files"`,
	cycles:   [][]string `json:"cycles"`,
	types:    []Shared_Type `json:"types"`,
}

collect_imports :: proc(p: ^Project) -> []Import {
	imports := make([dynamic]Import)
	for file in p.files {
		for node, i in file.tree {
			if foreign_import, is_foreign := node.node.derived.(^ast.Foreign_Import_Decl); is_foreign {
				for path in foreign_import.fullpaths do append(&imports, Import{file = file, index = i, path = strings.trim(node_text(file, &path.expr_base), "\"`")})
			}
			decl, is_import := node.node.derived.(^ast.Import_Decl)
			if !is_import do continue
			text := strings.trim(decl.relpath.text, "\"`")
			item := Import{file = file, index = i, path = text}
			full := ""
			if !strings.contains(text, ":") {
				full = clean_join(file.pkg.fullpath, text)
				item.path = relative_path(p, full)
			} else {
				colon := strings.index_byte(text, ':')
				if root, configured := p.config.collections[text[:colon]]; configured {
					full = clean_join(resolve_from_root(p, root), text[colon + 1:])
				}
			}
			item.local = full != ""
			if item.local do for pkg in p.packages do if pkg.fullpath == full do item.target = pkg
			append(&imports, item)
		}
	}
	return imports[:]
}

@(private = "file")
clean_join :: proc(base, path: string) -> string {
	parts := make([dynamic]string)
	for part in strings.split(fmt.aprintf("%s/%s", base, path), "/") {
		switch part {
		case "", ".":
		case "..": if len(parts) > 0 do pop(&parts)
		case: append(&parts, part)
		}
	}
	return strings.concatenate({"/", strings.join(parts[:], "/")})
}

collect_file_uses :: proc(p: ^Project) -> []File_Use {
	by_path := make(map[string]^Source_File)
	for file in p.files do by_path[file.fullpath] = file
	uses := make([dynamic]File_Use)
	Key :: struct {
		from:       ^Source_File,
		to:         string,
		offset:     int,
	}
	seen := make(map[Key]bool)
	for file in p.files {
		if file.semantics == nil do continue
		for node, i in file.tree {
			ident, is_ident := node.node.derived.(^ast.Ident)
			if !is_ident do continue
			entity := entity_at(file, ident.pos.offset)
			key := entity_key(file, entity) or_continue
			target := by_path[key.path]
			if target == nil || target == file do continue
			use_key := Key{file, key.path, key.offset}
			if seen[use_key] do continue
			seen[use_key] = true
			append(&uses, File_Use{from = file, to = target, index = i, name = entity.name, exported = is_exported(entity), data = is_data(entity)})
		}
	}
	return uses[:]
}

@(private = "file")
is_data :: proc(entity: ^tf.Entity) -> bool {
	return entity.kind == .Type || entity.kind == .Constant || entity.kind == .Field
}

@(private = "file")
is_exported :: proc(entity: ^tf.Entity) -> bool {
	return entity.pkg != ""
}

measure_coupling :: proc(p: ^Project, imports: []Import, uses: []File_Use, index: ^Usage_Index) -> (report: Coupling_Report) {
	packages := make([]Package_Coupling, len(p.packages))
	for pkg, i in p.packages {
		inward, outward, external: Name_Set
		for item in imports {
			if item.file.pkg == pkg {
				if item.target == nil do name_set_add(&external, item.path)
				else do name_set_add(&outward, item.target.path)
			} else if item.target == pkg {
				name_set_add(&inward, item.file.pkg.path)
			}
		}
		packages[i] = {pkg.path, pkg.name, pkg.program, len(pkg.files), name_set_sorted(&outward), name_set_sorted(&inward), name_set_sorted(&external), measure_reuse(len(outward.names), len(inward.names), pkg.program)}
	}
	report.packages = packages

	cycles := file_cycles(p, uses)
	report.cycles = cycles
	files := make([]File_Coupling, len(p.files))
	for file, i in p.files {
		inward, outward: Name_Set
		for use in uses {
			if use.from == file do name_set_add(&outward, use.to.path)
			// A test that uses a file does not make the file more useful to the program.
			if use.to == file && (use.from.class != .Test || file.class == .Test) do name_set_add(&inward, use.from.path)
		}
		files[i] = {file = file.path, known = file.semantics != nil, uses = name_set_sorted(&outward), used_by = name_set_sorted(&inward)}
		for cycle in cycles do if slice.contains(cycle, file.path) do files[i].in_cycle = true
	}
	measure_interfaces(p, index, uses, files)
	report.files = files
	report.types = shared_types(index)
	return
}

@(private = "file")
Name_Set :: struct {
	names: map[string]bool,
}

@(private = "file")
name_set_add :: proc(set: ^Name_Set, name: string) {
	set.names[name] = true
}

@(private = "file")
name_set_sorted :: proc(set: ^Name_Set) -> []string {
	names := make([dynamic]string)
	for name in set.names do append(&names, name)
	slice.sort(names[:])
	return names[:]
}

// Groups of files that depend on each other, directly or through others.
@(private = "file")
file_cycles :: proc(p: ^Project, uses: []File_Use) -> [][]string {
	edges := make(map[^Source_File][dynamic]^Source_File)
	for use in uses {
		targets := edges[use.from]
		if !slice.contains(targets[:], use.to) do append(&targets, use.to)
		edges[use.from] = targets
	}
	reach := make(map[^Source_File]map[^Source_File]bool)
	for file in p.files {
		visited := make(map[^Source_File]bool)
		pending := make([dynamic]^Source_File)
		append(&pending, file)
		for len(pending) > 0 {
			for target in edges[pop(&pending)] {
				if visited[target] do continue
				visited[target] = true
				append(&pending, target)
			}
		}
		reach[file] = visited
	}
	cycles := make([dynamic][]string)
	assigned := make(map[^Source_File]bool)
	for file in p.files {
		if assigned[file] || !reach[file][file] do continue
		members := make([dynamic]string)
		for other in p.files {
			if reach[file][other] && reach[other][file] {
				append(&members, other.path)
				assigned[other] = true
			}
		}
		append(&cycles, members[:])
	}
	return cycles[:]
}

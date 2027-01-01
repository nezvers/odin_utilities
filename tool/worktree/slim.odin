// A slim worktree: files only for the folders a task changes and for the packages they build against. `new <name> <folder>...` names the folders
// the task edits; the packages they import (and what those import, again and again) are found from the import lines. The named folders are
// checked out whole, an imported package with its own files only (not its sub folders): a few dozen files instead of the 3,900 of the repository.
//
// Why not a link to the main checkout for the packages that are not edited (what `SHARED` does for built libraries): git writes through it.
// A folder that a sparse checkout leaves out but that exists on disk (a link puts files there) loses the skip-worktree mark at the next git command
// that looks, and the next `reset --hard`, `checkout` or `rebase` deletes those files: through the link, in the main checkout (found 2026-12-31:
// 29 tracked files of the main checkout deleted by a `git reset --hard` in a worktree; a sparse index does not help, tried). SHARED paths are
// ignored by git, which never deletes what it ignores; sources are tracked, so they are real files here.
//
// The sparse checkout uses patterns, not cone mode: a cone checks out the files of every parent folder (with `immediate_ui/widgets/graph` all the
// files of `immediate_ui`, `widgets` and the root), the patterns say exactly what is wanted.
package worktree

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:testing"

// What every worktree has whole: the tools (tool/worktree itself, tool/test, the hooks)
SLIM_ALWAYS :: []string{"tool"}

// The folders of a slim worktree, kept in its git folder (one line each: `named <folder>`)
SLIM_STATE :: "slim_state.txt"

SlimPlan :: struct {
    named: [dynamic]string,   // checked out whole
    files: [dynamic]string,   // imported by them: checked out with their own files only
}

// `relative` as seen from the folder `dir` (both with /, relative to the root of the checkout): "" and false when it leaves the checkout
slimResolve :: proc(dir, relative: string) -> (path: string, ok: bool) {
    parts: [dynamic]string
    parts.allocator = context.temp_allocator
    if dir != "" && dir != "." {
        for part in strings.split(dir, "/", context.temp_allocator) { append(&parts, part) }
    }
    for part in strings.split(relative, "/", context.temp_allocator) {
        switch part {
        case "", ".":
        case "..":
            if len(parts) == 0 { return "", false }
            pop(&parts)
        case: append(&parts, part)
        }
    }
    return strings.join(parts[:], "/", context.temp_allocator), true
}

// The folders that one source file names without a collection: `import x "../y"` and the first path after `#directory + ` (a test that builds a
// program from beside it). Collections (`core:`, `vendor:`) name nothing in the checkout.
slimImportsOf :: proc(text: string, dir: string, found: ^[dynamic]string) {
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        trimmed: string = strings.trim_space(line)
        target: string
        if strings.has_prefix(trimmed, "import ") {
            open: int = strings.index_byte(trimmed, '"')
            close: int = strings.last_index_byte(trimmed, '"')
            if open < 0 || close <= open { continue }
            target = trimmed[open + 1:close]
            if strings.contains_rune(target, ':') { continue }
        } else if at: int = strings.index(trimmed, "#directory + \""); at >= 0 {
            tail: string = trimmed[at + len("#directory + \""):]
            end: int = strings.index_byte(tail, '"')
            if end < 0 { continue }
            target = tail[:end]
            if !strings.has_prefix(target, ".") { continue }
        } else {
            continue
        }
        if path, ok := slimResolve(dir, target); ok && path != "" { append(found, path) }
    }
}

// The package folders that the files of `dir` (this folder only) import, read from the main checkout
slimPackageImports :: proc(root, dir: string) -> [dynamic]string {
    found: [dynamic]string
    found.allocator = context.temp_allocator
    entries, error := os.read_all_directory_by_path(fmt.tprintf("%s/%s", root, dir), context.temp_allocator)
    if error != nil { return found }
    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") { continue }
        data, read_error := os.read_entire_file(fmt.tprintf("%s/%s/%s", root, dir, entry.name), context.temp_allocator)
        if read_error != nil { continue }
        slimImportsOf(string(data), dir, &found)
    }
    return found
}

// Every folder with Odin files in it, inside `dir` and `dir` itself
slimPackagesIn :: proc(root, dir: string, found: ^[dynamic]string) {
    entries, error := os.read_all_directory_by_path(fmt.tprintf("%s/%s", root, dir), context.temp_allocator)
    if error != nil { return }
    has_source: bool
    for entry in entries {
        if entry.type == .Directory {
            if entry.name != ".git" { slimPackagesIn(root, fmt.tprintf("%s/%s", dir, entry.name), found) }
        } else if strings.has_suffix(entry.name, ".odin") { has_source = true }
    }
    if has_source { append(found, dir) }
}

slimInside :: proc(path, folder: string) -> bool {
    return path == folder || strings.has_prefix(path, fmt.tprintf("%s/", folder))
}

slimUnderAny :: proc(path: string, folders: []string) -> bool {
    for folder in folders { if slimInside(path, folder) { return true } }
    return false
}

// What a task that changes `named` needs checked out. `root` is the main checkout (its files are read, not the worktree's: that has none yet).
slimPlan :: proc(root: string, named: []string) -> SlimPlan {
    plan: SlimPlan
    plan.named.allocator = context.temp_allocator
    plan.files.allocator = context.temp_allocator
    for dir in named { append(&plan.named, dir) }

    seen: map[string]bool
    seen.allocator = context.temp_allocator
    queue: [dynamic]string
    queue.allocator = context.temp_allocator
    // the tools that every worktree has import packages too (tool/test builds against what it tests)
    for dir in SLIM_ALWAYS { slimPackagesIn(root, dir, &queue) }
    for dir in named { slimPackagesIn(root, dir, &queue) }
    for dir in queue { seen[dir] = true }
    for head: int; head < len(queue); head += 1 {
        for imported in slimPackageImports(root, queue[head]) {
            if imported in seen || slimInside(imported, "karl2d") { continue }
            seen[imported] = true
            append(&queue, imported)
            if !slimUnderAny(imported, named) && !slimUnderAny(imported, SLIM_ALWAYS) { append(&plan.files, imported) }
        }
    }
    slice.sort(plan.files[:])
    return plan
}

// The lines of the sparse checkout (without cone mode, the last match wins): the files of the root, then what the plan checks out
slimPatterns :: proc(plan: SlimPlan) -> string {
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    strings.write_string(&builder, "/*\n!/*/\n")
    for dir in SLIM_ALWAYS { fmt.sbprintfln(&builder, "/%s/", dir) }
    // the Karl2D submodule is a folder that git keeps as it is in every worktree (SUBMODULES links it): left out it would be a link at a skipped path
    for dir in SUBMODULES { fmt.sbprintfln(&builder, "/%s/", dir) }
    for dir in plan.named { fmt.sbprintfln(&builder, "/%s/", dir) }
    for dir in plan.files { fmt.sbprintfln(&builder, "/%s/*\n!/%s/*/", dir, dir) }
    // the files of the library a folder belongs to (README.md, AGENTS.md: the rules of the library in work), not its other folders
    own: map[string]bool
    own.allocator = context.temp_allocator
    for list in ([2][dynamic]string{plan.named, plan.files}) {
        for dir in list {
            if !strings.contains_rune(dir, '/') { continue }
            top: string = dir[:strings.index_byte(dir, '/')]
            if top in own || slimUnderAny(top, SLIM_ALWAYS) || slice.contains(plan.files[:], top) { continue }
            own[top] = true
            fmt.sbprintfln(&builder, "/%s/*\n!/%s/*/", top, top)
        }
    }
    // the editor settings of every library that is here: tool/test checks that a library has them (last: a later line wins over `!/D/*/`)
    seen: map[string]bool
    seen.allocator = context.temp_allocator
    for list in ([2][dynamic]string{plan.named, plan.files}) {
        for dir in list {
            top: string = dir[:strings.index_byte(dir, '/')] if strings.contains_rune(dir, '/') else dir
            if top in seen { continue }
            seen[top] = true
            fmt.sbprintfln(&builder, "/%s/.vscode/", top)
        }
    }
    return strings.to_string(builder)
}

// SHARED entries (built libraries, fetched data) that belong to a folder that is here; the entries of folders that are not here are not linked
slimSharedWanted :: proc(entry: string, plan: SlimPlan) -> bool {
    if slimInside(entry, "karl2d") { return true }
    return slimUnderAny(entry, plan.named[:]) || slimUnderAny(entry, plan.files[:]) || slimUnderAny(entry, SLIM_ALWAYS)
}

slimStateWrite :: proc(worktree: string, plan: SlimPlan) {
    _, git_dir := git(worktree, "rev-parse", "--absolute-git-dir")
    builder: strings.Builder
    strings.builder_init(&builder, context.temp_allocator)
    for dir in plan.named { fmt.sbprintfln(&builder, "named %s", dir) }
    if error := os.write_entire_file(fmt.tprintf("%s/%s", strings.trim_space(git_dir), SLIM_STATE), transmute([]byte)strings.to_string(builder)); error != nil {
        fmt.eprintfln("cannot write the state of the slim worktree: %v", error)
    }
}

// The named folders of a worktree (none when it is not a slim one)
slimStateRead :: proc(worktree: string) -> (named: [dynamic]string) {
    named.allocator = context.temp_allocator
    code, git_dir := git(worktree, "rev-parse", "--absolute-git-dir")
    if code != 0 { return }
    data, error := os.read_entire_file(fmt.tprintf("%s/%s", strings.trim_space(git_dir), SLIM_STATE), context.temp_allocator)
    if error != nil { return }
    rest: string = string(data)
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "named ") { append(&named, line[len("named "):]) }
    }
    return
}

// Makes the worktree what the plan says. `branch` is given for a worktree made without a checkout (its files come now), "" for one that has files.
slimApply :: proc(worktree: string, plan: SlimPlan, branch: string = "") -> bool {
    if code, out := git(worktree, "sparse-checkout", "init", "--no-cone"); code != 0 {
        fmt.eprintfln("git sparse-checkout init failed: %s", out)
        return false
    }
    _, file := git(worktree, "rev-parse", "--path-format=absolute", "--git-path", "info/sparse-checkout")
    if error := os.write_entire_file(strings.trim_space(file), transmute([]byte)slimPatterns(plan)); error != nil {
        fmt.eprintfln("cannot write the sparse checkout patterns: %v", error)
        return false
    }
    code: int
    out: string
    if branch != "" { code, out = git(worktree, "checkout", "-q", branch) } else { code, out = git(worktree, "sparse-checkout", "reapply") }
    if code != 0 {
        fmt.eprintfln("the sparse checkout failed: %s", out)
        return false
    }
    return true
}

// A worktree made with `--no-checkout`: the sparse checkout of the plan, the state, and the shared entries (built libraries, fetched data) of the folders that are here
worktreeSlimMake :: proc(main_checkout, path, branch: string, named: []string) -> bool {
    plan: SlimPlan = slimPlan(main_checkout, named)
    fmt.printfln("checked out whole: %s", strings.join(plan.named[:], ", ", context.temp_allocator))
    fmt.printfln("checked out with their own files only: %s", strings.join(plan.files[:], ", ", context.temp_allocator) if len(plan.files) > 0 else "(nothing)")
    if !slimApply(path, plan, branch) { return false }
    slimStateWrite(path, plan)
    for entry in SHARED {
        if !slimSharedWanted(entry, plan) { continue }
        source: string = fmt.tprintf("%s/%s", main_checkout, entry)
        target: string = fmt.tprintf("%s/%s", path, entry)
        if !os.exists(source) || os.exists(target) { continue }
        if code, _ := git(main_checkout, "check-ignore", "--quiet", entry); code != 0 { continue }
        if problem: string = linkMake(source, target); problem == "" { fmt.printfln("linked %s", entry) }
    }
    return true
}

// `edit <folder>`: the task grows, the folder is checked out whole, and what it imports with it
worktreeEdit :: proc(folder: string) -> int {
    path: string = gitOrFail(".", "rev-parse", "--show-toplevel")
    main_checkout: string = mainCheckout()
    named := slimStateRead(path)
    if len(named) == 0 {
        fmt.eprintln("this is not a slim worktree: it has every folder already")
        return 1
    }
    wanted: string = strings.trim_right(folder, "/\\")
    wanted, _ = strings.replace_all(wanted, "\\", "/", context.temp_allocator)
    if !os.is_dir(fmt.tprintf("%s/%s", main_checkout, wanted)) {
        fmt.eprintfln("%s is no folder of the repository", wanted)
        return 1
    }
    if slimUnderAny(wanted, named[:]) {
        fmt.printfln("%s is checked out already", wanted)
        return 0
    }
    append(&named, wanted)
    plan: SlimPlan = slimPlan(main_checkout, named[:])
    if !slimApply(path, plan) { return 1 }
    slimStateWrite(path, plan)
    localFilesCopy(main_checkout, path)
    fmt.printfln("%s is checked out; with it: %s", wanted, strings.join(plan.files[:], ", ", context.temp_allocator))
    return 0
}

@(test)
test_a_relative_path_is_resolved_from_a_folder :: proc(t: ^testing.T) {
    path, ok := slimResolve("immediate_ui/widgets/graph", "../..")
    testing.expect(t, ok && path == "immediate_ui")
    path, ok = slimResolve("a/b", "../../c")
    testing.expect(t, ok && path == "c")
    path, ok = slimResolve("a", "../..")
    testing.expect(t, !ok)
    path, ok = slimResolve("", "x/./y")
    testing.expect(t, ok && path == "x/y")
}

@(test)
test_imports_are_read_without_the_collections :: proc(t: ^testing.T) {
    text :: "package x\nimport \"core:fmt\"\nimport ui \"../..\"\nimport th \"../../harness\"\nimport \"vendor:raylib\"\nimport sub \"tools\"\n// import \"../comment\"\n\tcommand := {\"odin\", \"build\", #directory + \"../demo\", \"-out:x\"}\n"
    found: [dynamic]string
    found.allocator = context.temp_allocator
    slimImportsOf(text, "immediate_ui/widgets/graph", &found)
    testing.expect_value(t, len(found), 4)
    testing.expect(t, slice.contains(found[:], "immediate_ui"))
    testing.expect(t, slice.contains(found[:], "immediate_ui/harness"))
    testing.expect(t, slice.contains(found[:], "immediate_ui/widgets/graph/tools"))
    testing.expect(t, slice.contains(found[:], "immediate_ui/widgets/demo"))
}

@(test)
test_an_imported_package_keeps_only_its_own_files :: proc(t: ^testing.T) {
    plan: SlimPlan
    plan.named.allocator = context.temp_allocator
    plan.files.allocator = context.temp_allocator
    append(&plan.named, "immediate_ui/widgets/graph")
    append(&plan.files, "immediate_ui")
    patterns: string = slimPatterns(plan)
    testing.expect(t, strings.has_prefix(patterns, "/*\n!/*/\n/tool/\n/karl2d/\n"))
    testing.expect(t, strings.contains(patterns, "/immediate_ui/widgets/graph/\n"))
    testing.expect(t, strings.contains(patterns, "/immediate_ui/*\n!/immediate_ui/*/\n"))
    // a nested named folder brings the files of its library, once
    testing.expect_value(t, strings.count(patterns, "/immediate_ui/*\n"), 1)
    append(&plan.named, "spatial/bsp2d")
    testing.expect(t, strings.contains(slimPatterns(plan), "/spatial/*\n!/spatial/*/\n"))
}

@(test)
test_a_shared_entry_is_linked_only_for_a_folder_that_is_here :: proc(t: ^testing.T) {
    plan: SlimPlan
    plan.named.allocator = context.temp_allocator
    plan.files.allocator = context.temp_allocator
    append(&plan.named, "box3d_physics")
    testing.expect(t, slimSharedWanted("box3d_physics/box3d/lib", plan))
    testing.expect(t, !slimSharedWanted("meshoptimizer/lib", plan))
    testing.expect(t, slimSharedWanted("karl2d", plan))
}

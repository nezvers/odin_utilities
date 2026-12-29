// A working copy of its own for every agent (a git worktree on a branch `agent/<name>`), so that agents that work at the same time never meet in one
// checkout: no staged files of another, no pictures written by another's run, no lock of the index. The work goes to main through a pull request.
//
//     odin run tool/worktree -- new <name>       a worktree beside the checkout, `<checkout>.worktrees/<name>`, on a new branch agent/<name> from origin/main,
//                                                with the setup that git does not keep linked from the main checkout (see SHARED)
//     odin run tool/worktree -- sync             in a worktree: fetch, then rebase its branch on origin/main
//     odin run tool/worktree -- list             every worktree: branch, commits ahead and behind origin/main, uncommitted changes
//     odin run tool/worktree -- remove <name>    takes the links away, removes the worktree and its branch; refuses while there is uncommitted work or
//                                                commits that origin/main does not have (`--force` removes it anyway); then brings the main checkout up
//                                                to date (`git fetch origin`, `git pull --ff-only origin main`) when it is on main and clean, else says why not
//
// The flow (root AGENTS.md): new, work and commit there, sync, tool/test, push the branch, `gh pr create`, `gh pr merge N --merge`, remove.
package worktree

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"

BRANCH_PREFIX :: "agent/"
NAME_MAX :: 40

// What a fresh clone lacks and a worktree needs for its builds and tests: checkouts, built native libraries, fetched data (made by tool/setup,
// tool/build_lib and tool/fetch of the libraries). A worktree links them from the main checkout instead of making them again; a path is linked only
// when the main checkout has it and git ignores it there (never a folder git keeps). A build in a worktree writes into the shared folder: the same
// files as from the main checkout.
SHARED :: []string{
    "karl2d",
    "box3d_physics/box3d/lib",
    "box3d_physics/box3d/source",
    "meshoptimizer/lib",
    "meshoptimizer/source",
    "assets/gaussian_splats/khr_lego",
    "assets/gaussian_splats/khr_minimal",
    "assets/gltf/folliage",            // the tree model of spatial/impostor (without it the demo draws its procedural tree)
    "godot_extension/godot_api",
    "openfx/testdata/images",
    "openfx/testdata/video",
}

// A git submodule that the main checkout has populated (usually a link to a checkout kept elsewhere: one copy for every worktree). git keeps the
// folder as an empty one in a worktree: the link replaces it. `ignore = all` in .gitmodules keeps the pinned commit from showing as uncommitted work.
SUBMODULES :: []string{
    "karl2d",
}

// The git folder of a submodule (`.git/modules/<name>`) is shared by every worktree, and its `core.worktree` says where its files are. A
// `git submodule update --init` in a worktree whose submodule is our link to the main checkout's copy points it at that worktree
// (reproduced with git 2.54); once the worktree is gone, every git command that reaches the submodule fails ("cannot chdir to
// ../../../../odin_utilities.worktrees/<name>/karl2d"), in the main checkout too. `new`, `sync` and `remove` put it back.
submoduleWorktreeWanted :: proc(entry: string) -> string {
    return fmt.tprintf("../../../%s", entry)
}

// Whether `value` (core.worktree of the submodule's git folder, "" when not set) points anywhere but the main checkout's copy
submoduleWorktreeWrong :: proc(value: string, entry: string) -> bool {
    trimmed: string = strings.trim_right(strings.trim_space(value), "/\\")
    return trimmed != "" && trimmed != submoduleWorktreeWanted(entry)
}

submoduleWorktreeRepair :: proc(main_checkout: string) {
    for entry in SUBMODULES {
        config: string = fmt.tprintf("%s/.git/modules/%s/config", main_checkout, entry)
        if !os.exists(config) { continue }
        _, value := git(main_checkout, "config", "-f", config, "core.worktree")
        if !submoduleWorktreeWrong(value, entry) { continue }
        if code, out := git(main_checkout, "config", "-f", config, "core.worktree", submoduleWorktreeWanted(entry)); code != 0 {
            fmt.eprintfln("%s: core.worktree of its git folder points at %s and could not be set back: %s", entry, value, out)
            continue
        }
        fmt.printfln("repaired %s: its git folder pointed at %s (a git submodule command in a worktree does that), now at the main checkout's copy", entry, value)
    }
}

main :: proc() {
    if len(os.args) < 2 { usage() }
    rest: []string = os.args[2:]
    switch os.args[1] {
    case "new":
        if len(rest) != 1 { usage() }
        os.exit(worktreeNew(rest[0]))
    case "sync":
        if len(rest) != 0 { usage() }
        os.exit(worktreeSync())
    case "list":
        if len(rest) != 0 { usage() }
        os.exit(worktreeList())
    case "remove":
        force: bool = len(rest) == 2 && rest[1] == "--force"
        if len(rest) != 1 && !force { usage() }
        os.exit(worktreeRemove(rest[0], force))
    case:
        usage()
    }
}

usage :: proc() -> ! {
    fmt.eprintln("usage: odin run tool/worktree -- new <name> | sync | list | remove <name> [--force]")
    os.exit(2)
}

// Letters, digits, - and _: a branch name, a folder name and part of a member name at once.
nameValid :: proc(name: string) -> bool {
    if name == "" || len(name) > NAME_MAX { return false }
    for c in name {
        switch c {
        case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_':
        case: return false
        }
    }
    return true
}

// The folder of the worktrees of a checkout: beside it, never inside (a tool that walks the checkout must not find a second copy of every package).
worktreeFolder :: proc(main_checkout: string) -> string {
    return fmt.tprintf("%s.worktrees", strings.trim_right(main_checkout, "/\\"))
}

// Runs git, returns its exit code and its output (temp memory).
git :: proc(directory: string, arguments: ..string) -> (code: int, out: string) {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "git")
    append(&command, ..arguments)
    state, stdout, stderr, error := os.process_exec({command = command[:], working_dir = directory}, context.temp_allocator)
    if error != nil { return -1, fmt.tprintf("cannot start git: %v", error) }
    // exit_code, never success: on Windows success is always true
    return state.exit_code, strings.trim_space(fmt.tprintf("%s%s", string(stdout), string(stderr)))
}

gitOrFail :: proc(directory: string, arguments: ..string) -> string {
    code, out := git(directory, ..arguments)
    if code != 0 {
        fmt.eprintfln("git %s failed:\n%s", strings.join(arguments, " ", context.temp_allocator), out)
        os.exit(1)
    }
    return out
}

// The main checkout: the folder of the git folder that all worktrees share.
mainCheckout :: proc() -> string {
    common: string = gitOrFail(".", "rev-parse", "--path-format=absolute", "--git-common-dir")
    common = strings.trim_right(common, "/\\")
    if !strings.has_suffix(common, ".git") {
        fmt.eprintfln("%s is not the .git folder of a checkout", common)
        os.exit(1)
    }
    return strings.trim_right(common[:len(common) - len(".git")], "/\\")
}

worktreeNew :: proc(name: string) -> int {
    if !nameValid(name) {
        fmt.eprintfln("a name is letters, digits, - and _ (%d at most)", NAME_MAX)
        return 2
    }
    main_checkout: string = mainCheckout()
    submoduleWorktreeRepair(main_checkout)
    folder: string = worktreeFolder(main_checkout)
    path: string = fmt.tprintf("%s/%s", folder, name)
    if os.exists(path) {
        fmt.eprintfln("%s exists already", path)
        return 1
    }
    gitOrFail(main_checkout, "fetch", "--quiet", "origin")
    gitOrFail(main_checkout, "worktree", "add", "--quiet", path, "-b", fmt.tprintf("%s%s", BRANCH_PREFIX, name), "origin/main")
    for entry in SHARED {
        source: string = fmt.tprintf("%s/%s", main_checkout, entry)
        target: string = fmt.tprintf("%s/%s", path, entry)
        if !os.exists(source) || os.exists(target) { continue }
        if code, _ := git(main_checkout, "check-ignore", "--quiet", entry); code != 0 {
            fmt.eprintfln("not linked: git does not ignore %s", entry)
            continue
        }
        if problem: string = linkMake(source, target); problem != "" {
            fmt.eprintfln("not linked: %s (%s)", entry, problem)
            continue
        }
        fmt.printfln("linked %s", entry)
    }
    for entry in SUBMODULES {
        source: string = fmt.tprintf("%s/%s", main_checkout, entry)
        target: string = fmt.tprintf("%s/%s", path, entry)
        if !os.exists(fmt.tprintf("%s/.git", source)) { continue }
        gitdirMakeAbsolute(source)
        if os.exists(target) && os.remove(target) != nil {
            fmt.eprintfln("not linked: %s is not an empty folder", entry)
            continue
        }
        if problem: string = linkMake(source, target); problem != "" {
            fmt.eprintfln("not linked: %s (%s)", entry, problem)
            continue
        }
        fmt.printfln("linked %s", entry)
    }
    fmt.printfln("%s on branch %s%s from origin/main\nwork and commit there; then: odin run tool/worktree -- sync, the tests, git push -u origin %s%s, gh pr create, gh pr merge N --merge, odin run tool/worktree -- remove %s",
        path, BRANCH_PREFIX, name, BRANCH_PREFIX, name, name)
    return 0
}

// A submodule checkout keeps a `.git` file with a path relative to itself ("gitdir: ../.git/modules/karl2d"). Reached through a link from a worktree
// that path leads to the worktree's own `.git` (a file), and every `git add -A` there fails with "not a git repository: karl2d/../.git/modules/karl2d".
// An absolute path is found from anywhere; git leaves the file alone when the submodule is updated.
gitdirAbsolute :: proc(content: string, source: string, allocator := context.temp_allocator) -> string {
    prefix :: "gitdir:"
    line: string = strings.trim_space(content)
    if !strings.has_prefix(line, prefix) { return "" }
    target: string = strings.trim_space(line[len(prefix):])
    if target == "" || strings.has_prefix(target, "/") || (len(target) > 1 && target[1] == ':') { return "" }
    folder: string = source
    for strings.has_prefix(target, "../") {
        target = target[3:]
        cut: int = strings.last_index_byte(folder, '/')
        if cut <= 0 { return "" }
        folder = folder[:cut]
    }
    return fmt.aprintf("gitdir: %s/%s\n", folder, target, allocator = allocator)
}

gitdirMakeAbsolute :: proc(source: string) {
    path: string = fmt.tprintf("%s/.git", source)
    data, error := os.read_entire_file(path, context.temp_allocator)
    if error != nil { return }
    changed: string = gitdirAbsolute(string(data), strings.trim_right(source, "/"))
    if changed == "" { return }
    // not os.write_entire_file: it creates the file anew, which Windows refuses for the hidden `.git` file; opening the existing one and truncating works
    file, open_error := os.open(path, {.Write, .Trunc})
    if open_error != nil { fmt.eprintfln("cannot rewrite %s: %v", path, open_error); return }
    defer os.close(file)
    if _, write_error := os.write_string(file, changed); write_error != nil { fmt.eprintfln("cannot rewrite %s: %v", path, write_error) }
}

// A folder link: a junction on Windows (a symbolic link needs rights a normal user may not have), a symbolic link elsewhere. "" when it was made.
linkMake :: proc(source, target: string) -> string {
    parent: string = target[:max(strings.last_index_any(target, "/\\"), 0)]
    if parent != "" && !os.exists(parent) && os.make_directory_all(parent) != nil { return "cannot make its folder" }
    when ODIN_OS == .Windows {
        windows_source, _ := strings.replace_all(source, "/", "\\", context.temp_allocator)
        windows_target, _ := strings.replace_all(target, "/", "\\", context.temp_allocator)
        state, _, stderr, error := os.process_exec({command = {"cmd", "/c", "mklink", "/J", windows_target, windows_source}}, context.temp_allocator)
        if error != nil || state.exit_code != 0 { return strings.trim_space(string(stderr)) }
        return ""
    } else {
        if error: os.Error = os.symlink(source, target); error != nil { return fmt.tprintf("%v", error) }
        return ""
    }
}

worktreeSync :: proc() -> int {
    submoduleWorktreeRepair(mainCheckout())
    gitOrFail(".", "fetch", "--quiet", "origin")
    code, out := git(".", "rebase", "origin/main")
    fmt.println(out)
    if code != 0 { fmt.eprintln("the rebase stopped: resolve, `git rebase --continue` (or `git rebase --abort`)") }
    return code
}

Worktree :: struct {
    path, branch: string,
}

// The blocks of `git worktree list --porcelain`: `worktree <path>`, `branch refs/heads/<name>` (none when detached).
worktreesParse :: proc(text: string, allocator := context.temp_allocator) -> (list: [dynamic]Worktree) {
    list.allocator = allocator
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "worktree ") {
            append(&list, Worktree{path = line[len("worktree "):]})
        } else if strings.has_prefix(line, "branch ") && len(list) > 0 {
            list[len(list) - 1].branch = strings.trim_prefix(line[len("branch "):], "refs/heads/")
        }
    }
    return
}

worktreeList :: proc() -> int {
    main_checkout: string = mainCheckout()
    for tree in worktreesParse(gitOrFail(main_checkout, "worktree", "list", "--porcelain")) {
        counts: string = gitOrFail(tree.path, "rev-list", "--left-right", "--count", "origin/main...HEAD")
        fields: []string = strings.fields(counts, context.temp_allocator)
        behind, ahead: int
        if len(fields) == 2 {
            behind, _ = strconv.parse_int(fields[0])
            ahead, _ = strconv.parse_int(fields[1])
        }
        status: string = gitOrFail(tree.path, "status", "--porcelain")
        changed: int = strings.count(status, "\n") + 1 if status != "" else 0
        fmt.printfln("%s  %s  ahead %d, behind %d%s", tree.path, tree.branch if tree.branch != "" else "(no branch)", ahead, behind,
            fmt.tprintf(", %d uncommitted", changed) if changed > 0 else "")
    }
    return 0
}

worktreeRemove :: proc(name: string, force: bool) -> int {
    if !nameValid(name) { usage() }
    main_checkout: string = mainCheckout()
    submoduleWorktreeRepair(main_checkout)
    path: string = fmt.tprintf("%s/%s", worktreeFolder(main_checkout), name)
    branch: string = fmt.tprintf("%s%s", BRANCH_PREFIX, name)
    if !os.exists(path) {
        fmt.eprintfln("no worktree %s", path)
        return 1
    }
    if !force {
        if status: string = gitOrFail(path, "status", "--porcelain"); status != "" {
            fmt.eprintfln("%s has uncommitted work:\n%s", path, status)
            return 1
        }
        gitOrFail(main_checkout, "fetch", "--quiet", "origin")
        if extra: string = gitOrFail(path, "log", "--oneline", "origin/main..HEAD"); extra != "" {
            fmt.eprintfln("%s has commits that origin/main does not (merge its pull request first, or --force):\n%s", branch, extra)
            return 1
        }
    }
    // the links go first: what git removes must never be reached through them
    for entry in slice.concatenate([][]string{SHARED, SUBMODULES}, context.temp_allocator) {
        target: string = fmt.tprintf("%s/%s", path, entry)
        if linkIs(target) {
            if error: os.Error = os.remove(target); error != nil {
                fmt.eprintfln("cannot take the link %s away (%v): nothing removed", target, error)
                return 1
            }
            // git expects the empty folder of a submodule that was never initialised: without it the worktree counts as modified and cannot be removed
            if slice.contains(SUBMODULES, entry) { os.make_directory(target) }
        }
    }
    arguments: []string = {"worktree", "remove", "--force", path} if force else {"worktree", "remove", path}
    if code, out := git(main_checkout, ..arguments); code != 0 {
        // Windows refuses to delete a folder that a shell still stands in: git removed what was in it, the empty folder stays
        if _, listed := git(main_checkout, "worktree", "list", "--porcelain"); strings.contains(listed, path) {
            fmt.eprintln(out)
            return 1
        }
        if os.remove(path) != nil { fmt.eprintfln("%s stays as an empty folder (a program still has it as its working folder): remove it later", path) }
    }
    if code, out := git(main_checkout, "branch", "-D" if force else "-d", branch); code != 0 { fmt.eprintln(out) }
    fmt.printfln("removed %s and %s", path, branch)
    mainCheckoutUpdate(main_checkout)
    return 0
}

// Why the main checkout is left as it is ("" : it can be fast forwarded): it is the person's checkout, so only a clean one on main is touched
mainSkipReason :: proc(branch: string, status: string) -> string {
    if branch != "main" { return fmt.tprintf("it is on %s, not on main", branch) }
    if status != "" { return "it has uncommitted changes" }
    return ""
}

// The task is done: the person finds its commits in the main checkout without asking (a failure is reported and does not fail the removal)
mainCheckoutUpdate :: proc(main_checkout: string) {
    code, branch := git(main_checkout, "rev-parse", "--abbrev-ref", "HEAD")
    if code != 0 { fmt.eprintfln("main checkout not updated: %s", branch); return }
    _, status := git(main_checkout, "status", "--porcelain")
    if reason: string = mainSkipReason(strings.trim_space(branch), strings.trim_space(status)); reason != "" {
        fmt.printfln("main checkout left as it is: %s", reason)
        return
    }
    if fetch_code, out := git(main_checkout, "fetch", "--quiet", "origin"); fetch_code != 0 { fmt.eprintfln("main checkout not updated (fetch): %s", out); return }
    if pull_code, out := git(main_checkout, "pull", "--ff-only", "origin", "main"); pull_code != 0 {
        fmt.eprintfln("main checkout not updated (pull --ff-only origin main): %s", out)
        return
    }
    _, head := git(main_checkout, "log", "--oneline", "-1")
    fmt.printfln("main checkout is at %s", strings.trim_space(head))
}

linkIs :: proc(path: string) -> bool {
    info, error := os.lstat(path, context.temp_allocator)
    return error == nil && info.type == .Symlink
}

@(test)
test_main_checkout_is_updated_only_when_it_is_main_and_clean :: proc(t: ^testing.T) {
    testing.expect_value(t, mainSkipReason("main", ""), "")
    testing.expect(t, mainSkipReason("feature", "") != "")
    testing.expect(t, mainSkipReason("main", " M a.odin") != "")
}

@(test)
test_a_relative_gitdir_becomes_absolute :: proc(t: ^testing.T) {
    testing.expect_value(t, gitdirAbsolute("gitdir: ../.git/modules/karl2d\n", "/a/main/karl2d"), "gitdir: /a/main/.git/modules/karl2d\n")
    testing.expect_value(t, gitdirAbsolute("gitdir: /x/.git/modules/k\n", "/a/main/karl2d"), "")
    testing.expect_value(t, gitdirAbsolute("gitdir: C:/x/.git\n", "/a/main/karl2d"), "")
    testing.expect_value(t, gitdirAbsolute("not a gitdir file", "/a/main/karl2d"), "")
}

@(test)
test_a_submodule_git_folder_points_at_the_main_checkout :: proc(t: ^testing.T) {
    testing.expect(t, !submoduleWorktreeWrong("../../../karl2d", "karl2d"))
    testing.expect(t, !submoduleWorktreeWrong("../../../karl2d/\n", "karl2d"))
    testing.expect(t, !submoduleWorktreeWrong("", "karl2d"))
    testing.expect(t, submoduleWorktreeWrong("../../../../odin_utilities.worktrees/phone-demo/karl2d", "karl2d"))
}

@(test)
test_names_and_places :: proc(t: ^testing.T) {
    testing.expect(t, nameValid("box3d-ao_2") && !nameValid("") && !nameValid("a b") && !nameValid("../x") && !nameValid("a/b"))
    testing.expect(t, !nameValid(strings.repeat("x", NAME_MAX + 1, context.temp_allocator)))
    testing.expect_value(t, worktreeFolder("/home/me/odin_utilities/"), "/home/me/odin_utilities.worktrees")
    for entry in slice.concatenate([][]string{SHARED, SUBMODULES}, context.temp_allocator) {
        testing.expect(t, entry != "" && !strings.contains(entry, "..") && !strings.has_prefix(entry, "/") && !strings.contains(entry, "\\"), entry)
    }
}

@(test)
test_the_worktree_list_is_read :: proc(t: ^testing.T) {
    list := worktreesParse("worktree /a/main\nHEAD 1234\nbranch refs/heads/main\n\nworktree /a/main.worktrees/x\nHEAD 5678\nbranch refs/heads/agent/x\n\nworktree /a/old\nHEAD 9abc\ndetached\n")
    testing.expect_value(t, len(list), 3)
    testing.expect_value(t, list[0].branch, "main")
    testing.expect_value(t, list[1].path, "/a/main.worktrees/x")
    testing.expect_value(t, list[1].branch, "agent/x")
    testing.expect_value(t, list[2].branch, "")
}

// A working copy of its own for every agent (a git worktree on a branch `agent/<name>`), so that agents that work at the same time never meet in one
// checkout: no staged files of another, no pictures written by another's run, no lock of the index. The work goes to main through a pull request.
//
//     odin run tool/worktree -- new <name>       a worktree beside the checkout, `<checkout>.worktrees/<name>`, on a new branch agent/<name> from origin/main,
//                                                with the setup that git does not keep linked from the main checkout (see SHARED)
//                                                and the local settings of this machine copied (LOCAL_FILES: the display of the test windows);
//                                                the SpacetimeDB server with its modules and the fetched captures and models come file by file (HANDED_FOLDERS)
//     odin run tool/worktree -- new <name> <folder>...   a slim worktree: the folders of the task whole, what they import with its own files only
//                                                (slim.odin: why not links), the rest of the repository not checked out
//     odin run tool/worktree -- edit <folder>    in a slim worktree: the folder (and what it imports) is added to the checkout
//     odin run tool/worktree -- sync             in a worktree: fetch, then rebase its branch on origin/main
//     odin run tool/worktree -- list             every worktree: branch, commits ahead and behind origin/main, uncommitted changes; and how many
//                                                agent/ branches on the remote have no worktree here
//     odin run tool/worktree -- remove <name>    takes the links away, removes the worktree and its branch; refuses while there is uncommitted work or
//                                                commits that origin/main does not have (`--force` removes it anyway); deletes the branch on the remote
//                                                too when it is merged (see branchVerdict); then brings the main checkout up to date (`git fetch origin`,
//                                                `git pull --ff-only origin main`) when it is on main and clean, else says why not
//     odin run tool/worktree -- prune [--dry-run] [--force]
//                                                deletes every agent/ branch on the remote that is merged (no commit main lacks, or its pull
//                                                request merged) and names the ones it keeps (open pull request, a worktree here, unmerged) with their age;
//                                                then sweeps what is left here (see `sweepLocal`): git's records of worktrees whose folder is gone, folders
//                                                in `<checkout>.worktrees` that are no worktree, and merged local agent/ branches without a worktree
//                                                (a leftover folder with files in it needs `--force`)
//
// The flow (root AGENTS.md): new, work and commit there, sync, tool/test, push the branch, `gh pr create`, `gh pr merge N --merge`, remove.
// A branch left on the remote after its pull request merged is noise for every agent and person who lists branches: `remove` and `prune` take
// it away (the repository setting "Automatically delete head branches" does it at the merge already; these cover a repository without it).
// The same goes for what stays on this disk: an agent that removes its worktree with `git worktree remove`, or whose shell stood in the folder, leaves
// an empty folder, a half deleted copy and a merged local branch behind. `new`, `remove` and `prune` sweep the safe part of it (`sweepLocal`).
package worktree

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

BRANCH_PREFIX :: "agent/"
NAME_MAX :: 40

// Small files of this machine that git ignores and a tool in the worktree reads: copied, so that a change there stays there. Without the test settings the window tools
// do not know the display of the test windows. An entry whose folder a slim worktree left out is not copied; `edit` copies it when the folder comes.
LOCAL_FILES :: []string{"demo_kit/test_settings.txt"}

// Folders whose files (only those directly in them that git ignores) a worktree gets one by one, since a link of the whole folder would share too much: a worktree that builds a game module
// again would change it under the tests of every other one, and the asset folders also hold files of the repository. Without them the tests that need them are skipped, which
// hid a broken test of the arena server (2027-01-01). A small file is copied; a big one (the captures: 1.3 GB) becomes a hard link, which takes no space and
// survives on either side when the other deletes it. Nothing writes into such a file in place: a new version replaces it. A program is always copied: Windows deletes no name of a
// file that runs under another one, so a server running elsewhere would keep the worktree from being removed (tried).
HANDED_FOLDERS :: []string{
    "spacetimedb/bin",
    "assets/gaussian_splats",
    "assets/gltf",
}
HARD_LINK_FROM :: 1024 * 1024       // bytes

// The submodules a slim worktree links: Karl2D is what every window program needs
SLIM_SUBMODULE_WANTED :: []string{"karl2d"}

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
        if len(rest) < 1 { usage() }
        os.exit(worktreeNew(rest[0], rest[1:]))
    case "edit":
        if len(rest) != 1 { usage() }
        os.exit(worktreeEdit(rest[0]))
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
    case "prune":
        dry_run, force: bool
        for argument in rest {
            switch argument {
            case "--dry-run": dry_run = true
            case "--force": force = true
            case: usage()
            }
        }
        os.exit(worktreePrune(dry_run, force))
    case:
        usage()
    }
}

usage :: proc() -> ! {
    fmt.eprintln("usage: odin run tool/worktree -- new <name> [<folder>...] | edit <folder> | sync | list | remove <name> [--force] | prune [--dry-run] [--force]")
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
    return programRun(directory, "git", ..arguments)
}

// Runs a program, returns its exit code and its output, stdout before stderr (temp memory).
programRun :: proc(directory: string, program: string, arguments: ..string) -> (code: int, out: string) {
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, program)
    append(&command, ..arguments)
    state, stdout, stderr, error := os.process_exec({command = command[:], working_dir = directory}, context.temp_allocator)
    if error != nil { return -1, fmt.tprintf("cannot start %s: %v", program, error) }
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

worktreeNew :: proc(name: string, folders: []string) -> int {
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
    sweepLocal(main_checkout, false, false, nil, false)
    gitOrFail(main_checkout, "fetch", "--quiet", "origin")
    slim: bool = len(folders) > 0
    cleaned: [dynamic]string
    cleaned.allocator = context.temp_allocator
    for named_folder in folders {
        unix, _ := strings.replace_all(strings.trim_right(named_folder, "/\\"), "\\", "/", context.temp_allocator)
        if !os.is_dir(fmt.tprintf("%s/%s", main_checkout, unix)) {
            fmt.eprintfln("%s is no folder of the repository", unix)
            return 2
        }
        append(&cleaned, unix)
    }
    branch: string = fmt.tprintf("%s%s", BRANCH_PREFIX, name)
    if slim {
        gitOrFail(main_checkout, "worktree", "add", "--quiet", "--no-checkout", path, "-b", branch, "origin/main")
        if !worktreeSlimMake(main_checkout, path, branch, cleaned[:]) { return 1 }
    } else {
        gitOrFail(main_checkout, "worktree", "add", "--quiet", path, "-b", branch, "origin/main")
    }
    for entry in SHARED {
        if slim { break }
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
        if slim && !slimUnderAny(entry, SLIM_SUBMODULE_WANTED) { continue }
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
    localFilesCopy(main_checkout, path)
    handedFoldersFill(main_checkout, path)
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

// LOCAL_FILES of the main checkout that the worktree lacks; one that is there is its own
localFilesCopy :: proc(main_checkout, path: string) {
    for entry in LOCAL_FILES {
        source: string = fmt.tprintf("%s/%s", main_checkout, entry)
        target: string = fmt.tprintf("%s/%s", path, entry)
        if !os.exists(source) || os.exists(target) || !os.is_dir(target[:strings.last_index_byte(target, '/')]) { continue }
        data, read_error := os.read_entire_file(source, context.temp_allocator)
        if read_error == nil { read_error = os.write_entire_file(target, data) }
        if read_error != nil {
            fmt.eprintfln("not copied: %s (%v)", entry, read_error)
            continue
        }
        fmt.printfln("copied %s", entry)
    }
}

// The files of HANDED_FOLDERS that the worktree lacks; a folder whose parent a slim worktree left out is left out too
handedFoldersFill :: proc(main_checkout, path: string) {
    for entry in HANDED_FOLDERS {
        source: string = fmt.tprintf("%s/%s", main_checkout, entry)
        target: string = fmt.tprintf("%s/%s", path, entry)
        if !os.is_dir(source) || !os.is_dir(target[:strings.last_index_byte(target, '/')]) { continue }
        code, listed := git(main_checkout, "ls-files", "--others", "--ignored", "--exclude-standard", "--", entry)
        if code != 0 { continue }
        if count: int = filesHand(source, target, filesDirectlyIn(listed, entry)); count > 0 { fmt.printfln("brought %d files of %s", count, entry) }
    }
}

// Of a list of paths (one per line) the names of the files directly in `folder`
filesDirectlyIn :: proc(listed, folder: string) -> []string {
    names: [dynamic]string
    names.allocator = context.temp_allocator
    rest: string = listed
    for line in strings.split_lines_iterator(&rest) {
        if !strings.has_prefix(line, folder) || len(line) <= len(folder) + 1 || line[len(folder)] != '/' { continue }
        name: string = line[len(folder) + 1:]
        if !strings.contains(name, "/") { append(&names, name) }
    }
    return names[:]
}

// Copies or hard links the files that `target` lacks; returns how many
filesHand :: proc(source, target: string, names: []string) -> (count: int) {
    if len(names) == 0 { return 0 }
    if !os.exists(target) && os.make_directory(target) != nil {
        fmt.eprintfln("cannot make %s", target)
        return 0
    }
    for name in names {
        from: string = fmt.tprintf("%s/%s", source, name)
        to: string = fmt.tprintf("%s/%s", target, name)
        if os.exists(to) { continue }
        info, info_error := os.stat(from, context.temp_allocator)
        if info_error != nil { continue }
        // a worktree folder on another disk cannot have hard links: a copy then
        if info.size >= HARD_LINK_FROM && !strings.has_suffix(name, ".exe") && os.link(from, to) == nil {
            count += 1
            continue
        }
        if copy_error: os.Error = os.copy_file(to, from); copy_error != nil {
            fmt.eprintfln("not copied: %s (%v)", from, copy_error)
            continue
        }
        count += 1
    }
    return
}

worktreeSync :: proc() -> int {
    main_checkout: string = mainCheckout()
    submoduleWorktreeRepair(main_checkout)
    gitOrFail(".", "fetch", "--quiet", "origin")
    code, out := git(".", "rebase", "origin/main")
    fmt.println(out)
    if code != 0 { fmt.eprintln("the rebase stopped: resolve, `git rebase --continue` (or `git rebase --abort`)") }
    // a worktree made before the main checkout had them (or by an older tool) gets them here
    if path: string = gitOrFail(".", "rev-parse", "--show-toplevel"); path != main_checkout { handedFoldersFill(main_checkout, path) }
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
    // what the last fetch saw: no fetch here, list stays quick
    trees := worktreesParse(gitOrFail(main_checkout, "worktree", "list", "--porcelain"))
    elsewhere: int
    for branch in remoteBranchesParse(gitOrFail(main_checkout, "for-each-ref", REMOTE_BRANCH_FORMAT, REMOTE_AGENT_REFS)) {
        if !worktreesHaveBranch(trees[:], branch.name) { elsewhere += 1 }
    }
    if elsewhere > 0 {
        fmt.printfln("%d %s branches on origin have no worktree here (another agent's, or left behind): `odin run tool/worktree -- prune --dry-run` says which can go",
            elsewhere, BRANCH_PREFIX)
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
    remoteBranchRemove(main_checkout, branch)
    sweepLocal(main_checkout, false, false, nil, false)
    mainCheckoutUpdate(main_checkout)
    return 0
}

REMOTE_AGENT_REFS :: "refs/remotes/origin/" + BRANCH_PREFIX
REMOTE_BRANCH_FORMAT :: "--format=%(refname:strip=3) %(committerdate:unix)"
// gh lists the newest first: more than the pull requests a branch could still have open, so an older one only misses a branch that is far behind
PULL_REQUEST_LIMIT :: "1000"

RemoteBranch :: struct {
    name: string, // agent/<name>
    unix: i64,    // time of its newest commit
}

// The lines of `git for-each-ref REMOTE_BRANCH_FORMAT`: `agent/<name> <unix time>`.
remoteBranchesParse :: proc(text: string, allocator := context.temp_allocator) -> (list: [dynamic]RemoteBranch) {
    list.allocator = allocator
    rest: string = text
    for line in strings.split_lines_iterator(&rest) {
        fields: []string = strings.fields(line, context.temp_allocator)
        if len(fields) != 2 || !strings.has_prefix(fields[0], BRANCH_PREFIX) { continue }
        unix, _ := strconv.parse_i64(fields[1])
        append(&list, RemoteBranch{name = fields[0], unix = unix})
    }
    return
}

worktreesHaveBranch :: proc(trees: []Worktree, branch: string) -> bool {
    for tree in trees { if tree.branch == branch { return true } }
    return false
}

PullRequest :: struct {
    head:  string `json:"headRefName"`,
    state: string `json:"state"`, // OPEN, CLOSED, MERGED
}

// The answer of `gh pr list --json headRefName,state`; ok is false when it is not that list.
pullRequestsParse :: proc(text: string, allocator := context.temp_allocator) -> (list: []PullRequest, ok: bool) {
    if json.unmarshal_string(text, &list, allocator = allocator) != nil { return nil, false }
    return list, true
}

// The states of every pull request of the repository by head branch (`gh`, logged in); ok is false without it: then only the commits decide.
pullRequestsList :: proc(main_checkout: string, head: string = "") -> (list: []PullRequest, ok: bool) {
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "pr", "list", "--state", "all", "--limit", PULL_REQUEST_LIMIT, "--json", "headRefName,state")
    if head != "" { append(&arguments, "--head", head) }
    code, out := programRun(main_checkout, "gh", ..arguments[:])
    if code != 0 { return nil, false }
    return pullRequestsParse(out)
}

pullRequestStates :: proc(list: []PullRequest, branch: string) -> []string {
    states: [dynamic]string
    states.allocator = context.temp_allocator
    for request in list { if request.head == branch { append(&states, request.state) } }
    return states[:]
}

BranchVerdict :: enum {
    Delete_Merged,    // no commit that origin/main lacks: nothing can be lost
    Delete_Pr_Merged, // its pull request merged (a repository that rebases its main, such as a private copy of this one, has the commits under other ids)
    Keep_Worktree,    // a worktree here still works on it
    Keep_Open_Pr,     // its pull request waits for a merge
    Keep_Unmerged,    // commits main lacks and no merged pull request: work in flight or abandoned, a person decides
}

// What `remove` and `prune` do with a branch on the remote: delete it only when nothing can be lost and nobody waits for it.
branchVerdict :: proc(ancestor: bool, pr_states: []string, in_worktree: bool) -> BranchVerdict {
    if in_worktree { return .Keep_Worktree }
    if slice.contains(pr_states, "OPEN") { return .Keep_Open_Pr }
    if ancestor { return .Delete_Merged }
    if slice.contains(pr_states, "MERGED") { return .Delete_Pr_Merged }
    return .Keep_Unmerged
}

branchIsAncestor :: proc(main_checkout: string, branch: string) -> bool {
    code, _ := git(main_checkout, "merge-base", "--is-ancestor", fmt.tprintf("origin/%s", branch), "origin/main")
    return code == 0
}

// Deletes branches on origin in one push (the pre-push hook tests nothing for a deleted branch).
remoteBranchesDelete :: proc(main_checkout: string, branches: []string) -> bool {
    if len(branches) == 0 { return true }
    arguments: [dynamic]string
    arguments.allocator = context.temp_allocator
    append(&arguments, "push", "--quiet", "origin", "--delete")
    append(&arguments, ..branches)
    if code, out := git(main_checkout, ..arguments[:]); code != 0 {
        fmt.eprintfln("deleting branches on origin failed:\n%s", out)
        return false
    }
    return true
}

// The branch of a removed worktree on the remote: gone already (the repository deletes head branches at the merge), deleted here when merged,
// else kept with the reason (a failure is reported and does not fail the removal).
remoteBranchRemove :: proc(main_checkout: string, branch: string) {
    if code, out := git(main_checkout, "fetch", "--quiet", "--prune", "origin"); code != 0 { fmt.eprintfln("origin/%s not checked (fetch): %s", branch, out); return }
    if code, _ := git(main_checkout, "rev-parse", "--verify", "--quiet", fmt.tprintf("refs/remotes/origin/%s", branch)); code != 0 { return }
    requests, have_requests := pullRequestsList(main_checkout, branch)
    verdict: BranchVerdict = branchVerdict(branchIsAncestor(main_checkout, branch), pullRequestStates(requests, branch), false)
    switch verdict {
    case .Delete_Merged, .Delete_Pr_Merged:
        if remoteBranchesDelete(main_checkout, {branch}) { fmt.printfln("deleted origin/%s (merged)", branch) }
    case .Keep_Open_Pr:
        fmt.printfln("origin/%s stays: its pull request is open", branch)
    case .Keep_Worktree, .Keep_Unmerged:
        fmt.printfln("origin/%s stays: it has commits that origin/main lacks%s; `git push origin --delete %s` once it is given up",
            branch, "" if have_requests else " (no `gh` to ask about its pull request)", branch)
    }
}

worktreePrune :: proc(dry_run: bool, force: bool) -> int {
    main_checkout: string = mainCheckout()
    gitOrFail(main_checkout, "fetch", "--quiet", "--prune", "origin")
    trees := worktreesParse(gitOrFail(main_checkout, "worktree", "list", "--porcelain"))
    requests, have_requests := pullRequestsList(main_checkout)
    if !have_requests { fmt.println("no `gh` (installed and logged in): only branches without commits that origin/main lacks are deleted") }
    now: i64 = time.to_unix_seconds(time.now())
    doomed: [dynamic]string
    doomed.allocator = context.temp_allocator
    kept: int
    for branch in remoteBranchesParse(gitOrFail(main_checkout, "for-each-ref", REMOTE_BRANCH_FORMAT, REMOTE_AGENT_REFS)) {
        verdict: BranchVerdict = branchVerdict(branchIsAncestor(main_checkout, branch.name), pullRequestStates(requests, branch.name),
            worktreesHaveBranch(trees[:], branch.name))
        reason: string
        switch verdict {
        case .Delete_Merged, .Delete_Pr_Merged:
            append(&doomed, branch.name)
            continue
        case .Keep_Worktree: reason = "a worktree here works on it"
        case .Keep_Open_Pr: reason = "its pull request is open"
        case .Keep_Unmerged: reason = "commits that origin/main lacks, no merged pull request"
        }
        kept += 1
        fmt.printfln("keep   %s  (%s; newest commit %.1f days ago)", branch.name, reason, f64(now - branch.unix) / 86400)
    }
    for name in doomed { fmt.printfln("%s %s", "would delete" if dry_run else "delete", name) }
    if !dry_run && !remoteBranchesDelete(main_checkout, doomed[:]) { return 1 }
    fmt.printfln("%d merged %s branches %s on origin, %d kept", len(doomed), BRANCH_PREFIX, "would be deleted" if dry_run else "deleted", kept)
    sweepLocal(main_checkout, dry_run, force, requests if have_requests else nil, true)
    return 0
}

// The names of the folders in `<checkout>.worktrees` that git does not list as a worktree: what a removal left behind.
leftoverFolders :: proc(names: []string, trees: []Worktree, folder: string) -> []string {
    list: [dynamic]string
    list.allocator = context.temp_allocator
    for name in names {
        path: string = fmt.tprintf("%s/%s", folder, name)
        registered: bool
        for tree in trees { if tree.path == path { registered = true } }
        if !registered { append(&list, name) }
    }
    return list[:]
}

// A local agent/ branch can go when no worktree works on it and nothing can be lost (the verdict of the remote branches, asked of the local ref).
localBranchGoes :: proc(verdict: BranchVerdict) -> bool {
    return verdict == .Delete_Merged || verdict == .Delete_Pr_Merged
}

// Takes the links of a folder away before anything is deleted in it: a delete must never reach the main checkout's copy through them.
linksTakeAway :: proc(path: string) -> bool {
    for entry in slice.concatenate([][]string{SHARED, SUBMODULES}, context.temp_allocator) {
        target: string = fmt.tprintf("%s/%s", path, entry)
        if linkIs(target) && os.remove(target) != nil { return false }
    }
    return linksTakeAwayBelow(path, 0)
}

// Links of a slim worktree can be anywhere: a leftover folder has lost its state file, so every folder down to a depth that a package folder reaches is looked at
LINK_DEPTH_MAX :: 5

linksTakeAwayBelow :: proc(path: string, depth: int) -> bool {
    if depth > LINK_DEPTH_MAX { return true }
    entries, error := os.read_all_directory_by_path(path, context.temp_allocator)
    if error != nil { return true }
    for entry in entries {
        child: string = fmt.tprintf("%s/%s", path, entry.name)
        if entry.name == ".git" { continue }
        if linkIs(child) {
            if os.remove(child) != nil { return false }
        } else if entry.type == .Directory {
            if !linksTakeAwayBelow(child, depth + 1) { return false }
        }
    }
    return true
}

// What an agent that was done left on this disk, taken away: (1) git's records of worktrees whose folder is gone, (2) folders in the worktree folder
// that are no worktree (empty ones always; one with files in it only with `force`: git does not know it, so nothing says what is in it), (3) local
// agent/ branches without a worktree that are merged (an ancestor of origin/main, or `requests` says its pull request merged). Unmerged branches stay
// and are named. `report` prints what is kept as well; a quiet sweep (`new`, `remove`) prints only what it did.
sweepLocal :: proc(main_checkout: string, dry_run: bool, force: bool, requests: []PullRequest, report: bool) {
    if !dry_run { git(main_checkout, "worktree", "prune") }
    trees := worktreesParse(gitOrFail(main_checkout, "worktree", "list", "--porcelain"))
    folder: string = worktreeFolder(main_checkout)
    if entries, error := os.read_all_directory_by_path(folder, context.temp_allocator); error == nil {
        names: [dynamic]string
        names.allocator = context.temp_allocator
        for entry in entries { if entry.type == .Directory { append(&names, entry.name) } }
        for name in leftoverFolders(names[:], trees[:], folder) {
            path: string = fmt.tprintf("%s/%s", folder, name)
            inside, _ := os.read_all_directory_by_path(path, context.temp_allocator)
            if len(inside) > 0 && !force {
                if report { fmt.printfln("keep   %s  (no worktree, but files in it; `prune --force` deletes it)", path) }
                continue
            }
            if dry_run { fmt.printfln("would delete folder %s", path); continue }
            if !linksTakeAway(path) { fmt.eprintfln("%s not deleted: a link in it cannot be taken away", path); continue }
            if os.remove_all(path) != nil { fmt.eprintfln("%s stays (a program still has it as its working folder): remove it later", path); continue }
            fmt.printfln("deleted folder %s", path)
        }
    }
    refs: string = gitOrFail(main_checkout, "for-each-ref", "--format=%(refname:strip=2)", "refs/heads/" + BRANCH_PREFIX)
    rest: string = refs
    for branch in strings.split_lines_iterator(&rest) {
        if branch == "" { continue }
        code, _ := git(main_checkout, "merge-base", "--is-ancestor", branch, "origin/main")
        verdict: BranchVerdict = branchVerdict(code == 0, pullRequestStates(requests, branch), worktreesHaveBranch(trees[:], branch))
        if localBranchGoes(verdict) {
            if dry_run { fmt.printfln("would delete local branch %s", branch); continue }
            if delete_code, out := git(main_checkout, "branch", "-D", branch); delete_code != 0 { fmt.eprintln(out) } else { fmt.printfln("deleted local branch %s", branch) }
        } else if report && verdict != .Keep_Worktree {
            fmt.printfln("keep   %s  (local; commits that origin/main lacks and no merged pull request)", branch)
        }
    }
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
test_only_a_branch_that_loses_nothing_is_deleted :: proc(t: ^testing.T) {
    testing.expect_value(t, branchVerdict(true, {}, false), BranchVerdict.Delete_Merged)
    testing.expect_value(t, branchVerdict(false, {"MERGED"}, false), BranchVerdict.Delete_Pr_Merged)
    testing.expect_value(t, branchVerdict(true, {"MERGED", "OPEN"}, false), BranchVerdict.Keep_Open_Pr)
    testing.expect_value(t, branchVerdict(true, {"MERGED"}, true), BranchVerdict.Keep_Worktree)
    testing.expect_value(t, branchVerdict(false, {"CLOSED"}, false), BranchVerdict.Keep_Unmerged)
    testing.expect_value(t, branchVerdict(false, {}, false), BranchVerdict.Keep_Unmerged)
}

@(test)
test_remote_branches_and_pull_requests_are_read :: proc(t: ^testing.T) {
    branches := remoteBranchesParse("agent/a 1767000000\nagent/b-2 1767086400\nmain 1\n\n")
    testing.expect_value(t, len(branches), 2)
    testing.expect_value(t, branches[1].name, "agent/b-2")
    testing.expect_value(t, branches[1].unix, i64(1767086400))
    requests, ok := pullRequestsParse(`[{"headRefName":"agent/a","number":3,"state":"MERGED"},{"headRefName":"agent/b-2","state":"OPEN"},{"headRefName":"agent/a","state":"CLOSED"}]`)
    testing.expect(t, ok)
    testing.expect_value(t, len(pullRequestStates(requests, "agent/a")), 2)
    testing.expect_value(t, pullRequestStates(requests, "agent/b-2")[0], "OPEN")
    testing.expect_value(t, len(pullRequestStates(requests, "agent/c")), 0)
    _, ok = pullRequestsParse("gh: not logged in")
    testing.expect(t, !ok)
    trees := worktreesParse("worktree /a/main\nbranch refs/heads/main\n\nworktree /a/main.worktrees/b-2\nbranch refs/heads/agent/b-2\n")
    testing.expect(t, worktreesHaveBranch(trees[:], "agent/b-2") && !worktreesHaveBranch(trees[:], "agent/a"))
}

@(test)
test_leftovers_are_the_folders_git_does_not_list :: proc(t: ^testing.T) {
    trees := worktreesParse("worktree /a/main\nbranch refs/heads/main\n\nworktree /a/main.worktrees/live\nbranch refs/heads/agent/live\n")
    left := leftoverFolders({"live", "gone", "half"}, trees[:], "/a/main.worktrees")
    testing.expect_value(t, len(left), 2)
    testing.expect_value(t, left[0], "gone")
    testing.expect(t, localBranchGoes(.Delete_Merged) && localBranchGoes(.Delete_Pr_Merged))
    testing.expect(t, !localBranchGoes(.Keep_Worktree) && !localBranchGoes(.Keep_Open_Pr) && !localBranchGoes(.Keep_Unmerged))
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

@(test)
test_local_files_are_copied_once_and_only_into_a_folder_that_is_there :: proc(t: ^testing.T) {
    temp, temp_error := os.temp_dir(context.temp_allocator)
    if !testing.expect(t, temp_error == nil) { return }
    root: string = fmt.tprintf("%s/worktree_local_files_%d", temp, os.get_pid())
    defer os.remove_all(root)
    for folder in ([]string{"main/demo_kit", "full/demo_kit", "slim"}) { testing.expect(t, os.make_directory_all(fmt.tprintf("%s/%s", root, folder)) == nil) }
    entry: string = LOCAL_FILES[0]
    main_checkout: string = fmt.tprintf("%s/main", root)
    copied: string = fmt.tprintf("%s/full/%s", root, entry)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/%s", main_checkout, entry), "monitor: Acme\n") == nil)
    localFilesCopy(main_checkout, fmt.tprintf("%s/full", root))
    data, read_error := os.read_entire_file(copied, context.temp_allocator)
    testing.expect(t, read_error == nil && string(data) == "monitor: Acme\n", "the file is copied")
    testing.expect(t, os.write_entire_file(copied, "monitor: Other\n") == nil)
    localFilesCopy(main_checkout, fmt.tprintf("%s/full", root))
    data, _ = os.read_entire_file(copied, context.temp_allocator)
    testing.expect(t, string(data) == "monitor: Other\n", "the worktree keeps its own")
    localFilesCopy(main_checkout, fmt.tprintf("%s/slim", root))
    testing.expect(t, !os.exists(fmt.tprintf("%s/slim/demo_kit", root)), "no folder is made for it")
}

@(test)
test_handed_files_are_copied_or_linked_and_stay_apart :: proc(t: ^testing.T) {
    names: []string = filesDirectlyIn("lib/bin/capture.ply\nlib/bin/module.wasm\nlib/bin/build/deep/x.o\nlib/binary.exe\n", "lib/bin")
    testing.expect_value(t, len(names), 2)
    temp, temp_error := os.temp_dir(context.temp_allocator)
    if !testing.expect(t, temp_error == nil && len(names) == 2) { return }
    root: string = fmt.tprintf("%s/worktree_handed_%d", temp, os.get_pid())
    defer os.remove_all(root)
    source: string = fmt.tprintf("%s/main", root)
    target: string = fmt.tprintf("%s/tree", root)
    testing.expect(t, os.make_directory_all(source) == nil)
    big: []byte = make([]byte, HARD_LINK_FROM, context.temp_allocator)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/capture.ply", source), big) == nil)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/module.wasm", source), "one") == nil)
    testing.expect_value(t, filesHand(source, target, names), 2)
    testing.expect_value(t, filesHand(source, target, names), 0)
    // a module built again in the worktree is its own
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/module.wasm", target), "two") == nil)
    data, _ := os.read_entire_file(fmt.tprintf("%s/module.wasm", source), context.temp_allocator)
    testing.expect_value(t, string(data), "one")
    // the big file stays when the worktree goes
    testing.expect(t, os.remove_all(target) == nil)
    info, info_error := os.stat(fmt.tprintf("%s/capture.ply", source), context.temp_allocator)
    testing.expect(t, info_error == nil && info.size == HARD_LINK_FROM, "the file of the main checkout is still whole")
}

// Runs only the tests that a change can break, and prints little: one line per package, the failures in full.
//
//     odin run tool/test                    the packages of the uncommitted changes (staged, unstaged, untracked) and the packages that import them
//     odin run tool/test -- --since main    the changes since a commit or branch (committed ones too)
//     odin run tool/test -- --since main --committed   only what the commits since then changed, not what is uncommitted in the checkout (the push hook: a push sends commits;
//                                           someone else's work in progress in the same checkout is not part of it)
//     odin run tool/test -- --since main --committed --within ai_messaging   of the selected packages only those inside a folder (a repository that holds a part the others do not test: the public packages
//                                           were tested where they live, here only what the part depends on is run again)
//     odin run tool/test -- --direct        only the packages whose own files changed, not the ones that import them (quick: the push hook uses it; the full run stays the check before a commit)
//     odin run tool/test -- --update-goldens   write the stored page pictures again (the web demos and the extension options page; they build first): for an intended change of the look.
//                                           Look at the pictures, then commit them. Runs no tests
//     odin run tool/test -- --check-goldens    what --update-goldens would change: draws the pages again and tells, for each stored picture, the share of pixels that differ; the stored pictures are kept
//     odin run tool/test -- --captures-only    only the window captures of every library, or of the libraries named after it (`--captures-only gaussian_splats`, raylib and Karl2D, on Windows Karl2D GL too, and with vector text the libraries that store pictures of it; about 18 minutes for all before the GL pass); with --update-goldens it writes them again
//     odin run tool/test -- immediate_ui reports      these packages, whatever changed
//     odin run tool/test -- --all           every package that has tests
//     odin run tool/test -- --list          only say which packages would run
//     (a run with 4+ packages and 30+ s of tests ends with its three slowest packages)
//     odin run tool/test -- --jobs 4        run up to 4 packages at the same time (the default with --all or 6 and more packages, else 1; --jobs 1 for one at a time). A package that needs a fixed port or file of its own may fail when run next to another:
//                                           the output of each package is printed whole when it is done. Timings of the slowest packages are then of a loaded machine
//     odin run tool/test -- --verbose       print the whole output of a failing package, not only its errors
//     odin run tool/test -- --cross         instead of the tests: `odin check` the selected packages (with or without tests) for linux_amd64 and darwin_arm64, which finds what only Windows
//                                           compiles (an import that is used only in a `when ODIN_OS == .Windows` branch, a Windows only call). A vendor library that is not compiled for
//                                           the other system hides nothing: its "Compile time panic: Could not find the compiled ..." is left out, every other error counts. A package that builds only for the web is said to be
//                                           unchecked, not failed
//     odin run tool/test -- --android       instead of the tests here: the tests of the selected packages on the Android phone on the cable (the library cross_platform_development makes adb, the phone and
//                                           its Termux link ready; the tests are built for Linux ARM64, run there with glibc-runner and removed again). A package that builds only for the web or
//                                           needs a vendor library other than stb, box2d and box3d (the phone's copy of Odin has those for ARM64) is said to be unchecked, as is one of tool/test/android_skip.txt (unless named). For a selected `<library>/demo_common` the script of its demo is played on the phone in Termux:X11 (`<library>/demo_raylib`, software OpenGL, 400 s at most; `tool/test/android_demo_skip.txt` lists the ones that are too slow; `--no-demos` leaves the step out, `--full` runs every test and plays every demo script (else only the `test_device_` tests run, a package without one is built for the phone, and a demo is started and has to be still running after 15 s), `--again` plays a script even when the demo and its files are those of its last pass on this phone (else it is not played again and the line says so), `--demos-only` (implies `--android`) plays only the demo scripts and leaves the unit tests out: the demos are most of the time of a full run). `--serial <serial>` names one phone when several are listed
//                                           `web_build` gets the page step instead of its unit tests: a tiny page built here is loaded in Firefox on the phone (`cross_dev android firefox-install`; unchecked without it) (a selected `<library>/demo_common` also gets its web page loaded in Firefox on the phone: `demo_kit/tool/web -- <library> --phone`, held to the shares of `phone_pages.txt`)
//     odin run tool/test -- --levels        also run the packages that use the `simd_dispatch` library once per instruction set level (SIMD_LEVEL=scalar, sse2, sse4.2, avx, avx2, avx512;
//                                           a level above the CPU runs its best), so the kernels of the lower levels run on a machine that has more
//     odin run tool/test -- --browser       also run the checks that need a browser, when the package they belong to is selected: `simd_dispatch` runs its SIMD128 text kernels in every installed browser
//                                           (simd_dispatch/web_check), and the web demos load their page in it and report console errors (`--check` of file_browser/demo_web and web_build/demo_karl2d:
//                                           they build first, so it takes a while). A check runs when a package it depends on is selected. Without a browser on the machine it says so and does not fail.
//                                           It also plays the demo scripts in the page of each changed library (page_scripts.odin; every page with --all)
//     odin run tool/test -- --setup --since <commit> --committed   the same for what changed since a commit (the selective GitHub run)
//     odin run tool/test -- --setup peer_to_peer   which vendor libraries a machine has to build before testing these packages (setup.odin; the GitHub workflow uses it)
//     odin run tool/test -- --update-web    write the list of the packages that build for the web again (tool/test/web_packages.txt, see web.odin)
//
// Every run also checks the README and .vscode rules of the libraries (docsProblems below), that no added line says something of one setup only
// (local.odin; with --since the lines of those commits too), and (not with --cross) that the listed packages among
// the selected ones still build for js_wasm32 (web.odin).
//
// Run it from odin_utilities. A package is a folder with .odin files; one is tested when it has an @(test) proc. A change in a folder
// counts for that package and, through the imports (`import x "../ui"`), for every package that uses it, so a change of `ui` also runs
// `immediate_ui/demo_common`. A test that builds a package instead of importing it (`"odin", "build", #directory + ".."`, a library for Godot) covers it: it runs when that
// package changes, also with --direct; a line `// tool/test: covers "../.."` adds what else it is the test of. Exit code 0: all passed (or nothing to run), 1: a test failed or a package did not build, 2: wrong argument.
package main

import "core:fmt"
import "core:image/png"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

SKIP_PREFIXES :: [?]string{"karl2d/", "references/", "hot_reload_demo/", "web_demos/", "random_demos/"}
// Packages whose tests read files by a path from their own folder: they are run there
// (none today: the last one, gltf_models, takes `#directory + ...` paths since its reading moved to rendering/gltf; a test should do that)
OWN_DIRECTORY :: [?]string{}
MAX_ERROR_LINES :: 12
// A run of this many packages or more goes 4 at a time unless --jobs says otherwise (a change of `ui` selects dozens)
PARALLEL_FROM :: 6
// Packages of 30 s and more (a full run with --jobs 4, 2026-11-28): started first by --jobs
SLOW_FIRST :: [?]string{"openid_connect/tool/login", "spacetimedb/arena/demo_common", "godot_extension/godot_spacetimedb/godot_test"}

Package :: struct {
    dir: string,
    files: [dynamic]string,
    imports: [dynamic]string,            // directories (resolved) of the packages this one imports
    covers: [dynamic]string,             // the packages this one is the test of without importing them
    vendor: [dynamic]string,             // the "vendor:..." libraries it imports
    has_tests: bool,
}

main :: proc() {
    explicit: [dynamic]string
    since: string
    within: string                  // --within: only the selected packages inside this folder
    jobs: int = 0                   // 0: not given: 4 with --all or PARALLEL_FROM packages, else 1
    serial: string
    all, list, verbose, levels, cross, android, no_demos, demos_only, again, full, browser, direct, update_goldens, check_goldens, captures_only, update_web, setup, committed: bool
    arguments: []string = os.args[1:]
    for i := 0; i < len(arguments); i += 1 {
        switch arguments[i] {
        case "--all": all = true
        case "--list": list = true
        case "--verbose": verbose = true
        case "--levels": levels = true
        case "--cross": cross = true
        case "--android": android = true
        case "--no-demos": no_demos = true
        case "--again": again = true
        case "--full": full = true
        case "--demos-only": android = true; demos_only = true
        case "--serial":
            i += 1
            if i < len(arguments) { serial = arguments[i] }
        case "--browser": browser = true
        case "--direct": direct = true
        case "--committed": committed = true
        case "--update-goldens": update_goldens = true
        case "--check-goldens": check_goldens = true
        case "--captures-only": captures_only = true
        case "--update-web": update_web = true
        case "--setup": setup = true
        case "--jobs":
            i += 1
            if i >= len(arguments) { fail("--jobs needs a number") }
            jobs = max(1, strconv.parse_int(arguments[i]) or_else 1)
        case "--within":
            i += 1
            if i >= len(arguments) { fail("--within needs a folder") }
            within = strings.trim_right(arguments[i], "/\\")
        case "--since":
            i += 1
            if i >= len(arguments) { fail("--since needs a commit or branch") }
            since = arguments[i]
        case:
            if strings.has_prefix(arguments[i], "--") { fail(fmt.tprintf("unknown option %s", arguments[i])) }
            append(&explicit, strings.trim_right(arguments[i], "/\\"))
        }
    }

    workStart()
    if captures_only {
        // only the window captures (the long part of the golden run): --update-goldens beside it writes them
        ok: bool = runCaptures(update = update_goldens, libraries = explicit[:])
        workEnd(!ok)
        os.exit(0 if ok else 1)
    }
    if check_goldens {
        code: int = checkGoldens()
        workEnd(code != 0)
        os.exit(code)
    }
    defer workEnd(false)                                 // the returns below; an exit with a failure keeps the folder
    if update_goldens {
        failures: int
        for update in GOLDEN_UPDATES {
            if !runBrowserCheck(update.name, update.command, update.working_dir) { failures += 1 }
        }
        if !runCaptures(update = true) { failures += 1 }
        if failures > 0 { workEnd(true); os.exit(1) }
        fmt.println("golden pictures written: look at them (git status shows which changed), then commit them")
        return
    }
    tracked: [dynamic]string = gitLines({"git", "ls-files", "--", "*.odin"})
    // a slim worktree (tool/worktree new <name> <folder>...) has only the folders of its task: what git lists but the disk lacks is not tested
    present: [dynamic]string
    for path in tracked { if os.exists(path) { append(&present, path) } }
    tracked = present
    // the rules for READMEs and .vscode files are checked on every run, also when only a README changed
    docs_bad: bool = !cross && !android && !levels && !setup && docsProblems(tracked[:])
    // as are the added lines: they may hold nothing of one setup (local.odin)
    local_bad: bool = !cross && !android && !levels && !setup && localProblems(since, committed)
    packages: map[string]^Package
    for path in tracked {
        if skipped(path) { continue }
        dir: string = directoryOf(path)
        package_found: ^Package = packages[dir]
        if package_found == nil {
            package_found = new(Package)
            package_found.dir = dir
            packages[dir] = package_found
        }
        append(&package_found.files, path)
        scanFile(package_found, path)
    }

    if setup {
        // one line, read by the workflow
        for dir in explicit {
            if dir not_in packages { fail(fmt.tprintf("no package %s", dir)) }
        }
        // with --since: what the changed packages and their dependents need (the selective GitHub run); "none" when nothing changed
        if since != "" && len(explicit) == 0 {
            changed, quiet := changedPackages(since, packages, committed)
            chosen: [dynamic]string
            for dir in withDependents(packages, &changed, direct, quiet) {
                if dir in packages { append(&chosen, dir) }
            }
            fmt.println(setupNeeds(packages, chosen[:]) if len(chosen) > 0 else "none")
            return
        }
        fmt.println(setupNeeds(packages, explicit[:]))
        return
    }
    if update_web {
        webUpdate(packages)
        return
    }

    selected: map[string]bool
    affected: [dynamic]string        // what the web guard looks at: with or without tests
    changed_dirs: [dynamic]string    // the packages named or changed themselves, without the ones that import them (page_scripts.odin)
    switch {
    case all:
        for dir, package_found in packages {
            append(&affected, dir)
            if package_found.has_tests || cross { selected[dir] = true }
        }
    case len(explicit) > 0:
        for dir in explicit {
            if dir not_in packages { fail(fmt.tprintf("no package %s", dir)) }
            selected[dir] = true
            append(&affected, dir)
            append(&changed_dirs, dir)
        }
    case:
        changed, quiet := changedPackages(since, packages, committed)
        for dir in changed { append(&changed_dirs, dir) }
        for dir in withDependents(packages, &changed, direct, quiet) {
            if dir in packages { append(&affected, dir) }
            if package_found, found := packages[dir]; found && (package_found.has_tests || cross) { selected[dir] = true }
        }
    }

    if within != "" {
        // the packages of one part of the repository: a private folder whose public neighbours were tested where they live
        for dir in selected {
            if dir != within && !strings.has_prefix(dir, fmt.tprintf("%s/", within)) { delete_key(&selected, dir) }
        }
        kept: [dynamic]string
        for dir in affected {
            if dir == within || strings.has_prefix(dir, fmt.tprintf("%s/", within)) { append(&kept, dir) }
        }
        affected = kept
    }

    web_bad: bool = !cross && !android && !levels && !list && !webGuard(packages, affected[:], all)

    order: [dynamic]string
    for dir in selected { append(&order, dir) }
    slice.sort(order[:])
    if len(order) == 0 {
        fmt.println("nothing to test: no changed package has tests")
        if docs_bad || web_bad || local_bad { workEnd(false); os.exit(1) }
        return
    }
    if list {
        for dir in order { fmt.println(dir) }
        return
    }

    failures: int
    start: time.Tick = time.tick_now()
    machine: Machine_Watch
    machineStart(&machine)
    if !cross && !android && portClashes() { failures += 1 }
    if docs_bad { failures += 1 }
    if local_bad { failures += 1 }
    if web_bad { failures += 1 }
    if android {
        androidRun(order[:], packages, serial, len(explicit) > 0, start, !no_demos, demos_only, again, full)
        return
    }
    if cross {
        unchecked: int
        for dir in order {
            switch crossCheck(dir, packages[dir]) {
            case .OK:
            case .FAILED: failures += 1
            case .UNCHECKED: unchecked += 1
            }
        }
        seconds: f64 = time.duration_seconds(time.tick_since(start))
        if failures > 0 {
            fmt.printfln("FAILED: %d of %d packages do not build for Linux or macOS (%d unchecked, %.1f s)", failures, len(order), unchecked, seconds)
            workEnd(false)
            os.exit(1)
        }
        fmt.printfln("%d packages check for Linux and macOS, %d are unchecked (%.1f s)", len(order) - unchecked, unchecked, seconds)
        return
    }
    timings: [dynamic]Timing
    if jobs == 0 { jobs = 4 if all || len(order) >= PARALLEL_FROM else 1 }
    // the browser checks need a browser and a page, not a test slot: in a parallel run they go beside the packages (one after the other, each has its own port and profile)
    browser_run: BrowserRun = {order = order[:], changed = changed_dirs[:], all = all}
    browser_thread: ^thread.Thread
    if browser && jobs > 1 { browser_thread = thread.create_and_start_with_data(&browser_run, runBrowserChecks) }
    random_run: RandomRun = {verbose = verbose, short = direct}
    randomLibraries(&random_run, packages, selected, affected[:])
    random_thread: ^thread.Thread = randomStart(&random_run, jobs > 1)
    skips: int
    runAll(order[:], verbose, jobs, &timings, &failures, &skips)
    if levels {
        for dir in order {
            uses: bool = dir == "simd_dispatch" || dir == "simd_dispatch/example"
            for imported in packages[dir].imports {
                if imported == "simd_dispatch" { uses = true }
            }
            if uses && !runLevels(dir, verbose) { failures += 1 }
        }
    }
    if browser_thread != nil {
        thread.join(browser_thread)
        thread.destroy(browser_thread)
    } else if browser {
        runBrowserChecks(&browser_run)
    }
    failures += browser_run.failures
    randomEnd(&random_run, random_thread, &failures)
    freenetLive(selected, affected[:], &failures)
    workFirewall(&failures)
    // where a long run went (the packages that import a changed one are often the slow ones: --direct leaves them out)
    if len(timings) >= 4 {
        slice.sort_by(timings[:], proc(a, b: Timing) -> bool { return a.seconds > b.seconds })
        total: f64
        for entry in timings { total += entry.seconds }
        if total >= 30 {
            fmt.printf("slowest:")
            for entry in timings[:3] { fmt.printf(" %s %.0f s,", entry.dir, entry.seconds) }
            fmt.printfln(" of %.0f s of tests", total)
        }
    }
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    machineEnd(&machine, seconds)
    if failures > 0 {
        fmt.printfln("FAILED: %d failures in %d packages and browser checks (%.1f s)", failures, len(order), seconds)
        workEnd(true)
        os.exit(1)
    }
    if skips > 0 {
        fmt.printfln("all %d packages passed, %d tests skipped (the `skip` lines say why) (%.1f s)", len(order), skips, seconds)
    } else {
        fmt.printfln("all %d packages passed (%.1f s)", len(order), seconds)
    }
    if slimWorktree() && !all && len(explicit) == 0 {
        fmt.println("slim worktree: only the folders it has were tested; the packages elsewhere that import a changed one are tested on main after the merge (the same command there: --since <main before the merge> --committed)")
    }
}

// A worktree made by `tool/worktree -- new <name> <folder>...` has a state file in its git folder
slimWorktree :: proc() -> bool {
    lines: [dynamic]string = gitLines({"git", "rev-parse", "--absolute-git-dir"})
    return len(lines) == 1 && os.exists(fmt.tprintf("%s/slim_state.txt", strings.trim_space(lines[0])))
}

fail :: proc(message: string) {
    fmt.eprintln(message)
    os.exit(2)
}

// A Markdown file (README, AGENTS, TODO, notes): no program reads it, so it selects no package. The rules for READMEs are checked on every run anyway (`docsProblems`).
// Pictures are not in this list: a stored capture is read by tests of its package.
isDocumentation :: proc(path: string) -> bool {
    return strings.has_suffix(path, ".md") || strings.has_suffix(path, ".MD")
}

skipped :: proc(path: string) -> bool {
    for prefix in SKIP_PREFIXES {
        if strings.has_prefix(path, prefix) { return true }
    }
    return false
}

directoryOf :: proc(path: string) -> string {
    slash: int = strings.last_index_byte(path, '/')
    if slash < 0 { return "." }
    return path[:slash]
}

// What has to be tested for the changed packages: those, what covers them (`Package.covers`) and, unless `direct`, what imports or covers any of these, again and again.
// A package in `quiet` (only its test files changed) is tested itself and what covers it, but what imports it is not: nothing it builds into a program changed.
withDependents :: proc(packages: map[string]^Package, changed: ^map[string]bool, direct: bool, quiet: map[string]bool = nil) -> map[string]bool {
    result: map[string]bool
    spreads: map[string]bool          // the packages whose change reaches the ones that import them
    for dir in changed {
        result[dir] = true
        if dir not_in quiet { spreads[dir] = true }
    }
    for dir, package_found in packages {
        for covered in package_found.covers {
            if covered in changed {
                result[dir] = true
                if covered not_in quiet { spreads[dir] = true }
            }
        }
    }
    grew: bool = !direct
    for grew {
        grew = false
        for dir, package_found in packages {
            if dir in result && dir in spreads { continue }
            for used in ([2][]string{package_found.imports[:], package_found.covers[:]}) {
                for other in used {
                    if other in spreads { result[dir] = true; spreads[dir] = true; grew = true }
                }
            }
        }
    }
    return result
}

// The test marker, what the tests cover and the relative imports of one file
scanFile :: proc(package_found: ^Package, path: string) {
    bytes, err := os.read_entire_file(path, context.allocator)
    if err != nil { return }
    text: string = string(bytes)
    for line in strings.split_lines_iterator(&text) {
        trimmed: string = strings.trim_space(line)
        if strings.has_prefix(line, "@(test)") { package_found.has_tests = true }     // at the start of a line: a mention in a string or a comment is not a test
        scanCovers(package_found, trimmed)
        if !strings.has_prefix(trimmed, "import ") { continue }
        open: int = strings.index_byte(trimmed, '"')
        close: int = strings.last_index_byte(trimmed, '"')
        if open < 0 || close <= open { continue }
        target: string = trimmed[open + 1:close]
        if strings.has_prefix(target, "vendor:") { append(&package_found.vendor, target) }
        // a path without a collection is relative, with or without a leading dot (`import b3 "box3d"` in box3d_physics: with only the
        // dotted ones a change of the bindings did not select the library, and --setup did not see that it needs the C library)
        if strings.contains_rune(target, ':') { continue }
        append(&package_found.imports, resolve(package_found.dir, target))
    }
}

// The folders that a line says this package tests without an import: built as a program or library from beside the test, or named by the `covers` comment
scanCovers :: proc(package_found: ^Package, line: string) {
    BUILD :: "\"odin\", \"build\", #directory + "
    rest: string
    if at: int = strings.index(line, BUILD); at >= 0 {
        rest = line[at + len(BUILD):]
        if end: int = strings.index_byte(rest[min(1, len(rest)):], '"'); end >= 0 { rest = rest[:end + 2] }      // only the folder, not the flags after it
    } else if strings.has_prefix(line, "// tool/test: covers ") {
        rest = line
    }
    for {
        open: int = strings.index_byte(rest, '"')
        if open < 0 { return }
        close: int = strings.index_byte(rest[open + 1:], '"')
        if close < 0 { return }
        target: string = rest[open + 1:open + 1 + close]
        if strings.has_prefix(target, ".") { append(&package_found.covers, resolve(package_found.dir, target)) }
        rest = rest[open + close + 2:]
    }
}

// `dir` + a relative import path, without . and .. parts
resolve :: proc(dir: string, relative: string) -> string {
    parts: [dynamic]string
    if dir != "." {
        for part in strings.split(dir, "/", context.temp_allocator) { append(&parts, part) }
    }
    for part in strings.split(relative, "/", context.temp_allocator) {
        switch part {
        case ".", "": continue
        case "..": if len(parts) > 0 { pop(&parts) }
        case: append(&parts, part)
        }
    }
    if len(parts) == 0 { return "." }
    return strings.join(parts[:], "/")
}

// The folders of the changed files that are packages (Markdown files select nothing; a changed file that is not Odin, a test asset or a golden picture, counts for the nearest package above it).
// `quiet` names the changed packages whose changed files are all `*_test.odin`: only their own tests run again, what imports them cannot notice a test file.
changedPackages :: proc(since: string, packages: map[string]^Package, committed: bool = false) -> (changed: map[string]bool, quiet: map[string]bool) {
    files: [dynamic]string
    if since != "" {
        // against HEAD when only the commits count; against the checkout (uncommitted changes too) otherwise
        for line in gitLines({"git", "diff", "--name-only", since, "HEAD"} if committed else {"git", "diff", "--name-only", since}) { append(&files, line) }
        // `ignore = all` of .gitmodules hides a moved karl2d pin from those diffs, and nothing was tested for it. The pin of the commits, or
        // of the index (the checkout may stand on another commit, a linked one of a worktree does, without moving the pin)
        for line in gitLines({"git", "diff", "--name-only", "--ignore-submodules=none", since, "HEAD", "--", "karl2d"} if committed else {"git", "diff", "--name-only", "--cached", "--ignore-submodules=none", since, "--", "karl2d"}) { append(&files, line) }
    }
    for line in gitLines({"git", "status", "--porcelain", "-uall"}) {
        if committed && since != "" { break }
        if len(line) < 4 { continue }
        path: string = line[3:]
        if arrow := strings.index(path, " -> "); arrow >= 0 { path = path[arrow + 4:] }       // a rename: the new name
        append(&files, strings.trim(path, "\""))
    }
    loud: map[string]bool
    for path in files {
        if path == "karl2d" {
            // the pin of the Karl2D checkout moved: what imports it is changed
            for dir, found in packages {
                if importsKarl2d(found) { changed[dir] = true; loud[dir] = true }
            }
            continue
        }
        if skipped(path) || isDocumentation(path) { continue }
        dir: string = directoryOf(path)
        for {
            if dir in packages {
                changed[dir] = true
                if !isTestFile(path) { loud[dir] = true }
                break
            }
            if dir == "." { break }
            dir = directoryOf(dir)
        }
    }
    for dir in changed {
        if dir not_in loud { quiet[dir] = true }
    }
    return
}

// The package imports the Karl2D checkout (its root or a package inside it)
importsKarl2d :: proc(found: ^Package) -> bool {
    for dir in found.imports {
        if dir == "karl2d" || strings.has_prefix(dir, "karl2d/") { return true }
    }
    return false
}

// A file that holds only tests: nothing outside its package is built from it
isTestFile :: proc(path: string) -> bool {
    return strings.has_suffix(path, "_test.odin")
}

gitLines :: proc(command: []string) -> [dynamic]string {
    lines: [dynamic]string
    state, stdout, _, err := os.process_exec({command = command}, context.allocator)
    if err != nil || state.exit_code != 0 { return lines }
    for line in strings.split_lines(string(stdout), context.allocator) {
        text: string = strings.trim_right(line, "\r")
        if text != "" { append(&lines, text) }
    }
    return lines
}

// One line when the package passes. When it does not: the failed tests and the errors, never the progress lines.
CROSS_TARGETS :: [?]string{"linux_amd64", "darwin_arm64"}
// Packages that are built only for the web (they declare `foreign` procedures of the browser): not checked for the desktop
CROSS_WEB_ONLY :: [?]string{"browser_extension/runtime", "browser_extension/demo", "spacetimedb/module/example/basic"}

CrossResult :: enum { OK, FAILED, UNCHECKED }

// The errors in the output of `odin check` that are the program's. A C library that is not compiled for the other system stops the build with a "Compile time panic" that says so, but the compiler
// checks everything else all the same: with that panic alone the package checks. Another panic is an error (a callback that does not fit its signal).
crossErrors :: proc(output: string) -> []string {
    errors: [dynamic]string = make([dynamic]string, context.temp_allocator)
    for raw in strings.split_lines(output, context.temp_allocator) {
        if strings.contains(raw, "Error:") && !strings.contains(raw, LIBRARY_MISSING) { append(&errors, strings.trim_space(raw)) }
    }
    return errors[:]
}

LIBRARY_MISSING :: "Compile time panic: Could not find the compiled"      // how the packages of Odin and ours begin it

@(test)
test_a_c_library_that_is_missing_hides_no_error :: proc(t: ^testing.T) {
    MISSING :: "C:/Odin/vendor/stb/truetype/stb_truetype.odin(25:4) Error: Compile time panic: Could not find the compiled STB libraries\n\t#panic(...\n"
    testing.expect_value(t, len(crossErrors(MISSING)), 0)
    errors: []string = crossErrors(MISSING + "C:/work/a.odin(3:8) Error: 'fmt' declared but not used \r\n")
    testing.expect_value(t, len(errors), 1)
    if len(errors) == 1 { testing.expect_value(t, errors[0], "C:/work/a.odin(3:8) Error: 'fmt' declared but not used") }
    testing.expect_value(t, len(crossErrors("C:/work/a.odin(3:8) Error: Compile time panic: SignalConnect: the callback returns something\n")), 1)
}

// `odin check` of a package for the other systems. A package that builds only for the web (every file says `#+build js`) is reported as unchecked.
crossCheck :: proc(dir: string, package_found: ^Package) -> CrossResult {
    if buildsOnlyForWeb(dir, package_found) {
        fmt.printfln("skip %-28s builds only for the web", dir)
        return .UNCHECKED
    }
    result: CrossResult = .OK
    for target in CROSS_TARGETS {
        exit_code, output, err := runToFile({command = {"odin", "check", dir, "-no-entry-point", fmt.tprintf("-target:%s", target), "-strict-style", "-vet"}}, fmt.tprintf("cross_%s_%s.log", baseName(dir), target))
        if err != nil {
            fmt.printfln("FAIL %s: cannot start odin: %v", dir, err)
            return .FAILED
        }
        if exit_code == 0 { continue }
        errors: []string = crossErrors(output)
        if len(errors) == 0 && strings.contains(output, LIBRARY_MISSING) { continue }
        fmt.printfln("FAIL %-28s %s", dir, target)
        if len(errors) == 0 { fmt.printfln("     %s", strings.trim_space(output)) }         // the compiler itself failed
        for line in errors[:min(len(errors), MAX_ERROR_LINES)] { fmt.printfln("     %s", line) }
        return .FAILED
    }
    if result == .OK { fmt.printfln("ok   %-28s %s", dir, "linux_amd64, darwin_arm64") }
    return result
}

// A package that declares the browser's `foreign` procedures, or whose every file says `#+build js`, or that imports one
buildsOnlyForWeb :: proc(dir: string, package_found: ^Package) -> bool {
    listed: bool = len(package_found.files) > 0
    web_only: bool
    for web in CROSS_WEB_ONLY {
        if web == dir { web_only = true }
        for imported in package_found.imports {
            if imported == web { web_only = true }          // what imports a web only package is one too
        }
    }
    for path in package_found.files {
        bytes, err := os.read_entire_file(path, context.temp_allocator)
        if err != nil || !strings.has_prefix(string(bytes), "#+build js") { listed = false; break }
    }
    return web_only || listed
}

Timing :: struct { dir: string, seconds: f64 }

// Tests that start a server use a fixed port of their own (3100..3299): two files with the same one fail when their packages run side by side (--jobs).
// Looks at the tracked .odin and .gd files; a port twice in one file is fine, and `x.odin` with its `x_test.odin` counts as one file.
portClashes :: proc() -> bool {
    state, stdout, _, error := os.process_exec({command = {"git", "grep", "-noE", `port ?= ?3[12][0-9]{2}|"3[12][0-9]{2}"|[ (,]3[12][0-9]{2}\)`, "--", "*.odin", "*.gd"}}, context.temp_allocator)
    if error != nil || state.exit_code > 1 { return false }
    files: map[string][dynamic]string
    for line in strings.split_lines(string(stdout), context.temp_allocator) {
        parts: []string = strings.split_n(line, ":", 3, context.temp_allocator)
        if len(parts) < 3 { continue }
        digits: string
        for i in 0 ..< len(parts[2]) - 3 {
            candidate: string = parts[2][i:i + 4]
            if candidate[0] == '3' && (candidate[1] == '1' || candidate[1] == '2') && candidate[2] >= '0' && candidate[2] <= '9' && candidate[3] >= '0' && candidate[3] <= '9' { digits = candidate }
        }
        if digits == "" { continue }
        if digits not_in files { files[digits] = make([dynamic]string, context.temp_allocator) }
        list: ^[dynamic]string = &files[digits]
        file: string = parts[0]
        if strings.has_suffix(file, "_test.odin") { file = fmt.tprintf("%s.odin", strings.trim_suffix(file, "_test.odin")) }
        if !slice.contains(list[:], file) { append(list, file) }
    }
    clashed: bool
    for port, list in files {
        if len(list) < 2 { continue }
        fmt.printfln("FAIL port %s is used by %d files that can run at the same time: %s", port, len(list), strings.join(list[:], ", ", context.temp_allocator))
        clashed = true
    }
    return clashed
}

// The rules of AGENTS.md for the files around a library, checked on every run (they are cheap): the README starts with `## Build and run` and has no command of the form
// `odin run <lib>/...` (commands in a library README run from the library folder), and `.vscode/tasks.json` builds every program of the library (a folder with `main :: proc`).
// Returns true when something is wrong.
docsProblems :: proc(tracked: []string) -> bool {
    not_libraries: [8]string = {"karl2d", "assets", "references", "tool", "hot_reload_demo", "sdl3_vulkan", "web_demos", "random_demos"}
    libraries: map[string]bool
    programs: map[string][dynamic]string          // library -> program folders
    for path in tracked {
        slash: int = strings.index_byte(path, '/')
        if slash < 0 { continue }
        library: string = path[:slash]
        if slice.contains(not_libraries[:], library) { continue }
        libraries[library] = true
        data, error := os.read_entire_file(path, context.temp_allocator)
        if error != nil { continue }
        text: string = string(data)
        if !(strings.has_prefix(text, "main :: proc") || strings.contains(text, "\nmain :: proc")) { continue }
        folder: string = directoryOf(path)
        if folder == library { continue }
        if library not_in programs { programs[library] = make([dynamic]string, context.temp_allocator) }
        if !slice.contains(programs[library][:], folder[slash + 1:]) { append(&programs[library], folder[slash + 1:]) }
    }
    problems: bool
    for library in libraries {
        readme: string
        for name in ([?]string{"README.md", "README.MD"}) {
            path: string = fmt.tprintf("%s/%s", library, name)
            if os.exists(path) { readme = path; break }
        }
        if readme == "" { continue }
        data, _ := os.read_entire_file(readme, context.temp_allocator)
        text: string = string(data)
        title: int = strings.index(text, "\n## Build and run")
        first_section: int = strings.index(text, "\n## ")
        if title < 0 || title != first_section {
            fmt.printfln("FAIL %s: the first section has to be `## Build and run` (commands from the library folder)", readme)
            problems = true
        }
        for line in strings.split_lines(text, context.temp_allocator) {
            wrong: bool
            for verb in ([?]string{"run", "test", "check", "build"}) {
                if strings.contains(line, fmt.tprintf("odin %s %s/", verb, library)) { wrong = true }
            }
            if wrong {
                fmt.printfln("FAIL %s: `%s` runs from odin_utilities; a library README gives the command for its own folder", readme, strings.trim_space(line[:min(len(line), 70)]))
                problems = true
                break
            }
        }
        tasks_data, tasks_error := os.read_entire_file(fmt.tprintf("%s/.vscode/tasks.json", library), context.temp_allocator)
        if tasks_error != nil {
            fmt.printfln("FAIL %s/.vscode/tasks.json is missing", library)
            problems = true
            continue
        }
        tasks: string = string(tasks_data)
        for program in programs[library] {
            if !strings.contains(tasks, program) {
                fmt.printfln("FAIL %s/.vscode/tasks.json has no task for the program %s", library, program)
                problems = true
            }
        }
    }
    return problems
}

TIMES_FILE :: ".test_times"

// "seconds package" per line: how long a package took in the last run that passed it (git ignored, a hint for the order of a parallel run)
timesRead :: proc() -> map[string]f64 {
    known: map[string]f64
    data, error := os.read_entire_file(TIMES_FILE, context.temp_allocator)
    if error != nil { return known }
    for line in strings.split_lines(string(data), context.temp_allocator) {
        space: int = strings.index_byte(line, ' ')
        if space <= 0 { continue }
        seconds, ok := strconv.parse_f64(line[:space])
        if ok { known[strings.clone(strings.trim_space(line[space + 1:]))] = seconds }
    }
    return known
}

timesWrite :: proc(known: map[string]f64) {
    text: strings.Builder
    strings.builder_init(&text, context.temp_allocator)
    for dir, seconds in known { fmt.sbprintfln(&text, "%.1f %s", seconds, dir) }
    _ = os.write_entire_file(TIMES_FILE, transmute([]u8)strings.to_string(text))
}

Job :: struct {
    dirs: []string,
    verbose: bool,
    next: int,                  // the next package to take (atomic)
    done: int,                  // packages finished (atomic), for the counter in front of a line
    counter: bool,              // a parallel run shows "[12/36]" before each package
    running: []bool,            // by package: started and not done (under print_lock)
    started: []time.Tick,
    last_line: time.Tick,       // when the last line was printed (under print_lock)
    print_lock: sync.Mutex,     // a package prints its lines when it is done, one at a time
    results: []JobResult,
}

JobResult :: struct { ok: bool, output: string, seconds: f64, skips: int }

// The packages run `jobs` at a time; each one's lines are printed when that package is done (so a failure shows at once), never mixed with another's
runAll :: proc(wanted: []string, verbose: bool, jobs: int, timings: ^[dynamic]Timing, failures: ^int, skips: ^int) {
    // the long packages go first when they run side by side, else one of them starts last and the run waits for it alone: by the times of the last runs (`.test_times`),
    // the packages of SLOW_FIRST count as long until they were measured
    known: map[string]f64 = timesRead()
    ordered: [dynamic]string
    for dir in wanted { append(&ordered, dir) }
    if jobs > 1 {
        expected :: proc(known: map[string]f64, dir: string) -> f64 {
            if seconds, found := known[dir]; found { return seconds }
            for slow in SLOW_FIRST { if slow == dir { return 30 } }
            return 0
        }
        // a stable order for equal times: the list is already alphabetical
        for i in 1 ..< len(ordered) {
            for j := i; j > 0 && expected(known, ordered[j]) > expected(known, ordered[j - 1]); j -= 1 { ordered[j], ordered[j - 1] = ordered[j - 1], ordered[j] }
        }
    }
    dirs := ordered[:]
    job: Job = {dirs = dirs, verbose = verbose, counter = jobs > 1, results = make([]JobResult, len(dirs)), running = make([]bool, len(dirs)), started = make([]time.Tick, len(dirs)), last_line = time.tick_now()}
    workers: [dynamic]^thread.Thread
    if jobs > 1 {
        for _ in 0 ..< min(jobs, len(dirs)) {
            append(&workers, thread.create_and_start_with_data(&job, jobWorker))
        }
        watchJobs(&job)
    } else {
        jobWorker(&job)
    }
    for worker in workers { thread.join(worker); thread.destroy(worker) }
    // a log file stays open in a child that started while it was open (the handle is inherited), so its own remove could fail: all are removed here
    for dir in wanted {
        flat, _ := strings.replace_all(dir, "/", "_", context.temp_allocator)
        os.remove(workPath(fmt.tprintf("%s_test_run.log", flat)))
    }
    for result, i in job.results {
        if !result.ok { failures^ += 1 } else { known[dirs[i]] = result.seconds }
        skips^ += result.skips
        append(timings, Timing{dirs[i], result.seconds})
    }
    timesWrite(known)
}

@(private = "file")
// While the workers run: when nothing was printed for QUIET_SECONDS, say which packages are still going (a long one is not a hang)
QUIET_SECONDS :: 10

watchJobs :: proc(job: ^Job) {
    last_notice: time.Tick = time.tick_now()
    for sync.atomic_load(&job.done) < len(job.dirs) {
        time.sleep(500 * time.Millisecond)
        sync.mutex_lock(&job.print_lock)
        if time.duration_seconds(time.tick_since(job.last_line)) >= QUIET_SECONDS && time.duration_seconds(time.tick_since(last_notice)) >= QUIET_SECONDS {
            last_notice = time.tick_now()
            fmt.printf("  ... still running:")
            for active, i in job.running {
                if active { fmt.printf(" %s (%.0f s)", job.dirs[i], time.duration_seconds(time.tick_since(job.started[i]))) }
            }
            fmt.println()
        }
        sync.mutex_unlock(&job.print_lock)
    }
}

jobWorker :: proc(data: rawptr) {
    job: ^Job = cast(^Job)data
    for {
        index: int = sync.atomic_add(&job.next, 1)
        if index >= len(job.dirs) { return }
        start: time.Tick = time.tick_now()
        sync.mutex_lock(&job.print_lock)
        job.running[index], job.started[index] = true, start
        sync.mutex_unlock(&job.print_lock)
        output: strings.Builder
        strings.builder_init(&output, context.allocator)
        skips: int
        ok: bool = runPackage(job.dirs[index], job.verbose, &output, &skips)
        job.results[index] = {ok, strings.to_string(output), time.duration_seconds(time.tick_since(start)), skips}
        finished: int = sync.atomic_add(&job.done, 1) + 1
        sync.mutex_lock(&job.print_lock)
        job.running[index] = false
        job.last_line = time.tick_now()
        if job.counter { fmt.printf("[%d/%d] ", finished, len(job.dirs)) }
        fmt.print(job.results[index].output)
        sync.mutex_unlock(&job.print_lock)
    }
}

// Runs a program with its stdout and stderr in one file; gives the exit code and what it wrote. The file is removed.
// Both live in the folder of this run (`work.odin`), and an `odin run|build|test` gets its program built there.
// The environment of this process with one variable set (replaced when it is there)
environmentWith :: proc(name: string, value: string) -> []string {
    environment: [dynamic]string
    current, environ_error := os.environ(context.allocator)
    prefix: string = fmt.tprintf("%s=", name)
    if environ_error == nil {
        for entry in current { if !strings.has_prefix(entry, prefix) { append(&environment, entry) } }
    }
    append(&environment, fmt.aprintf("%s=%s", name, value))
    return environment[:]
}

runToFile :: proc(description: os.Process_Desc, log_file_name: string) -> (exit_code: int, output: string, err: os.Error) {
    log_name: string = workPath(log_file_name)
    log_file: ^os.File = os.open(log_name, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File) or_return
    description := description
    description.command = withOwnOut(description.command)
    description.stdout, description.stderr = log_file, log_file
    process: os.Process = os.process_start(description) or_return
    state: os.Process_State = os.process_wait(process) or_return
    os.close(log_file)
    data, _ := os.read_entire_file(log_name, context.allocator)
    os.remove(log_name)
    return int(state.exit_code), string(data), nil
}

// The tests of these packages (the folder and what is in it) start a database server each. The runner uses every processor by default: 14 servers started at once on a computer with 32,
// some did not answer within their 30 s, and nothing was left for anybody else.
SERVER_PACKAGES :: "spacetimedb"
SERVER_TEST_THREADS :: 3

startsServers :: proc(dir: string) -> bool {
    return dir == SERVER_PACKAGES || strings.has_prefix(dir, SERVER_PACKAGES + "/")
}

runPackage :: proc(dir: string, verbose: bool, out: ^strings.Builder, skips: ^int) -> bool {
    start: time.Tick = time.tick_now()
    inside: bool
    for own in OWN_DIRECTORY {
        if own == dir { inside = true }
    }
    // a name of its own: `tool.exe` of immediate_ui/figma/tool is also the name of a tool that may be running (it could not be overwritten)
    flat, _ := strings.replace_all(dir, "/", "_", context.temp_allocator)
    program: string = workPath(fmt.tprintf("%s_test_run.exe", flat))
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "odin", "test", "." if inside else dir, "-strict-style", "-vet", fmt.tprintf("-out:%s", program))
    if startsServers(dir) { append(&command, fmt.tprintf("-define:ODIN_TEST_THREADS=%d", SERVER_TEST_THREADS)) }
    description: os.Process_Desc = {command = command[:], working_dir = dir if inside else ""}
    // the output goes to a file, not a pipe: on Windows a child started while another pipe is open inherits its handle, and the read of that pipe then ends only when this child ends too
    // (a fast package was reported as slow as the slowest one that ran beside it)
    log_name: string = fmt.tprintf("%s_test_run.log", flat)
    exit_code, captured, err := runToFile(description, log_name)
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    os.remove(program)
    if err != nil {
        fmt.sbprintfln(out, "FAIL %s: cannot start odin: %v", dir, err)
        return false
    }
    output: string = captured
    summary: string
    for line in strings.split_lines(output, context.temp_allocator) {
        if strings.has_prefix(line, "Finished ") { summary = strings.trim_space(line) }
    }
    // a package whose tests are all excluded on this platform (font: no arm64) has nothing to run here
    if summary == "" && strings.contains(output, "no procedures with @(test) attribute found") {
        fmt.sbprintfln(out, "ok   %-28s no tests on this platform (%.1f s)", dir, seconds)
        return true
    }
    // the runner can exit with 0 when a test failed: its summary line is the truth
    if exit_code == 0 && summary != "" && !strings.contains(summary, "failed") {
        fmt.sbprintfln(out, "ok   %-28s %s (%.1f s)", dir, summary if summary != "" else "no summary", seconds)
        skips^ = skipLines(dir, output, out)
        return true
    }
    fmt.sbprintfln(out, "FAIL %-28s %s (%.1f s)", dir, summary if summary != "" else "did not build or run", seconds)
    printed: int
    for line in strings.split_lines(output, context.temp_allocator) {
        text: string = strings.trim_right(line, "\r ")
        if text == "" || strings.contains(text, "[INFO ]") { continue }
        if !verbose && !interesting(text) { continue }
        fmt.sbprintfln(out, "     %s", text)
        printed += 1
        if !verbose && printed >= MAX_ERROR_LINES * 2 { fmt.sbprintln(out, "     ... (--verbose for everything)"); break }
    }
    skips^ = skipLines(dir, output, out)
    return false
}

SKIP_MARK :: "SKIPPED: "

// A test that returns without testing (a program or a setting that is missing) prints `SKIPPED: why`: a passing package would hide it. One line per reason, with how many tests
// said it; the number of them all.
skipLines :: proc(dir: string, output: string, out: ^strings.Builder) -> (total: int) {
    reasons: [dynamic]string
    counts: [dynamic]int
    reasons.allocator, counts.allocator = context.temp_allocator, context.temp_allocator
    rest: string = output
    for line in strings.split_lines_iterator(&rest) {
        at: int = strings.index(line, SKIP_MARK)
        if at < 0 { continue }
        reason: string = strings.trim_space(line[at + len(SKIP_MARK):])
        found: int = -1
        for known, i in reasons {
            if known == reason { found = i }
        }
        if found < 0 {
            found = len(reasons)
            append(&reasons, reason)
            append(&counts, 0)
        }
        counts[found] += 1
        total += 1
    }
    for reason, i in reasons {
        if counts[i] > 1 {
            fmt.sbprintfln(out, "skip %-28s %s (%d times)", dir, reason, counts[i])
        } else {
            fmt.sbprintfln(out, "skip %-28s %s", dir, reason)
        }
    }
    return
}

// The levels of the instruction set that a package that uses the `simd_dispatch` library is run at: the test program is built once and run once for each, with SIMD_LEVEL in its environment
LEVELS :: [?]string{"scalar", "sse2", "sse4.2", "avx", "avx2", "avx512"}

runLevels :: proc(dir: string, verbose: bool) -> bool {
    start: time.Tick = time.tick_now()
    program: string = workPath(fmt.tprintf("%s_levels.exe", baseName(dir)))
    build_code, build_output, build_err := runToFile({command = {"odin", "build", dir, "-build-mode:test", "-strict-style", "-vet", fmt.tprintf("-out:%s", program)}}, fmt.tprintf("levels_build_%s.log", baseName(dir)))
    if build_err != nil || build_code != 0 {
        fmt.printfln("FAIL %-28s levels: did not build", dir)
        if verbose { fmt.println(build_output) }
        return false
    }
    defer os.remove(program)
    environment: [dynamic]string
    current, environ_error := os.environ(context.allocator)
    if environ_error == nil {
        for entry in current { if !strings.has_prefix(entry, "SIMD_LEVEL=") { append(&environment, entry) } }
    }
    base: int = len(environment)
    names: [dynamic]string
    failed: [dynamic]string
    for level in LEVELS {
        resize(&environment, base)
        append(&environment, fmt.tprintf("SIMD_LEVEL=%s", level))
        exit_code, output, err := runToFile({command = {program}, env = environment[:]}, fmt.tprintf("levels_run_%s_%s.log", baseName(dir), level))
        summary: string
        for line in strings.split_lines(output, context.temp_allocator) {
            if strings.has_prefix(line, "Finished ") { summary = strings.trim_space(line) }
        }
        append(&names, level)
        if err != nil || exit_code != 0 || summary == "" || strings.contains(summary, "failed") { append(&failed, level) }
    }
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    if len(failed) == 0 {
        fmt.printfln("ok   %-28s at the levels %s (%.1f s)", dir, strings.join(names[:], ", ", context.temp_allocator), seconds)
        return true
    }
    fmt.printfln("FAIL %-28s at the levels %s (%.1f s)", dir, strings.join(failed[:], ", ", context.temp_allocator), seconds)
    return false
}

// Errors of the tests and of the compiler, and the names of the failed tests
interesting :: proc(line: string) -> bool {
    return strings.contains(line, "[ERROR]") || strings.contains(line, "Error:") || strings.contains(line, "Syntax Error") ||
        strings.has_prefix(line, " - ") || strings.contains(line, "failed") || strings.contains(line, "-define:ODIN_TEST_NAMES")
}

baseName :: proc(dir: string) -> string {
    slash: int = strings.last_index_byte(dir, '/')
    return dir[slash + 1:]
}

// The programs that write the stored pictures the browser checks compare with (`--update-goldens`): they build, drive a browser and write the golden
GOLDEN_UPDATES := [?]BrowserCheck{
    {"file_browser", {"odin", "run", "file_browser/demo_web/build_web", "--", "--drive", "chrome", "--update-golden"}, "", {}},
    {"sound_effects", {"odin", "run", "sound_effects/demo_web/build_web", "--", "--drive", "chrome", "--update-golden"}, "", {}},
    {"web_build demo", {"odin", "run", "demo_karl2d/build_web", "--", "--update-golden"}, "web_build", {}},
    {"youtube_shorts options", {"odin", "run", "youtube_shorts/tool", "--", "edge", "--drive", "edge", "--update-golden"}, "browser_extension", {}},
    {"demo pages", {"odin", "run", "demo_kit/tool/web", "--", "--update-golden"}, "", {}},
}

// The stored pictures the updates above write
GOLDEN_FILES :: [?]string{"file_browser/demo_web/golden/inverted.png", "sound_effects/demo_web/golden/dragged.png", "web_build/demo_karl2d/golden/page.png", "browser_extension/youtube_shorts/golden/options_start.png", "browser_extension/youtube_shorts/golden/options_changed.png", "demo_kit/web_golden/vector_font.png", "demo_kit/web_golden/first_person_controller.png", "demo_kit/web_golden/reports.png", "demo_kit/web_golden/tilemap.png"}

// Git lists a linked folder of a worktree (the `karl2d` junction, seen as a link) for the pattern `*.actual.png` too: removing that
// line deleted the link of every worktree after a captures run, so only a real picture path is removed.
isActualPicture :: proc(path: string) -> bool {
    return strings.has_suffix(path, ".actual.png")
}

// Run the capture tool for every library with `kit.Capture` steps (stored in `<lib>/demo_common/captures/{raylib,karl2d}`) on raylib and Karl2D: false when a picture
// changed, is new or a program failed (the lines say which; the current frame is saved as `<name>.actual.png`, git ignored, removed again here). `update` writes the
// current frames as the stored pictures instead. `libraries` limits the run to those (the captures tool takes the folder names). The windows open on the display of demo_kit/monitor.txt, as they always do. The arena of `spacetimedb` needs the server
// of `spacetimedb/tool/setup`. On Windows Karl2D draws with D3D11, so a second run draws its demos with GL (`--gl`: the pictures GL draws differently are in
// `captures/karl2d_gl`, an update writes only those, after the D3D11 run wrote the shared ones); elsewhere GL is Karl2D's own backend and the first run is it. The last runs draw the text from
// outlines, for the libraries that store pictures of it (`captures/raylib_slug`...): nobody ran them for months, and they were old and hid a fault.
runCaptures :: proc(update: bool, libraries: []string = nil) -> bool {
    passes: [dynamic]CapturePass
    append(&passes, CapturePass{"window captures", {"--karl2d"}, ""})
    when ODIN_OS == .Windows { append(&passes, CapturePass{"window captures Karl2D GL", {"--gl"}, ""}) }
    append(&passes, CapturePass{"window captures vector text (slug)", {"--karl2d", "--vector-text", "slug"}, "slug"})
    append(&passes, CapturePass{"window captures vector text (scanline)", {"--karl2d", "--vector-text", "scanline"}, "scanline"})
    clean: bool = true
    for pass in passes {
        if !runCapturePass(pass, update, libraries) { clean = false }
    }
    for path in gitLines({"git", "ls-files", "--others", "--ignored", "--exclude-standard", "--", "*.actual.png"}) {
        if isActualPicture(path) { os.remove(path) }
    }
    return clean
}

@(private = "file")
CapturePass :: struct {
    label: string,
    options: []string,      // of the captures tool
    vector_text: string,    // the method the text is drawn with, "": the text of the framework
}

// One run of the capture tool
@(private = "file")
runCapturePass :: proc(pass: CapturePass, update: bool, libraries: []string) -> bool {
    command: [dynamic]string
    append(&command, "odin", "run", "demo_kit/tool/captures", "--")
    append(&command, ..pass.options)
    // named libraries only (`--captures-only gaussian_splats`), else every library with Capture steps
    named: int
    for library in libraries {
        // a library that stores no pictures of vector text would get its first ones
        if pass.vector_text != "" && !os.is_directory(fmt.tprintf("%s/demo_common/captures/raylib_%s", library, pass.vector_text)) &&
            !os.is_directory(fmt.tprintf("%s/demo_common/captures/karl2d_%s", library, pass.vector_text)) { continue }
        append(&command, library)
        named += 1
    }
    if len(libraries) == 0 { append(&command, "--all") } else if named == 0 { return true }
    if update { append(&command, "--update", "--allow-new") }
    label: string = pass.label
    start: time.Tick = time.tick_now()
    exit_code, output, err := runToFile({command = command[:]}, fmt.tprintf("window_captures%s.log", "_gl" if pass.options[0] == "--gl" else fmt.tprintf("_%s", pass.vector_text) if pass.vector_text != "" else ""))
    if err != nil {
        fmt.printfln("FAIL %s: cannot start odin: %v", label, err)
        return false
    }
    // the tool's last words decide, not its exit code: the raylib programs also print a linker warning
    clean: bool
    for line in strings.split_lines(output, context.temp_allocator) {
        text: string = strings.trim_space(line)
        if text == "every picture is as stored" { clean = true }
        if strings.contains(text, " compared, ") || strings.has_prefix(text, "capture ") || strings.has_prefix(text, "captures: ") || strings.has_prefix(text, "and ") || strings.contains(text, "ERROR") && !strings.contains(text, "COMDAT") {
            fmt.printfln("     %s", text)
        }
    }
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    if clean {
        fmt.printfln("ok   %s (%.1f s)", label, seconds)
        return true
    }
    fmt.printfln("FAIL %s (%.1f s, exit code %d): look at the lines above, then --update-goldens", label, seconds, exit_code)
    return false
}

// Draw the pages again and say how much each stored picture would change; the stored files are put back. Exit code 0 when nothing differs by more than a pixel or two, 1 when a picture changed or an update failed
checkGoldens :: proc() -> int {
    old: [len(GOLDEN_FILES)][]u8
    for path, i in GOLDEN_FILES {
        data, error := os.read_entire_file(path, context.allocator)
        if error == nil { old[i] = data }
    }
    failed: bool
    for update in GOLDEN_UPDATES {
        if !runBrowserCheck(update.name, update.command, update.working_dir) { failed = true }
    }
    changed: bool
    if !runCaptures(update = false) { changed = true }
    for path, i in GOLDEN_FILES {
        fresh, error := os.read_entire_file(path, context.allocator)
        if error != nil { fmt.printfln("%-62s not written", path); failed = true; continue }
        if old[i] == nil {
            fmt.printfln("%-62s new picture", path)
            changed = true
            continue
        }
        share, comparable := pictureDifference(old[i], fresh)
        switch {
        case !comparable: fmt.printfln("%-62s changed (the size or the format differ)", path); changed = true
        case share > 0: fmt.printfln("%-62s %.2f%% of the pixels differ", path, share * 100); changed = true
        case: fmt.printfln("%-62s the same", path)
        }
        // the stored picture stays until --update-goldens
        if os.write_entire_file(path, old[i]) != nil { fmt.printfln("could not put %s back: restore it with git checkout", path); failed = true }
    }
    if changed { fmt.println("the stored pictures were not changed: --update-goldens writes the new ones") }
    return 1 if failed || changed else 0
}

// The share of pixels of two PNG files (8 bit, 3 or 4 channels) that differ in a color channel; not comparable when the sizes differ
pictureDifference :: proc(a, b: []u8) -> (share: f64, comparable: bool) {
    first, first_error := png.load_from_bytes(a, allocator = context.temp_allocator)
    second, second_error := png.load_from_bytes(b, allocator = context.temp_allocator)
    if first_error != nil || second_error != nil || first.depth != 8 || second.depth != 8 || first.channels < 3 || second.channels < 3 { return 0, false }
    if first.width != second.width || first.height != second.height { return 0, false }
    different: int
    for pixel in 0 ..< first.width * first.height {
        for channel in 0 ..< 3 {
            if first.pixels[pixel * first.channels + channel] != second.pixels[pixel * second.channels + channel] {
                different += 1
                break
            }
        }
    }
    return f64(different) / f64(first.width * first.height), true
}

// The checks that need a browser: a program that prints its verdict (see runBrowserCheck) and the packages whose change makes it worth running (the ones it is made of)
BrowserCheck :: struct {
    name: string,
    command: []string,
    working_dir: string,
    triggers: []string,
}

BROWSER_CHECKS := [?]BrowserCheck{
    {"simd kernels", {"odin", "run", "simd_dispatch/web_check/build_web", "--", "--headless"}, "", {"simd_dispatch"}},
    {"float bits in wasm", {"odin", "run", "peer_to_peer/float_check/web_check/build_web", "--", "--headless"}, "", {"peer_to_peer/float_check", "peer_to_peer/det_math"}},
    {"file_browser page", {"odin", "run", "file_browser/demo_web/build_web", "--", "--check"}, "", {"file_browser", "immediate_ui", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font", "demo_kit"}},
    // the click-through of the page (open, play, save, invert) in a real browser; they use the build of the check above
    {"file_browser chrome", {"odin", "run", "file_browser/demo_web/build_web", "--", "--no-build", "--drive", "chrome"}, "", {"file_browser", "immediate_ui", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font", "demo_kit"}},
    {"file_browser firefox", {"odin", "run", "file_browser/demo_web/build_web", "--", "--no-build", "--drive", "firefox"}, "", {"file_browser", "immediate_ui", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font", "demo_kit"}},
    // the damage volume slider of the sound effects page dragged with the mouse (DriverDrag), the volume read from what the program reports
    {"sound_effects page", {"odin", "run", "sound_effects/demo_web/build_web", "--", "--check"}, "", {"sound_effects", "demo_kit", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font"}},
    {"sound_effects chrome", {"odin", "run", "sound_effects/demo_web/build_web", "--", "--no-build", "--drive", "chrome"}, "", {"sound_effects", "demo_kit", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font"}},
    {"sound_effects firefox", {"odin", "run", "sound_effects/demo_web/build_web", "--", "--no-build", "--drive", "firefox"}, "", {"sound_effects", "demo_kit", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font"}},
    {"web_build page", {"odin", "run", "demo_karl2d/build_web", "--", "--check"}, "web_build", {"web_build", "web_file_server", "simd_dispatch", "vector_font", "demo_kit"}},
    // the splat demo page streams a chunk file with harmonics over range requests (the file is made by the check)
    {"gaussian_splats stream", {"odin", "run", "gaussian_splats/tool/web_stream"}, "", {"gaussian_splats", "demo_kit", "web_build", "web_file_server", "browser_automation", "simd_dispatch", "vector_font"}},
    // the open button of the meshoptimizer page: the chooser of the browser is answered with a model, the page has to show it
    {"meshoptimizer page chrome", {"odin", "run", "demo_kit/tool/web", "--", "meshoptimizer", "--chooser", "--browser", "chrome"}, "", {"meshoptimizer", "rendering", "gltf_models", "demo_kit", "file_browser", "immediate_ui", "web_build", "web_file_server", "browser_automation", "vector_font", "simd_dispatch"}},
    // the first screen of a few demo pages against stored pictures (demo_kit/web_golden)
    {"demo pages", {"odin", "run", "demo_kit/tool/web", "--", "--goldens"}, "", {"demo_kit", "web_build", "web_file_server", "browser_automation", "vector_font", "immediate_ui", "tilemap", "first_person_controller", "reports", "simd_dispatch"}},
    // the sample game of p2p: the page starts and draws its menu (its `--play` needs the internet and is run by hand)
    {"p2p page", {"odin", "run", "peer_to_peer/demo_karl2d/build_web", "--", "--check"}, "", {"peer_to_peer", "demo_kit", "web_build", "web_file_server", "binary_serialization"}},
    // the options page of the youtube_shorts extension, loaded as an extension page of Chrome (Extensions.loadUnpacked) and of Edge; the first builds the extension, so it takes a while
    {"youtube_shorts options", {"odin", "run", "youtube_shorts/tool", "--", "chrome", "--drive", "chrome"}, "browser_extension", {"browser_extension", "browser_automation", "web_build", "web_file_server", "demo_kit", "simd_dispatch", "vector_font"}},
    // the content script on a mock short (served from 127.0.0.1, the Odin background answers it): Chrome and Edge, they use the build of the check above
    {"youtube_shorts content", {"odin", "run", "youtube_shorts/tool", "--", "chrome", "--no-build", "--drive", "chrome", "--content"}, "browser_extension", {"browser_extension", "browser_automation", "web_build", "web_file_server", "demo_kit", "simd_dispatch", "vector_font"}},
    {"youtube_shorts content edge", {"odin", "run", "youtube_shorts/tool", "--", "edge", "--no-build", "--drive", "edge", "--content"}, "browser_extension", {"browser_extension", "browser_automation", "web_build", "web_file_server", "demo_kit", "simd_dispatch", "vector_font"}},
    // the GLSL ES shaders of noise compiled by WebGL 2 and compared with the CPU, in each browser (ANGLE refused what a desktop driver accepts)
    {"noise webgl chrome", {"odin", "run", "noise/tool/webgl_check", "--", "chrome"}, "", {"noise", "browser_automation"}},
    {"noise webgl edge", {"odin", "run", "noise/tool/webgl_check", "--", "edge"}, "", {"noise", "browser_automation"}},
    {"noise webgl firefox", {"odin", "run", "noise/tool/webgl_check", "--", "firefox"}, "", {"noise", "browser_automation"}},
    {"youtube_shorts edge", {"odin", "run", "youtube_shorts/tool", "--", "edge", "--no-build", "--drive", "edge"}, "browser_extension", {"browser_extension", "browser_automation", "web_build", "web_file_server", "demo_kit", "simd_dispatch", "vector_font"}},
}

// A check that runs in a browser: the program prints its verdict and exits 0 (passed), 1 (failed) or 3 (no browser on this machine: not a failure)
BrowserRun :: struct {
    order: []string,
    changed: []string,
    all: bool,
    failures: int,
}

runBrowserChecks :: proc(data: rawptr) {
    run_all: ^BrowserRun = cast(^BrowserRun)data
    for check in BROWSER_CHECKS {
        run: bool = run_all.all
        for dir in run_all.order {
            for trigger in check.triggers {
                if dir == trigger { run = true }
            }
        }
        if run {
            missing: string = browserCheckMissing(check.command, check.working_dir)
            // a slim worktree lacks the folders of libraries the task does not touch: their checks run on main after the merge
            if missing != "" { fmt.printfln("skip browser %s: %s is not checked out", check.name, missing); continue }
        }
        if run && !runBrowserCheck(check.name, check.command, check.working_dir) { run_all.failures += 1 }
    }
    runPageScripts(run_all)
}

// The folder a browser check needs that this checkout lacks, "" when it is all there: the program (`odin run <folder>`) and the library a page tool is asked about (`demo_kit/tool/web -- <library>`).
browserCheckMissing :: proc(command: []string, working_dir: string) -> string {
    if len(command) < 3 || command[0] != "odin" || command[1] != "run" { return "" }
    program: string = command[2] if working_dir == "" else fmt.tprintf("%s/%s", working_dir, command[2])
    if !os.exists(program) { return program }
    // the golden check builds the pages of PICTURED (demo_kit/tool/web/main.odin): one missing library stops it
    if slice.contains(command, "--goldens") {
        for library in ([?]string{"vector_font", "first_person_controller", "reports", "tilemap"}) {
            if !os.exists(library) { return library }
        }
    }
    for argument, at in command[3:] {
        if argument == "--" && at + 1 < len(command[3:]) {
            library: string = command[3:][at + 1]
            if !strings.has_prefix(library, "-") && !os.exists(library) { return library }
            break
        }
    }
    return ""
}

// A check that builds and loads a page is long and prints nothing while it runs: a thread says "still running" every QUIET_SECONDS
Watch :: struct {
    name: string,
    start: time.Tick,
    done: bool,     // atomic
}

watchCheck :: proc(data: rawptr) {
    watch: ^Watch = cast(^Watch)data
    waited: f64
    for !sync.atomic_load(&watch.done) {
        time.sleep(500 * time.Millisecond)
        waited += 0.5
        if waited >= QUIET_SECONDS && !sync.atomic_load(&watch.done) {
            waited = 0
            fmt.printfln("  ... still running: browser %s (%.0f s)", watch.name, time.duration_seconds(time.tick_since(watch.start)))
        }
    }
}

runBrowserCheck :: proc(name: string, command: []string, working_dir: string) -> bool {
    start: time.Tick = time.tick_now()
    note: string
    watch: Watch = {name = name, start = start}
    watcher: ^thread.Thread = thread.create_and_start_with_data(&watch, watchCheck)
    // The output goes to a file, not a pipe (see runPackage): a random play program started beside this check inherited the pipe and held its read open until it ended,
    // so a check of 8 s was reported as 190 s.
    // a nested library (`scripts particles/particles_gpu_3d`) has slashes in its name: the log of a folder that does not exist failed to start
    flat, _ := strings.replace_all(name, " ", "_", context.temp_allocator)
    flat, _ = strings.replace_all(flat, "/", "_", context.temp_allocator)
    flat, _ = strings.replace_all(flat, "\\", "_", context.temp_allocator)
    log_name: string = fmt.tprintf("%s_browser_check.log", flat)
    // the pages and extensions it builds go into this run's folder (web_build WEB_BUILD_OUT), not beside their sources where another run builds the same
    description: os.Process_Desc = {command = command, working_dir = working_dir, env = environmentWith("WEB_BUILD_OUT", workPath("web"))}
    exit_code, captured, err := runToFile(description, log_name)
    // A browser that did not come up in time (a loaded machine) says nothing about the page: once more. The drive programs print "<browser> did not start: <why>".
    if err == nil && exit_code != 0 && exit_code != 3 && strings.contains(captured, " did not start: ") {
        note = ", second try: the browser did not start the first time"
        exit_code, captured, err = runToFile(description, log_name)
    }
    sync.atomic_store(&watch.done, true)
    thread.join(watcher)
    thread.destroy(watcher)
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    if err != nil {
        fmt.printfln("FAIL browser %s: cannot start odin: %v", name, err)
        return false
    }
    verdict: string
    for line in strings.split_lines(captured, context.temp_allocator) {
        text: string = strings.trim_space(line)
        if text != "" && !strings.has_prefix(text, "Done:") { verdict = text }
    }
    switch exit_code {
    case 0: fmt.printfln("ok   browser %-21s %s (%.1f s%s)", name, verdict, seconds, note)
    case 3: fmt.printfln("skip browser %-21s %s", name, verdict)
    case:
        fmt.printfln("FAIL browser %-21s %s (%.1f s%s)", name, verdict if verdict != "" else "did not build or run", seconds, note)
        // the verdict is the last line; what failed is above it (a page that did not build, the report of a failed script)
        for line in strings.split_lines(captured, context.temp_allocator) {
            text: string = strings.trim_space(line)
            if text != verdict && (strings.has_prefix(text, "FAIL") || strings.contains(text, "[DEMO TEST]")) { fmt.printfln("     %s", text) }
        }
        return false
    }
    return true
}

@(test)
test_markdown_selects_no_package :: proc(t: ^testing.T) {
    testing.expect(t, isDocumentation("tilemap/README.md"))
    testing.expect(t, isDocumentation("tilemap/README.MD"))
    testing.expect(t, isDocumentation("AGENTS.md"))
    testing.expect(t, !isDocumentation("tilemap/tilemap.odin"))
    testing.expect(t, !isDocumentation("tilemap/demo_common/captures/karl2d/a.png"))
    testing.expect(t, !isDocumentation("tilemap/notes.md.odin"))
}

@(test)
test_a_test_that_builds_a_package_runs_when_it_changes :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator        // nothing here is kept
    library: Package = {dir = "lib"}
    example: Package = {dir = "lib/example"}
    append(&example.imports, "lib")
    checks: Package = {dir = "lib/example/checks"}
    scanCovers(&checks, `build, _ := os.process_exec({command = {"odin", "build", #directory + "..", "-build-mode:dll"}}, context.temp_allocator)`)
    scanCovers(&checks, `// tool/test: covers "../.."`)
    scanCovers(&checks, `text: string = "../nothing"`)
    testing.expect_value(t, len(checks.covers), 2)
    testing.expect_value(t, checks.covers[0], "lib/example")
    testing.expect_value(t, checks.covers[1], "lib")
    packages: map[string]^Package
    for package_made in ([]^Package{&library, &example, &checks}) { packages[package_made.dir] = package_made }
    for name in ([]string{"lib", "lib/example"}) {
        changed: map[string]bool
        changed[name] = true
        testing.expectf(t, "lib/example/checks" in withDependents(packages, &changed, true), "direct, %s changed", name)
        testing.expectf(t, "lib/example/checks" in withDependents(packages, &changed, false), "%s changed", name)
    }
    changed: map[string]bool
    changed["lib"] = true
    testing.expect(t, "lib/example" not_in withDependents(packages, &changed, true), "direct leaves out what imports")
    // only the test files of lib changed: lib and what covers it run, what imports it does not
    quiet: map[string]bool
    quiet["lib"] = true
    quiet_result: map[string]bool = withDependents(packages, &changed, false, quiet)
    testing.expect(t, "lib" in quiet_result)
    testing.expect(t, "lib/example" not_in quiet_result, "a change of test files does not reach what imports the package")
    testing.expect(t, "lib/example/checks" in quiet_result, "what builds the package still runs")
    free_all(context.temp_allocator)
}

@(test)
test_only_test_files_are_quiet :: proc(t: ^testing.T) {
    testing.expect(t, isTestFile("peer_to_peer/block_sync/block_sync_test.odin"))
    testing.expect(t, !isTestFile("peer_to_peer/block_sync/block_sync.odin"))
    testing.expect(t, !isTestFile("peer_to_peer/block_sync/test_data.png"))
}

@(test)
test_skipped_tests_are_told :: proc(t: ^testing.T) {
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    total: int = skipLines("lib", "ok\nSKIPPED: no godot\r\n[INFO ] x\nSKIPPED: set LIVE=1\nSKIPPED: no godot\n", &out)
    testing.expect_value(t, total, 3)
    text: string = strings.to_string(out)
    testing.expect(t, strings.contains(text, "no godot (2 times)\n"))
    testing.expect(t, strings.has_suffix(text, "set LIVE=1\n"))
}

@(test)
test_a_package_that_imports_karl2d_is_selected_by_a_pin_move :: proc(t: ^testing.T) {
    direct: Package = {dir = "a/glue_karl2d"}
    append(&direct.imports, "..", "karl2d")
    inner: Package = {dir = "b"}
    append(&inner.imports, "karl2d/render3d")
    none: Package = {dir = "c"}
    append(&none.imports, "karl2d_tools")
    defer { delete(direct.imports); delete(inner.imports); delete(none.imports) }
    testing.expect(t, importsKarl2d(&direct))
    testing.expect(t, importsKarl2d(&inner))
    testing.expect(t, !importsKarl2d(&none))
}

@(test)
test_the_capture_cleanup_keeps_a_linked_folder :: proc(t: ^testing.T) {
    testing.expect(t, isActualPicture("tilemap/demo_common/captures/karl2d/a.actual.png"))
    testing.expect(t, !isActualPicture("karl2d/"))
    testing.expect(t, !isActualPicture("karl2d"))
}

@(test)
test_a_browser_check_of_a_folder_that_is_not_checked_out_is_skipped :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    defer free_all(context.temp_allocator)
    testing.expect(t, browserCheckMissing({"odin", "run", "no_such_library/demo_web/build_web", "--", "--check"}, "") == "no_such_library/demo_web/build_web")
    testing.expect(t, browserCheckMissing({"odin", "run", "tool/test", "--", "no_such_library"}, "") == "no_such_library")
    testing.expect(t, browserCheckMissing({"odin", "run", "tool/test", "--", "--flag"}, "") == "")
    testing.expect(t, browserCheckMissing({"echo"}, "") == "")
}

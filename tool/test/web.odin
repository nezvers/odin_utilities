// The guard of the web builds. `web_packages.txt` lists the packages that build for js_wasm32; every run checks the listed ones among the selected
// packages, so a change that takes one out of the web (an `@(test)` or `core:testing` in a source file, `core:os`, a test file without `#+build !js`)
// fails here and not in the next web game that imports it. `--update-web` writes the list again after an intended change.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"

WEB_LIST :: "tool/test/web_packages.txt"
WEB_JOBS :: 8
WEB_ERROR_LINES :: 4

WebCheck :: struct {
    dirs: []string,
    built: []bool,
    errors: []string,
    next: int,
}

webWorker :: proc(data: rawptr) {
    check: ^WebCheck = cast(^WebCheck)data
    for {
        index: int = sync.atomic_add(&check.next, 1)
        if index >= len(check.dirs) { return }
        // no -vet: a library checked alone has generic procedures nothing instantiates, and their imports would count as unused
        exit_code, output, err := runToFile({command = {"odin", "check", check.dirs[index], "-target:js_wasm32", "-no-entry-point"}}, fmt.aprintf("web_check_%d.log", index))
        check.built[index] = err == nil && exit_code == 0
        if !check.built[index] { check.errors[index] = output if err == nil else fmt.aprintf("cannot start odin: %v", err) }
    }
}

webBuild :: proc(dirs: []string) -> (check: ^WebCheck) {
    check = new(WebCheck)
    check.dirs, check.built, check.errors = dirs, make([]bool, len(dirs)), make([]string, len(dirs))
    workers: [dynamic]^thread.Thread
    for _ in 0 ..< min(WEB_JOBS, len(dirs)) {
        append(&workers, thread.create_and_start_with_data(check, webWorker))
    }
    for worker in workers { thread.join(worker); thread.destroy(worker) }
    for i in 0 ..< len(dirs) { os.remove(workPath(fmt.tprintf("web_check_%d.log", i))) }       // see runAll: an inherited handle can keep one
    return
}

webListRead :: proc() -> (list: map[string]bool) {
    data, err := os.read_entire_file(WEB_LIST, context.allocator)
    if err != nil { return }
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        trimmed: string = strings.trim_space(line)
        if trimmed != "" && trimmed[0] != '#' { list[trimmed] = true }
    }
    return
}

// The Karl2D checkout is not part of the repository: without it what imports it cannot be judged
needsMissingKarl2d :: proc(packages: map[string]^Package, dir: string, seen: ^map[string]bool) -> bool {
    if dir == "karl2d" || strings.has_prefix(dir, "karl2d/") { return true }
    if dir in seen^ { return false }
    seen^[dir] = true
    found := packages[dir] or_else nil
    if found == nil { return false }
    for imported in found.imports {
        if needsMissingKarl2d(packages, imported, seen) { return true }
    }
    return false
}

// `selected`: the packages of this run. Returns false when a listed one does not build for the web any more.
// Programs and raylib demos pass `odin check -target:js_wasm32` only because their web build is vacuous (no entry point is checked, raylib is not linked):
// a guard on them says nothing, so the list and its "not guarded" notes leave them out. Karl2D demos and glue are real web code and stay.
webVacuous :: proc(dir: string) -> bool {
    if strings.has_prefix(dir, "tool/") || strings.contains(dir, "/tool/") { return true }
    // a program for the desktop: it opens folders and starts a compiler
    if dir == "immediate_ui/ui_editor" || strings.has_prefix(dir, "immediate_ui/ui_editor/") { return true }
    return strings.has_suffix(dir, "/demo_raylib") || strings.has_suffix(dir, "/host_raylib")
}

webGuard :: proc(packages: map[string]^Package, selected: []string, all: bool) -> bool {
    list: map[string]bool = webListRead()
    if len(list) == 0 { return true }
    ok: bool = true
    if all {
        for dir in list {
            if dir not_in packages {
                fmt.printfln("FAIL web %s: listed in %s, but there is no such package (--update-web writes the list again)", dir, WEB_LIST)
                ok = false
            }
        }
    }
    have_karl2d: bool = os.exists("karl2d")
    wanted: [dynamic]string
    skipped_count: int
    for dir in selected {
        seen: map[string]bool
        if !have_karl2d && needsMissingKarl2d(packages, dir, &seen) {
            skipped_count += 1
            continue
        }
        append(&wanted, dir)
    }
    slice.sort(wanted[:])
    check: ^WebCheck = webBuild(wanted[:])
    listed: int
    for dir, i in check.dirs {
        switch {
        case dir in list && check.built[i]:
            listed += 1
        case dir in list:
            ok = false
            fmt.printfln("FAIL web %s: no longer builds for js_wasm32", dir)
            printed: int
            text: string = check.errors[i]
            for line in strings.split_lines_iterator(&text) {
                if !strings.contains(line, "Error") { continue }
                fmt.printfln("     %s", strings.trim_right(line, " "))
                printed += 1
                if printed >= WEB_ERROR_LINES { break }
            }
            fmt.println("     (tests of code that builds for the web go in <file>_test.odin with `#+build !js`: core:testing needs core:os)")
        case check.built[i] && !webVacuous(dir):
            fmt.printfln("note web %s builds for js_wasm32 and is not guarded: `odin run tool/test -- --update-web`", dir)
        }
    }
    if listed > 0 { fmt.printfln("ok   web: %d packages build for js_wasm32", listed) }
    if skipped_count > 0 { fmt.printfln("skip web: %d packages need the karl2d checkout, which is not here", skipped_count) }
    return ok
}

webUpdate :: proc(packages: map[string]^Package) {
    if !os.exists("karl2d") { fail("--update-web needs the karl2d checkout: what imports it would drop off the list") }
    dirs: [dynamic]string
    for dir in packages { append(&dirs, dir) }
    slice.sort(dirs[:])
    old: map[string]bool = webListRead()
    check: ^WebCheck = webBuild(dirs[:])
    out: strings.Builder
    strings.write_string(&out, "# Packages that build for js_wasm32, checked by tool/test. Written by `odin run tool/test -- --update-web`.\n")
    count, added, removed: int
    for dir, i in check.dirs {
        if check.built[i] && !webVacuous(dir) {
            count += 1
            strings.write_string(&out, dir)
            strings.write_byte(&out, '\n')
            if dir not_in old { added += 1; fmt.println("+", dir) }
        } else if dir in old {
            removed += 1
            fmt.println("-", dir)
        }
    }
    if err := os.write_entire_file(WEB_LIST, transmute([]u8)strings.to_string(out)); err != nil { fail(fmt.tprintf("cannot write %s: %v", WEB_LIST, err)) }
    fmt.printfln("%s: %d packages (%d added, %d removed)", WEB_LIST, count, added, removed)
}

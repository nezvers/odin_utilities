// Plays every demo with random input, headless, and reports the ones that crash: no script and no other work per demo.
//
//     odin run tool/random                        (in demo_kit) every demo that is safe to play at random, one seed each
//     odin run tool/random -- tilemap timer       only these libraries
//     odin run tool/random -- --seeds 20          twenty seeds each
//     odin run tool/random -- --seed 7 tilemap    this seed (what a failure says)
//     odin run tool/random -- --frames 3000       longer runs (1200 frames are 20 seconds of a demo)
//
// A demo that needs a framework adapter has `HeadlessSetup :: proc()` in its demo_common.
//
// Headless: no window opens, nothing is heard, the clipboard is a variable. A demo whose library, or anything it imports, can remove or write files, start
// programs or use the network is left out and named: random keys and clicks could use that. A failure is a panic, an assertion, a bad index or a free of
// what was not allocated; what a demo should show is not known to random input (that is what Always and Never in a script are for).
//
// It writes a small program per library into random_demos/ (git ignored) and runs it.
package random_demos_tool

import "core:fmt"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"

HOSTS :: "random_demos"

// What makes a demo not safe to play at random, as the source says it
RISKS :: [?]string{"os.remove", "os.rename", "os.write_entire_file", "os.create(", "os.make_directory", "os.process_", "os.open(", "os.change_directory", "net.dial", "net.listen", "net.send", "net.create_socket", "net.make_bound"}

HOST :: `// Written by demo_kit/tool/random
package main

import "core:os"
import "core:strconv"
import demo_common "../../LIBRARY/demo_common"
import kit "../../demo_kit"

main :: proc() {
    seed, _ := strconv.parse_u64(os.args[1])
    seeds, _ := strconv.parse_uint(os.args[2])
    frames, _ := strconv.parse_uint(os.args[3])
SETUP    if !kit.RunRandom(demo_common.demos[:], seed, int(seeds), u32(frames)) { os.exit(1) }
}
`

main :: proc() {
    first_seed: u64 = 1
    seeds: uint = 1
    frames: uint = 1200
    wanted: [dynamic]string
    arguments: []string = os.args[1:]
    for i := 0; i < len(arguments); i += 1 {
        value: ^uint
        switch arguments[i] {
        case "--seeds": value = &seeds
        case "--frames": value = &frames
        case "--seed":
            i += 1
            number, ok := strconv.parse_u64(arguments[i] if i < len(arguments) else "")
            if !ok { usage() }
            first_seed = number
            continue
        case:
            if strings.has_prefix(arguments[i], "-") { usage() }
            append(&wanted, arguments[i])
            continue
        }
        i += 1
        number, ok := strconv.parse_uint(arguments[i] if i < len(arguments) else "")
        if !ok { usage() }
        value^ = number
    }
    if err := os.set_working_directory(#directory + "../../.."); err != nil {       // odin_utilities, wherever it was started
        fmt.println("cannot go to odin_utilities:", err)
        os.exit(1)
    }

    libraries: [dynamic]string
    findLibraries(".", 1, &libraries)
    slice.sort(libraries[:])
    for name in wanted {
        if !slice.contains(libraries[:], name) {
            fmt.printfln("no demos in %q", name)
            os.exit(1)
        }
    }

    failed, played: int
    for library in libraries {
        if len(wanted) > 0 && !slice.contains(wanted[:], library) { continue }
        visited: map[string]bool
        if package_path, risk := reaches(fmt.aprintf("%s/demo_common", library), &visited); risk != "" {
            fmt.printfln("skip %-24s %s has %s", library, package_path, risk)
            continue
        }
        played += 1
        if !play(library, first_seed, seeds, frames) { failed += 1 }
        free_all(context.temp_allocator)
    }
    if failed > 0 {
        fmt.printfln("FAILED: %d of %d libraries", failed, played)
        os.exit(1)
    }
    fmt.printfln("passed: %d of %d libraries, %d seed(s) from %d, %d frames each", played, played, seeds, first_seed, frames)
}

usage :: proc() -> ! {
    fmt.println("usage: odin run tool/random -- [--seeds N] [--seed S] [--frames F] [library...]")
    os.exit(1)
}

// The folders with a demo_common, also one folder down (spacetimedb/arena). A template does not build where it is.
findLibraries :: proc(folder: string, deeper: int, libraries: ^[dynamic]string) {
    entries, read_error := os.read_all_directory_by_path(folder, context.allocator)
    if read_error != nil { return }
    for entry in entries {
        if entry.type != .Directory || strings.has_prefix(entry.name, ".") { continue }
        switch entry.name {
        case "templates", "references", "karl2d", "web_demos", HOSTS: continue
        }
        path: string = strings.clone(entry.name) if folder == "." else fmt.aprintf("%s/%s", folder, entry.name)
        if os.is_directory(fmt.tprintf("%s/demo_common", path)) {
            append(libraries, path)
        } else if deeper > 0 {
            findLibraries(path, deeper - 1, libraries)
        }
    }
}

// The first package among `folder` and what it imports by path that has one of RISKS outside of its tests. The kit is left out (it writes only what the environment
// asks for), Karl2D too (not ours, and a headless run opens nothing of it).
reaches :: proc(folder: string, visited: ^map[string]bool) -> (package_path: string, risk: string) {
    if folder in visited || folder == "demo_kit" || strings.has_suffix(folder, "karl2d") && !strings.has_suffix(folder, "glue_karl2d") { return }
    visited[strings.clone(folder)] = true
    entries, read_error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if read_error != nil { return }
    for entry in entries {
        if !strings.has_suffix(entry.name, ".odin") || strings.has_suffix(entry.name, "_test.odin") { continue }
        data, err := os.read_entire_file(fmt.tprintf("%s/%s", folder, entry.name), context.allocator)
        if err != nil { continue }
        source: string = string(data)
        if tests := strings.index(source, "@(test)"); tests >= 0 { source = source[:tests] }
        for word in RISKS {
            if strings.contains(source, word) { return folder, word }
        }
        rest: string = source
        for line in strings.split_lines_iterator(&rest) {
            text: string = strings.trim_space(line)
            if !strings.has_prefix(text, "import ") { continue }
            open: int = strings.index_byte(text, '"')
            if open < 0 { continue }
            path: string = text[open + 1:]
            path = path[:max(strings.index_byte(path, '"'), 0)]
            if strings.contains(path, ":") { continue }      // core:, vendor:
            if package_path, risk = reaches(slashpath.join({folder, path}), visited); risk != "" { return }
        }
    }
    return
}

// A demo that needs something its framework gives it (an adapter) has `HeadlessSetup :: proc()` in demo_common for a run without one
hasSetup :: proc(library: string) -> bool {
    entries, read_error := os.read_all_directory_by_path(fmt.tprintf("%s/demo_common", library), context.temp_allocator)
    if read_error != nil { return false }
    for entry in entries {
        data, err := os.read_entire_file(fmt.tprintf("%s/demo_common/%s", library, entry.name), context.temp_allocator)
        if err == nil && strings.contains(string(data), "HeadlessSetup :: proc") { return true }
    }
    return false
}

play :: proc(library: string, seed: u64, seeds: uint, frames: uint) -> bool {
    name, _ := strings.replace_all(library, "/", "_", context.temp_allocator)
    host: string = fmt.tprintf("%s/%s", HOSTS, name)
    if err := os.make_directory_all(host); err != nil && !os.is_directory(host) {
        fmt.printfln("FAIL %-24s cannot make %s: %v", library, host, err)
        return false
    }
    // the host is two folders down whatever the depth of the library
    source, _ := strings.replace_all(HOST, "LIBRARY", library, context.temp_allocator)      // (fmt would read the braces of the program)
    source, _ = strings.replace_all(source, "SETUP", "    demo_common.HeadlessSetup()\n" if hasSetup(library) else "", context.temp_allocator)
    if err := os.write_entire_file(fmt.tprintf("%s/main.odin", host), source); err != nil {
        fmt.printfln("FAIL %-24s cannot write the host: %v", library, err)
        return false
    }
    here, _ := os.get_working_directory(context.temp_allocator)
    command: []string = {
        "odin", "run", fmt.tprintf("%s/%s", here, host), fmt.tprintf("-out:%s/%s/random.exe", here, host), "--",
        fmt.tprintf("%d", seed), fmt.tprintf("%d", seeds), fmt.tprintf("%d", frames),
    }
    start: time.Tick = time.tick_now()
    // in the library's folder, where a demo finds the files it loads by a relative path
    state, stdout, stderr, err := os.process_exec({command = command, working_dir = library}, context.allocator)
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    if err != nil {
        fmt.printfln("FAIL %-24s cannot start odin: %v", library, err)
        return false
    }
    runs: int = strings.count(string(stdout), "[DEMO RANDOM]")
    if state.exit_code == 0 && runs > 0 {
        fmt.printfln("ok   %-24s %d runs (%.1f s)", library, runs, seconds)
        return true
    }
    fmt.printfln("FAIL %-24s exit code %d (%.1f s)", library, state.exit_code, seconds)
    // the last run that started, and what the program said then
    lines: []string = strings.split_lines(strings.trim_space(strings.concatenate({string(stdout), "\n", string(stderr)})), context.allocator)
    shown: int
    last: string
    for line in lines {
        if strings.has_prefix(line, "[DEMO RANDOM]") {
            last = line
        } else if shown < 12 && line != "" && !strings.contains(line, "COMDAT") {
            if last != "" {
                fmt.printfln("     %s", last)
                last = ""
            }
            fmt.printfln("     %s", line)
            shown += 1
        }
    }
    if last != "" { fmt.printfln("     %s", last) }
    return false
}

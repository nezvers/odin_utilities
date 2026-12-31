// Plays every demo with random input, headless, and reports the ones that crash: no script and no other work per demo.
//
//     odin run tool/random                        (in demo_kit) every demo that is safe to play at random, one seed each
//     odin run tool/random -- tilemap timer       only these libraries
//     odin run tool/random -- --seeds 20          twenty seeds each
//     odin run tool/random -- --seed 7 tilemap    this seed (what a failure says)
//     odin run tool/random -- --jobs 2            at most two processes at a time (else one for every core but two)
//     odin run tool/random -- --frames 3000       longer runs (1200 frames are 20 seconds of a demo)
//     odin run tool/random -- --events tilemap    also lists the events (kit.Emit) that the demo's script makes happen and no seed did: what random play does not reach
//
// A library may name one package whose file calls it has made harmless, in its demo_common: `RANDOM_ALLOWS :: "immediate_ui/default_style"`, with a comment that says
// why. Everything else it imports is looked at as before.
//
// A demo that needs a framework adapter has `HeadlessSetup :: proc()` in its demo_common.
//
// Headless: no window opens, nothing is heard, the clipboard is a variable. A demo whose library, or anything it imports, can remove or write files, start
// programs or use the network is left out and named: random keys and clicks could use that. A failure is a panic, an assertion, a bad index or a free of
// what was not allocated; what a demo should show is not known to random input (that is what Always and Never in a script are for).
//
// It writes a small program per library into random_demos/ (git ignored; `--work <folder>` puts them elsewhere, so that two runs at once do not build over
// each other's programs), builds it once and runs its seeds beside each other: they have nothing to do with each other, and a demo with much to draw takes a
// second for one. The programs import through the collection `utilities` (odin_utilities), so they can be built in any folder.
package random_demos_tool

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import pcap "../../../process_capture"

HOSTS :: "random_demos"

// What makes a demo not safe to play at random, as the source says it
RISKS :: [?]string{"os.remove", "os.rename", "os.write_entire_file", "os.create(", "os.make_directory", "os.process_", "os.open(", "os.change_directory", "net.dial", "net.listen", "net.send", "net.create_socket", "net.make_bound"}

HOST :: `// Written by demo_kit/tool/random
package main

import "core:os"
import "core:strconv"
import demo_common "utilities:LIBRARY/demo_common"
import kit "utilities:demo_kit"

main :: proc() {
    seed, _ := strconv.parse_u64(os.args[1])
    seeds, _ := strconv.parse_uint(os.args[2])
    frames, _ := strconv.parse_uint(os.args[3])
SETUP    if seeds == 0 { kit.PrintScriptEvents(demo_common.demos[:]); return }
    if !kit.RunRandom(demo_common.demos[:], seed, int(seeds), u32(frames)) { os.exit(1) }
}
`

main :: proc() {
    first_seed: u64 = 1
    seeds: uint = 1
    frames: uint = 1200
    jobs: uint = uint(max(os.get_processor_core_count() - 2, 1))
    events: bool
    work: string
    wanted: [dynamic]string
    arguments: []string = os.args[1:]
    for i := 0; i < len(arguments); i += 1 {
        value: ^uint
        switch arguments[i] {
        case "--events":
            events = true
            continue
        case "--work":
            i += 1
            if i >= len(arguments) { usage() }
            work = arguments[i]
            continue
        case "--seeds": value = &seeds
        case "--frames": value = &frames
        case "--jobs": value = &jobs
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
    if work != "" && !filepath.is_abs(work) {
        started, _ := os.get_working_directory(context.allocator)
        work, _ = filepath.join({started, work}, context.allocator)      // the folder is named from where the tool was started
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

    played: [dynamic]^Library
    for name in libraries {
        if len(wanted) > 0 && !slice.contains(wanted[:], name) { continue }
        visited: map[string]bool
        folder: string = fmt.aprintf("%s/demo_common", name)
        if package_path, risk := reaches(folder, allowed(folder), &visited); risk != "" {
            fmt.printfln("skip %-24s %s has %s", name, package_path, risk)
            continue
        }
        library: ^Library = new(Library)
        library.name = name
        append(&played, library)
    }
    failed: int = playAll(played[:], first_seed, seeds, frames, max(jobs, 1), events, work)
    if failed > 0 {
        fmt.printfln("FAILED: %d of %d libraries", failed, len(played))
        os.exit(1)
    }
    fmt.printfln("passed: %d of %d libraries, %d seed(s) from %d, %d frames each", len(played), len(played), seeds, first_seed, frames)
}

usage :: proc() -> ! {
    fmt.println("usage: odin run tool/random -- [--seeds N] [--seed S] [--frames F] [--jobs J] [--events] [--work folder] [library...]")
    os.exit(1)
}

// The folders with a demo_common, also one folder down (spacetimedb/arena). A template does not build where it is.
findLibraries :: proc(folder: string, deeper: int, libraries: ^[dynamic]string) {
    entries, read_error := os.read_all_directory_by_path(folder, context.allocator)
    if read_error != nil { return }
    for entry in entries {
        if entry.type != .Directory || strings.has_prefix(entry.name, ".") { continue }
        switch entry.name {
        case "references", "karl2d", "web_demos", HOSTS: continue
        }
        path: string = strings.clone(entry.name) if folder == "." else fmt.aprintf("%s/%s", folder, entry.name)
        if os.is_directory(fmt.tprintf("%s/demo_common", path)) {
            append(libraries, path)
        }
        // a library with demos can hold another one (immediate_ui/ui_editor)
        if deeper > 0 { findLibraries(path, deeper - 1, libraries) }
    }
}

// The first package among `folder` and what it imports by path that has one of RISKS outside of its tests. The kit is left out (it writes only what the environment
// asks for), Karl2D too (not ours, and a headless run opens nothing of it).
reaches :: proc(folder: string, allows: string, visited: ^map[string]bool) -> (package_path: string, risk: string) {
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
            if folder != allows && strings.contains(source, word) { return folder, word }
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
            if package_path, risk = reaches(slashpath.join({folder, path}), allows, visited); risk != "" { return }
        }
    }
    return
}

// The package named by `RANDOM_ALLOWS :: "..."` in the demo_common
allowed :: proc(folder: string) -> string {
    entries, read_error := os.read_all_directory_by_path(folder, context.temp_allocator)
    if read_error != nil { return "" }
    for entry in entries {
        data, err := os.read_entire_file(fmt.tprintf("%s/%s", folder, entry.name), context.allocator)
        if err != nil { continue }
        source: string = string(data)
        at: int = strings.index(source, "\nRANDOM_ALLOWS :: \"")
        if at < 0 { continue }
        value: string = source[at + len("\nRANDOM_ALLOWS :: \""):]
        return value[:max(strings.index_byte(value, '"'), 0)]
    }
    return ""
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

Library :: struct {
    name: string,
    host: string,               // the folder of its program, a full path
    left: uint,                 // seeds that have not ended
    runs: int,
    start: time.Tick,
    failed: bool,               // the first failure is printed, the seeds after it are not started
    known: [dynamic]string,     // --events: "<demo>\t<event>" of the script run, and of the random runs
    seen: map[string]bool,
}

// One process: the build of a host, or one seed of it
Job :: struct {
    library: ^Library,
    build: bool,
    script: bool,               // --events: the run of the demo's own scripts
    seed: u64,
    process: os.Process,
    log: string,
}

// How many seeds make an optimized build of a host worth its time (it keeps its bounds checks and asserts)
OPTIMIZE_FROM :: 4

// Builds every host and runs its seeds, `jobs` processes at a time. Returns how many libraries failed.
playAll :: proc(libraries: []^Library, first_seed: u64, seeds: uint, frames: uint, jobs: uint, events: bool, work: string) -> (failed: int) {
    missed, known: int
    here, _ := os.get_working_directory(context.allocator)
    hosts: string = work if work != "" else fmt.aprintf("%s/%s", here, HOSTS)
    waiting: [dynamic]Job
    running: [dynamic]Job
    for library in libraries { append(&waiting, Job{library = library, build = true}) }
    for len(waiting) > 0 || len(running) > 0 {
        for len(running) < int(jobs) && len(waiting) > 0 {
            job: Job = pop_front(&waiting)
            if job.library.failed { continue }
            if !start(&job, here, hosts, seeds, frames) {
                job.library.failed = true
                failed += 1
                continue
            }
            append(&running, job)
        }
        time.sleep(10 * time.Millisecond)
        for i := 0; i < len(running); {
            job: Job = running[i]
            state, err := os.process_wait(job.process, 0)
            if err == os.General_Error.Timeout { i += 1; continue }
            unordered_remove(&running, i)
            library: ^Library = job.library
            data, _ := os.read_entire_file(job.log, context.allocator)
            os.remove(job.log)
            output: string = string(data)
            ran: int = strings.count(output, "[DEMO RANDOM]")
            // the script run is only asked what happens in it: a check that fails there is for the tests of the library to say
            if err != nil || (!job.script && (state.exit_code != 0 || (!job.build && ran == 0))) {
                if !library.failed {
                    report(library, job, state.exit_code, output)
                    if !job.build && !job.script { traceSeed(job, frames) }
                    failed += 1
                }
                library.failed = true
                continue
            }
            if library.failed { continue }
            if events && !job.build { keepEvents(library, output) }
            if job.build {
                library.left = seeds
                // the seeds of a library that is built go first: its line comes out while the others still build
                for s := int(seeds) - 1; s >= 0; s -= 1 { inject_at(&waiting, 0, Job{library = library, seed = first_seed + u64(s)}) }
                if events {
                    inject_at(&waiting, 0, Job{library = library, script = true})
                    library.left += 1
                }
                if library.left > 0 { continue }
            } else {
                library.runs += ran
                library.left -= 1
            }
            if library.left == 0 {
                fmt.printfln("ok   %-24s %d runs (%.1f s)", library.name, library.runs, time.duration_seconds(time.tick_since(library.start)))
                if events {
                    missed += printMissed(library)
                    known += len(library.known)
                }
            }
        }
    }
    if events { fmt.printfln("events: random play reached %d of the %d that the scripts make happen", known - missed, known) }
    return
}

// Runs a failed seed once more with its input written to a file (kit: DEMO_TRACE), so that there is a script to keep
traceSeed :: proc(job: Job, frames: uint) {
    library: ^Library = job.library
    path: string = fmt.tprintf("%s/seed_%d.odin.txt", library.host, job.seed)
    os.set_env("DEMO_TRACE", path)
    defer os.unset_env("DEMO_TRACE")
    command: []string = {fmt.tprintf("%s/random.exe", library.host), fmt.tprintf("%d", job.seed), "1", fmt.tprintf("%d", frames)}
    _, _, _, run_error := pcap.Exec({command = command, working_dir = library.name}, context.temp_allocator)
    if run_error != nil { return }
    data, read_error := os.read_entire_file(path, context.temp_allocator)
    if read_error != nil { return }
    // what was not written yet is the waiting after the last input: the failure comes during it
    text: string = strings.concatenate({string(data), "    kit.Wait(60),\n}\n"}, context.temp_allocator)
    if os.write_entire_file(path, text) == nil {
        fmt.printfln("     its input as a script: %s", path)
    }
}

// The event lines of a run (kit.RunRandom, kit.PrintScriptEvents)
keepEvents :: proc(library: ^Library, output: string) {
    rest: string = output
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "[DEMO EVENT] ") {
            library.seen[strings.clone(line[len("[DEMO EVENT] "):])] = true
        } else if strings.has_prefix(line, "[DEMO KNOWN] ") {
            append(&library.known, strings.clone(line[len("[DEMO KNOWN] "):]))
        }
    }
}

// The events of the scripts that no seed made happen, a line per demo. Returns how many there are.
printMissed :: proc(library: ^Library) -> (missed: int) {
    slice.sort(library.known[:])
    demo: string
    names: [dynamic]string
    for entry, i in library.known {
        tab: int = strings.index_byte(entry, '\t')
        if tab < 0 { continue }
        demo = entry[:tab]
        if !library.seen[entry] {
            append(&names, entry[tab + 1:])
            missed += 1
        }
        last: bool = i + 1 == len(library.known) || !strings.has_prefix(library.known[i + 1], entry[:tab + 1])
        if last && len(names) > 0 {
            fmt.printfln("     never reached in %q: %s", demo, strings.join(names[:], ", ", context.temp_allocator))
            clear(&names)
        }
    }
    return
}

// Starts the process of a job, its output into a file of its own. The first one of a library writes the host program.
start :: proc(job: ^Job, here: string, hosts: string, seeds: uint, frames: uint) -> bool {
    library: ^Library = job.library
    command: []string
    optimize: string = "-o:minimal"
    working_dir: string = library.name      // where a demo finds the files it loads by a relative path
    if job.build {
        library.start = time.tick_now()
        flat, _ := strings.replace_all(library.name, "/", "_", context.allocator)
        library.host = fmt.aprintf("%s/%s", hosts, flat)
        if err := os.make_directory_all(library.host); err != nil && !os.is_directory(library.host) {
            fmt.printfln("FAIL %-24s cannot make %s: %v", library.name, library.host, err)
            return false
        }
        source, _ := strings.replace_all(HOST, "LIBRARY", library.name, context.allocator)      // (fmt would read the braces of the program)
        source, _ = strings.replace_all(source, "SETUP", "    demo_common.HeadlessSetup()\n" if hasSetup(library.name) else "", context.allocator)
        if err := os.write_entire_file(fmt.tprintf("%s/main.odin", library.host), source); err != nil {
            fmt.printfln("FAIL %-24s cannot write the host: %v", library.name, err)
            return false
        }
        if seeds >= OPTIMIZE_FROM { optimize = "-o:speed" }
        command = {"odin", "build", library.host, optimize, fmt.tprintf("-collection:utilities=%s", here), fmt.tprintf("-out:%s/random.exe", library.host)}
        job.log = fmt.aprintf("%s/build.log", library.host)
    } else {
        count: string = "0" if job.script else "1"
        command = {fmt.tprintf("%s/random.exe", library.host), fmt.tprintf("%d", job.seed), count, fmt.tprintf("%d", frames)}
        job.log = fmt.aprintf("%s/script.log", library.host) if job.script else fmt.aprintf("%s/run_%d.log", library.host, job.seed)
    }
    log_file, open_error := os.open(job.log, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if open_error != nil {
        fmt.printfln("FAIL %-24s cannot write %s: %v", library.name, job.log, open_error)
        return false
    }
    defer os.close(log_file)
    process, err := os.process_start({command = command, working_dir = working_dir, stdout = log_file, stderr = log_file})
    if err != nil {
        fmt.printfln("FAIL %-24s cannot start %s: %v", library.name, command[0], err)
        return false
    }
    job.process = process
    return true
}

// What the program of a failed job said: the run that was on, and the first lines around it
report :: proc(library: ^Library, job: Job, exit_code: int, output: string) {
    fmt.printfln("FAIL %-24s %s, exit code %d", library.name, "the host does not build" if job.build else fmt.tprintf("seed %d", job.seed), exit_code)
    lines: []string = strings.split_lines(strings.trim_space(output), context.allocator)
    shown: int
    last: string
    for line in lines {
        if strings.has_prefix(line, "[DEMO EVENT]") || strings.has_prefix(line, "[DEMO KNOWN]") {
            continue
        } else if strings.has_prefix(line, "[DEMO RANDOM]") {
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
}

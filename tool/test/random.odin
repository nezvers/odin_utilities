// Random play of the demos of what is tested (demo_kit/tool/random): the scripts of a demo press what their author thought of, this presses the rest.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:thread"

// Building a demo takes seconds and playing it milliseconds, so it is played more than once; the seeds are fixed: a run fails or passes the same way every time
SEEDS :: "8"
FRAMES :: "3000"
// The pre push hook (--direct) plays less (the full play is 110 to 190 s of every push); a run without --direct and CI play all 8 seeds of 3000 frames
SHORT_SEEDS :: "2"
SHORT_FRAMES :: "1000"
BESIDE_JOBS :: "4"      // processes beside the packages: tests that wait for something should not be starved

RandomRun :: struct {
    libraries: [dynamic]string,     // those with a demo_common that are tested: the tool itself leaves out the ones that are not safe to play
    verbose: bool,
    short: bool,                    // --direct: fewer seeds and frames
    ok: bool,
    beside: bool,                   // it runs beside the packages
    output: strings.Builder,        // printed when it is done: it may run beside the packages
}

// The libraries of this run that have demos: their demo_common is tested, or their own package changed (--direct does not add what imports it)
randomLibraries :: proc(run: ^RandomRun, packages: map[string]^Package, selected: map[string]bool, affected: []string) {
    for dir in packages {
        if !strings.has_suffix(dir, "/demo_common") { continue }
        library: string = dir[:len(dir) - len("/demo_common")]
        if selected[dir] || slice.contains(affected, library) { append(&run.libraries, library) }
    }
    slice.sort(run.libraries[:])
}

randomPlay :: proc(data: rawptr) {
    run: ^RandomRun = cast(^RandomRun)data
    command: [dynamic]string
    append(&command, "odin", "run", "demo_kit/tool/random", "-strict-style", "-vet", "-out:random_play_test_run.exe", "--", "--seeds", SHORT_SEEDS if run.short else SEEDS, "--frames", SHORT_FRAMES if run.short else FRAMES)
    if run.beside { append(&command, "--jobs", BESIDE_JOBS) }
    append(&command, ..run.libraries[:])
    exit_code, output, err := runToFile({command = command[:]}, "random_play_test_run.log")
    os.remove("random_play_test_run.exe")
    run.ok = err == nil && exit_code == 0
    if err != nil {
        fmt.sbprintfln(&run.output, "FAIL random play: cannot start odin: %v", err)
        return
    }
    passed_line: string
    for line in strings.split_lines(output, context.temp_allocator) {
        text: string = strings.trim_right(line, "\r ")
        if strings.has_prefix(text, "passed: ") { passed_line = text }
        if strings.contains(text, "COMDAT") { continue }
        if run.verbose || !run.ok && !strings.has_prefix(text, "ok ") && !strings.has_prefix(text, "skip ") && text != "" {
            fmt.sbprintfln(&run.output, "%s", text)
        }
    }
    if run.ok { fmt.sbprintfln(&run.output, "ok   %-28s %s", "random play", passed_line) }
}

// Starts random play beside the packages when the run is parallel; `randomEnd` waits for it, or plays now
randomStart :: proc(run: ^RandomRun, parallel: bool) -> (worker: ^thread.Thread) {
    run.beside = parallel
    if parallel && len(run.libraries) > 0 { worker = thread.create_and_start_with_data(run, randomPlay) }
    return
}

randomEnd :: proc(run: ^RandomRun, worker: ^thread.Thread, failures: ^int) {
    if len(run.libraries) == 0 { return }
    if worker != nil {
        thread.join(worker)
        thread.destroy(worker)
    } else {
        randomPlay(run)
    }
    fmt.print(strings.to_string(run.output))
    if !run.ok { failures^ += 1 }
}

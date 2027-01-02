// captures: runs the screenshot tests of the libraries in a window and says which pictures changed. A demo script can hold `kit.Capture("name")` steps (see
// demo_kit/README.md): the frame is compared with a stored picture, but only in a window with -define:DEMO_CAPTURE=true, so `odin test` never runs them. This
// program does: it finds the libraries whose demos have Capture steps, runs their demo programs with the right defines, and prints one line per library.
//
//   odin run demo_kit/tool/captures                      every library with Capture steps, on raylib
//   odin run demo_kit/tool/captures -- immediate_ui reports   only these libraries (the folder; one that does not exist, or has no demo to run, stops the tool)
//   odin run demo_kit/tool/captures -- --update --all    every library, also for replacing the pictures
//   odin run demo_kit/tool/captures -- --karl2d          also the Karl2D demos (their pictures are separate: raylib and Karl2D draw text differently)
//   odin run demo_kit/tool/captures -- --gl              the Karl2D demos on its GL backend (the default on Windows is D3D11): a picture GL draws differently is kept in
//                                                         captures/karl2d_gl, the others are compared with captures/karl2d (--update writes only the differences)
//   odin run demo_kit/tool/captures -- --update immediate_ui   replace the stored pictures of a library with the current frames (look at them, commit what changed)
//   odin run demo_kit/tool/captures -- --allow-new       a picture that did not exist is written as the new stored picture: that is fine
//   odin run demo_kit/tool/captures -- --monitor dell    the windows open on the display whose name holds "dell" (without regard to case)
//   odin run demo_kit/tool/captures -- --vector-text slug     the same for every library that stores such pictures
//   odin run demo_kit/tool/captures -- --vector-text slug immediate_ui    the text is drawn by the font library (odin_utilities/font) with that method (slug or scanline); the pictures are in captures/raylib_slug and so on
//
//   odin run demo_kit/tool/captures -- --jobs 1          one library at a time (two are run side by side, so the lines come in the order the libraries finish)
//
// The display: --monitor, else the environment variable DEMO_MONITOR, else `monitor` in demo_kit/test_settings.txt (a local file, git ignored: write the name of the
// display your pictures are tested on once). With several displays connected and none named the tool stops (`any` says that the system may choose); it also stops when it was
// built in a checkout that is gone, where that file cannot be read any more. The window is moved there and its drawing area is made exactly the size the demo asked for, whatever the scaling of that display
// is, so the pictures always have the size of the stored ones; the report says which display and scale a run had. See demo_kit/display.odin.
//
// Run it from the odin_utilities folder. A window opens for every demo program. Exit codes: 0 every picture is as stored, 1 a picture changed or a program
// failed (the current frame is saved as <name>.actual.png next to the stored one, the line says where), 2 new pictures were written (a picture that was
// never stored passes by itself, so it is reported until someone has looked at it and says --allow-new).
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import "../../../karl2d"
import kit "../.."
import pcap "../../../process_capture"
import firewall_asked "../../../tool/firewall/asked"

Result :: struct {
    library: string,
    backend: string,
    compared: int,
    new_images: int,
    skipped: int,
    failures: [dynamic]string,          // "capture imgui_modal: 8715 of 921600 pixels differ ..."
    unlisted: int,                      // failures that a demo counted and did not list (MAX_FAILURES)
    checks: [dynamic]string,            // failed script checks: "frame 373: the GPU drew the dust" (kept apart from the pictures, else a changed picture hid them)
    error: string,                      // the program did not run, or ended without a report
    display: string,                    // where the window was: "<display name>, scale 1.00, window 1280 x 720"
}

// Libraries run side by side. Every run compiles a program and draws in a window, so two already keep a computer busy that others work on too.
MAX_JOBS :: 2

// The libraries of a run; the workers take the next one until none is left
Queue :: struct {
    libraries: []string,
    karl2d: bool,
    gl: bool,
    update: bool,
    vector_text: string,
    run: proc(queue: ^Queue, index: int),       // runs libraries[index]; a field so that a test can count instead
    next: int,                                  // atomic
    lock: sync.Mutex,                           // for what follows, and for printing: the lines of a library stay together
    failed: bool,                               // a picture changed or a program failed
    created: bool,                              // a new picture was written
}

main :: proc() {
    libraries: [dynamic]string
    karl2d: bool
    gl: bool                            // the Karl2D demos built with -define:KARL2D_RENDER_BACKEND=gl
    update: bool
    allow_new: bool
    all: bool
    monitor: string
    jobs: int = MAX_JOBS
    vector_text: string                 // "slug" or "scanline": the text is drawn by the font library (the pictures are stored apart)
    arguments: []string = os.args[1:]
    for index := 0; index < len(arguments); index += 1 {
        argument: string = arguments[index]
        switch argument {
        case "--monitor":
            index += 1
            if index >= len(arguments) {
                fmt.eprintln("captures: --monitor wants the name (or a part of the name) of a display")
                os.exit(2)
            }
            monitor = arguments[index]
        case "--jobs":
            index += 1
            value, is_number := strconv.parse_int(arguments[index] if index < len(arguments) else "")
            if !is_number || value < 1 || value > MAX_JOBS {
                fmt.eprintfln("captures: --jobs wants a number from 1 to %d", MAX_JOBS)
                os.exit(2)
            }
            jobs = value
        case "--vector-text":
            index += 1
            if index >= len(arguments) || (arguments[index] != "slug" && arguments[index] != "scanline") {
                fmt.eprintln("captures: --vector-text wants slug or scanline")
                os.exit(2)
            }
            vector_text = arguments[index]
        case "--karl2d":
            karl2d = true
        case "--gl":
            karl2d, gl = true, true
        case "--update":
            update = true
        case "--all":
            all = true
        case "--allow-new":
            allow_new = true
        case "--help", "-h":
            fmt.println("captures [--karl2d] [--gl] [--vector-text slug|scanline] [--update] [--allow-new] [--all] [--jobs 1|2] [--monitor name] [library...]   (see the top of demo_kit/tool/captures/main.odin)")
            return
        case:
            if strings.has_prefix(argument, "--") {
                fmt.eprintfln("captures: unknown option %s", argument)
                os.exit(2)
            }
            append(&libraries, library_path(argument))
        }
    }
    // a name that runs nothing would end as "every picture is as stored": all names are looked at before a window opens
    unknown: bool
    for library in libraries {
        problem: string = library_problem(library, karl2d, gl)
        if problem == "" { continue }
        fmt.eprintfln("captures: %s", problem)
        unknown = true
    }
    if unknown { os.exit(2) }
    choose_display(monitor)
    if update && len(libraries) == 0 && !all {
        fmt.eprintln("captures: --update replaces stored pictures: name the libraries (captures --update immediate_ui) or say --all")
        os.exit(2)
    }
    if len(libraries) == 0 {
        find_libraries(".", 1, &libraries)
        // vector text is checked where pictures of it are stored; name a library to begin with it there
        for i := len(libraries) - 1; vector_text != "" && i >= 0; i -= 1 {
            if !has_vector_pictures(libraries[i], vector_text) { ordered_remove(&libraries, i) }
        }
    }
    if len(libraries) == 0 {
        fmt.eprintln("captures: no library with Capture steps found (run it from the odin_utilities folder)")
        os.exit(2)
    }
    queue: Queue = {libraries = libraries[:], karl2d = karl2d, gl = gl, update = update, vector_text = vector_text, run = run_library}
    part: string = fmt.tprintf("\\captures_%d_", os.get_pid())
    asked_before: []string = firewall_asked.Programs(part)
    queue_run(&queue, jobs)
    failed, created: bool = queue.failed, queue.created
    for program in firewall_asked.New(asked_before, firewall_asked.Programs(part)) {
        fmt.printfln("ERROR: Windows asked about the firewall for %s: the demo listens on all interfaces, a test has to bind 127.0.0.1 (the number behind the process id is the library: %s)", program, asked_library(program, libraries[:]))
        failed = true
    }
    switch {
    case failed:
        fmt.println("\nsome pictures changed (or a demo failed): look at the .actual.png files, fix the code or update the stored pictures (--update)")
        os.exit(1)
    case created && !allow_new:
        fmt.println("\nnew pictures were stored: look at them before committing them (--allow-new when that is fine)")
        os.exit(2)
    }
    fmt.println("\nevery picture is as stored")
}

// Run every library, `jobs` at the same time
queue_run :: proc(queue: ^Queue, jobs: int) {
    workers: [MAX_JOBS]^thread.Thread
    for &worker in workers[:clamp(jobs, 1, MAX_JOBS)] { worker = thread.create_and_start_with_data(queue, queue_worker) }
    for worker in workers {
        if worker == nil { continue }
        thread.join(worker)
        thread.destroy(worker)
    }
}

queue_worker :: proc(data: rawptr) {
    queue: ^Queue = cast(^Queue)data
    for {
        index: int = sync.atomic_add(&queue.next, 1)
        if index >= len(queue.libraries) { return }
        queue.run(queue, index)
        free_all(context.temp_allocator)
    }
}

// The demo programs of one library, one after the other (they share the library's folder), then its lines
run_library :: proc(queue: ^Queue, index: int) {
    library: string = queue.libraries[index]
    results: [2]Result
    count: int
    for backend in ([2]string{"raylib", "karl2d"}) {
        if backend == "karl2d" && !queue.karl2d { continue }
        if backend == "raylib" && queue.gl { continue }
        program: string = fmt.tprintf("%s/demo_%s", library, backend)
        if !os.is_directory(program) { continue }
        results[count] = run(library, index, backend, program, queue.update, queue.vector_text, queue.gl && backend == "karl2d")
        count += 1
    }
    sync.mutex_guard(&queue.lock)
    for result in results[:count] {
        fmt.printfln("%-14s %-9s %d compared, %d new, %d failed%s%s", library, result.backend, result.compared, result.new_images, len(result.failures) + result.unlisted, fmt.tprintf("  on %s", result.display) if result.display != "" else "", fmt.tprintf("  ERROR: %s", result.error) if result.error != "" else "")
        for failure in result.failures { fmt.printfln("    %s", failure) }
        for check in result.checks { fmt.printfln("    check failed on %s", check) }
        if result.unlisted > 0 { fmt.printfln("    and %d more", result.unlisted) }
        if len(result.failures) > 0 || len(result.checks) > 0 || result.error != "" { queue.failed = true }
        if result.new_images > 0 && !queue.update { queue.created = true }
    }
}

// The library of a program "...captures_<pid>_<index>_<backend>.exe"
asked_library :: proc(program: string, libraries: []string) -> string {
    parts: []string = strings.split(program[strings.last_index_byte(program, '\\') + 1:], "_", context.temp_allocator)
    if len(parts) < 4 { return "?" }
    index, ok := strconv.parse_int(parts[2])
    return libraries[index] if ok && index >= 0 && index < len(libraries) else "?"
}

// The folder of a library as it was typed (or completed by a shell): "spatial\\quadtree/" is spatial/quadtree
library_path :: proc(argument: string) -> string {
    path, _ := strings.replace_all(argument, "\\", "/")
    return strings.trim_right(strings.trim_prefix(path, "./"), "/")
}

// Why a named library would run no demo program, "" when it runs one. `root` is the odin_utilities folder.
library_problem :: proc(library: string, karl2d: bool, gl: bool, root: string = ".") -> string {
    has_raylib: bool = os.is_directory(fmt.tprintf("%s/%s/demo_raylib", root, library))
    has_karl2d: bool = os.is_directory(fmt.tprintf("%s/%s/demo_karl2d", root, library))
    if (has_raylib && !gl) || (has_karl2d && karl2d) { return "" }
    if has_karl2d { return fmt.tprintf("%s has only a Karl2D demo: add --karl2d", library) }
    if has_raylib { return fmt.tprintf("%s has only a raylib demo: leave --gl out", library) }
    if library != "" && os.is_directory(fmt.tprintf("%s/%s", root, library)) { return fmt.tprintf("%s has no demo_raylib or demo_karl2d folder", library) }
    known: [dynamic]string
    find_libraries(root, 1, &known)
    near: [dynamic]string
    near.allocator = context.temp_allocator
    for name in known { if library != "" && strings.contains(name, library) { append(&near, name) } }
    hint: string = fmt.tprintf(". Libraries with that in their name: %s", strings.join(near[:], ", ", context.temp_allocator)) if len(near) > 0 else ""
    return fmt.tprintf("there is no library folder \"%s\" (the folder from odin_utilities is wanted, such as spatial/quadtree)%s", library, hint)
}

// The libraries whose demo scripts hold Capture steps, also one folder down (spacetimedb/arena, and immediate_ui/ui_editor inside a library with demos of its own).
find_libraries :: proc(folder: string, deeper: int, libraries: ^[dynamic]string) {
    entries, read_error := os.read_all_directory_by_path(folder, context.allocator)
    if read_error != nil { return }
    for entry in entries {
        if entry.type != .Directory || strings.has_prefix(entry.name, ".") { continue }
        path: string = strings.clone(entry.name) if folder == "." else fmt.aprintf("%s/%s", folder, entry.name)
        if deeper > 0 { find_libraries(path, deeper - 1, libraries) }
        if has_captures(path) { append(libraries, path) }
    }
}

// Does a demo of the library have a `Capture("` or `CaptureIn("` in one of its files? The script is in demo_common/, or beside the program when there is one backend only
// (scene_prefabs/demo_karl2d).
has_captures :: proc(library: string) -> bool {
    for demo in ([]string{"demo_common", "demo_raylib", "demo_karl2d"}) {
        files, read_error := os.read_all_directory_by_path(fmt.tprintf("%s/%s", library, demo), context.temp_allocator)
        if read_error != nil { continue }
        for file in files {
            if !strings.has_suffix(file.name, ".odin") { continue }
            data, err := os.read_entire_file(fmt.tprintf("%s/%s/%s", library, demo, file.name), context.temp_allocator)
            if err == nil && (strings.contains(string(data), "Capture(\"") || strings.contains(string(data), "CaptureIn(\"")) { return true }
        }
    }
    return false
}

// Does the library store pictures of its demos with vector text (`captures/raylib_slug`, `captures/karl2d_slug`)?
has_vector_pictures :: proc(library: string, method: string) -> bool {
    for demo in ([]string{"demo_common", "demo_raylib", "demo_karl2d"}) {
        for backend in ([]string{"raylib", "karl2d"}) {
            if os.is_directory(fmt.tprintf("%s/%s/captures/%s_%s", library, demo, backend, method)) { return true }
        }
    }
    return false
}

// One demo program of one library (`index`: its place in the list, for a file name of its own): its output says how many pictures were compared and which failed.
run :: proc(library: string, index: int, backend: string, program: string, update: bool, vector_text: string, gl: bool = false) -> (result: Result) {
    result = {library = library, backend = "karl2d_gl" if gl else backend}
    command: [dynamic]string
    // every run builds to a file of its own: two runs at once (another agent, the push hook) wrote the same demo_raylib.exe into the
    // checkout, and Windows refused the second build ("don't have access to write")
    temp, temp_err := os.temp_dir(context.temp_allocator)
    if temp_err != nil {
        result.error = fmt.aprintf("no temporary folder: %v", temp_err)
        return
    }
    out: string = fmt.tprintf("%s/captures_%d_%d_%s.exe", temp, os.get_pid(), index, backend)
    defer {
        os.remove(out)
        os.remove(fmt.tprintf("%s/captures_%d_%d_%s.pdb", temp, os.get_pid(), index, backend))
    }
    append(&command, "odin", "run", program, fmt.tprintf("-out:%s", out), "-define:DEMO_TEST=true", "-define:DEMO_CAPTURE=true")
    if update { append(&command, "-define:DEMO_CAPTURE_UPDATE=true") }
    if vector_text != "" { append(&command, fmt.tprintf("-define:DEMO_VECTOR_TEXT=%s", vector_text)) }
    if gl { append(&command, "-define:KARL2D_RENDER_BACKEND=gl") }
    state, stdout, stderr, err := pcap.Exec({command = command[:]}, context.allocator)
    if err != nil {
        result.error = fmt.aprintf("cannot start odin: %v", err)
        return
    }
    saw_report: bool
    for line in strings.split_lines(string(stdout), context.temp_allocator) {
        text: string = strings.trim_space(line)
        if !strings.has_prefix(text, "[DEMO TEST]") { continue }
        body: string = strings.trim_space(text[len("[DEMO TEST]"):])
        switch {
        case strings.has_prefix(body, "display: "):
            if result.display == "" { result.display = strings.clone(body[len("display: "):]) }
        case strings.has_prefix(body, "captures: "):
            // "captures: 2 compared (0 new golden images), 0 skipped"
            saw_report = true
            result.compared += number_after(body, "captures: ")
            result.new_images += number_after(body, "(")
            result.skipped += number_after(body, "), ")
        case strings.has_prefix(body, "failed on frame") && strings.contains(body, "capture "):
            append(&result.failures, strings.clone(body[strings.index(body, "capture "):]))
        case strings.has_prefix(body, "failed on frame"):
            append(&result.checks, strings.clone(body[len("failed on "):]))
        case strings.has_suffix(body, "more failures not listed"):
            result.unlisted += number_after(body, "and ")
        }
    }
    if state.exit_code != 0 && len(result.failures) == 0 {
        // the program ended with an error that is not a picture: what the demos say went wrong ("[DEMO TEST]" lines about the display or a script that did not end), else the last lines of the output
        reasons: [dynamic]string
        reasons.allocator = context.temp_allocator
        for line in strings.split_lines(string(stdout), context.temp_allocator) {
            text: string = strings.trim_space(line)
            if strings.has_prefix(text, "[DEMO TEST]") && (strings.contains(text, "cannot") || strings.contains(text, "no display") || strings.contains(text, "NOT finish") || strings.contains(text, "the window on")) {
                append(&reasons, text)
            }
        }
        if len(reasons) > 0 {
            result.error = fmt.aprintf("exit code %d: %s", state.exit_code, strings.join(reasons[:], " | ", context.temp_allocator))
        } else {
            lines: []string = strings.split_lines(strings.trim_space(string(stderr)) if len(stderr) > 0 else strings.trim_space(string(stdout)), context.temp_allocator)
            tail: []string = lines[max(len(lines) - 3, 0):]
            result.error = fmt.aprintf("exit code %d: %s", state.exit_code, strings.join(tail, " | ", context.temp_allocator))
        }
    } else if !saw_report && result.error == "" {
        result.error = "the demos printed no capture report (is there a window? are there Capture steps in the scripts?)"
    }
    return
}

// The number that follows `marker` in `text`, 0 when there is none.
number_after :: proc(text: string, marker: string) -> int {
    at: int = strings.index(text, marker)
    if at < 0 { return 0 }
    rest: string = text[at + len(marker):]
    end: int
    for end < len(rest) && rest[end] >= '0' && rest[end] <= '9' { end += 1 }
    value, _ := strconv.parse_int(rest[:end])
    return value
}

// The display of the test windows: the option, else what the environment already says, else the local file; the demo programs read it from DEMO_MONITOR.
choose_display :: proc(option: string) {
    // the name is looked up here (Karl2D reads the real names of the displays): the demo programs get the name and where the display is on the desktop
    monitors: []karl2d.Monitor_Info = karl2d.get_monitors(context.temp_allocator)
    names: []string = make([]string, len(monitors), context.temp_allocator)
    for monitor, k in monitors { names[k] = monitor.name }
    index, problem := kit.TestDisplayFind(kit.TestDisplayRequest(option), names)
    if problem != "" {
        fmt.eprintfln("captures: %s", problem)
        os.exit(2)
    }
    if index < 0 {
        os.unset_env("DEMO_MONITOR")
        fmt.println("captures: no display named, the windows open where the system puts them")
        return
    }
    monitor: karl2d.Monitor_Info = monitors[index]
    os.set_env("DEMO_MONITOR", monitor.name)
    os.set_env("DEMO_MONITOR_RECT", fmt.tprintf("%d,%d,%d,%d", monitor.position[0], monitor.position[1], monitor.size[0], monitor.size[1]))
    fmt.printfln("captures: windows on the display \"%s\" (%d x %d at %d, %d, scale %.2f)", monitor.name, monitor.size[0], monitor.size[1], monitor.position[0], monitor.position[1], monitor.scale)
}

// A small odin_utilities of its own: in a slim worktree the real libraries are not there
@(private = "file")
test_tree :: proc(t: ^testing.T, name: string) -> string {
    temp, temp_error := os.temp_dir(context.temp_allocator)
    testing.expect(t, temp_error == nil)
    root: string = fmt.tprintf("%s/captures_test_%d_%s", temp, os.get_pid(), name)
    CAPTURE :: "kit.Capture(\"start\")\n"
    for file in ([][2]string{
        {"group/both/demo_common/script.odin", CAPTURE}, {"group/both/demo_raylib/main.odin", ""}, {"group/both/demo_karl2d/main.odin", ""},
        {"alone/demo_karl2d/script.odin", CAPTURE},
        {"quiet/demo_common/script.odin", "kit.Wait(1)\n"}, {"quiet/demo_raylib/main.odin", ""},
    }) {
        path: string = fmt.tprintf("%s/%s", root, file[0])
        testing.expect(t, os.make_directory_all(path[:strings.last_index_byte(path, '/')]) == nil)
        testing.expect(t, os.write_entire_file(path, file[1]) == nil)
    }
    return root
}

@(test)
test_a_name_that_runs_no_demo_is_a_problem :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    root: string = test_tree(t, "names")
    defer os.remove_all(root)
    testing.expect_value(t, library_path(".\\spatial\\quadtree\\"), "spatial/quadtree")
    testing.expect_value(t, library_problem("group/both", false, false, root), "")
    testing.expect_value(t, library_problem("group/both", true, true, root), "")
    testing.expect(t, strings.contains(library_problem("both", false, false, root), "group/both"), "the library that was meant is named")
    testing.expect(t, strings.contains(library_problem("no_such_library", true, false, root), "there is no library folder"))
    testing.expect(t, strings.contains(library_problem("", true, false, root), "there is no library folder"), "an empty name is no library")
    testing.expect(t, strings.contains(library_problem("group", true, false, root), "has no demo_raylib"), "a folder of libraries is none itself")
    testing.expect(t, strings.contains(library_problem("alone", false, false, root), "add --karl2d"), "a demo on the other backend")
    testing.expect(t, strings.contains(library_problem("quiet", true, true, root), "leave --gl out"))
}

@(test)
test_a_script_beside_its_program_is_found_too :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    root: string = test_tree(t, "find")
    defer os.remove_all(root)
    found: [dynamic]string
    find_libraries(root, 1, &found)
    testing.expect_value(t, len(found), 2)
    for library in found { testing.expect(t, strings.has_suffix(library, "/group/both") || strings.has_suffix(library, "/alone"), library) }
}

@(test)
test_only_a_library_with_stored_pictures_is_drawn_with_vector_text :: proc(t: ^testing.T) {
    context.allocator = context.temp_allocator
    root: string = test_tree(t, "vector")
    defer os.remove_all(root)
    library: string = fmt.tprintf("%s/group/both", root)
    testing.expect(t, !has_vector_pictures(library, "slug"))
    testing.expect(t, os.make_directory_all(fmt.tprintf("%s/demo_common/captures/karl2d_slug", library)) == nil)
    testing.expect(t, has_vector_pictures(library, "slug"))
    testing.expect(t, !has_vector_pictures(library, "scanline"), "the other method has pictures of its own")
}

@(test)
test_the_library_of_a_program_windows_asked_about :: proc(t: ^testing.T) {
    testing.expect_value(t, asked_library(`C:\temp\captures_22080_1_karl2d.exe`, {"tilemap", "virtual_lan"}), "virtual_lan")
    testing.expect_value(t, asked_library(`C:\temp\captures_22080_7_karl2d.exe`, {"tilemap"}), "?")
}

@(test)
test_every_library_runs_once_and_no_more_than_the_jobs_at_a_time :: proc(t: ^testing.T) {
    Counter :: struct {
        using queue: Queue,
        runs: [9]int,
        now: int,
        most: int,
    }
    for jobs in 1..=MAX_JOBS {
        counter: Counter
        names: [9]string
        counter.libraries = names[:]
        counter.run = proc(queue: ^Queue, index: int) {
            counter: ^Counter = cast(^Counter)queue     // the queue is its first field
            if sync.mutex_guard(&queue.lock) {
                counter.runs[index] += 1
                counter.now += 1
                counter.most = max(counter.most, counter.now)
            }
            time.sleep(5 * time.Millisecond)
            if sync.mutex_guard(&queue.lock) { counter.now -= 1 }
        }
        queue_run(&counter.queue, jobs)
        for runs in counter.runs { testing.expect_value(t, runs, 1) }
        testing.expect(t, counter.most <= jobs, "more at a time than asked for")
    }
}

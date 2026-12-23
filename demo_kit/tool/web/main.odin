// A library's demo as a web page, without writing anything in the library. Run from any folder:
//
//   odin run demo_kit/tool/web -- tilemap tween [--check] [--browser chrome|edge|firefox] [odin arguments such as -o:size]
//   odin run demo_kit/tool/web -- --all --check
//   odin run demo_kit/tool/web -- --list
//   odin run demo_kit/tool/web -- --all --scripts      (plays the input script of every demo in its page and fails on a failed check)
//   odin run demo_kit/tool/web -- --goldens            (the first screen of the pages of PICTURED has to look as the stored picture; --update-golden writes them)
//   odin run demo_kit/tool/web -- meshoptimizer --chooser [--browser firefox]   (clicks the open button of a page in a browser and answers its file chooser; CHOOSERS)
//   odin run demo_kit/tool/web -- --all --pictures web_demos/pictures      (checks, and saves <folder>/<library>.png of each page to look at)
//
// The desktop demo (demo_karl2d) runs its own loop, which a page cannot: this writes the small package with init, step and shutdown that web_build
// needs into web_demos/<library>/ (git ignored) and builds it; the page is web_demos/<library>/bin/web, serve it with `odin run web_file_server/tool -- <that folder> --open`.
// --check loads it in a headless browser and fails when it draws nothing or writes errors to its console: that finds what a build does not (a missing
// import of the wasm module, a file the demo reads). It proves the first screen only, no input is sent.
// --scripts builds with -define:DEMO_TEST=true: the page plays the scripts of its demos (simulated input, the same steps and checks as on the
// desktop; no pictures are compared) and prints the report, which is read back from the console. A page built this way is for the test, not to play.
// What the desktop main sets up before it runs (drawing code a demo is given, an input adapter) is taken over: the other files of demo_karl2d are
// copied next to the host and the lines of main that assign to demo_common go into init. A library whose page needs JavaScript of its own is in `SCRIPTS`.
// A library with a page of its own (<library>/demo_web) has more there (its own scripts and checks); the page made here is the plain demo.
// Exit code 0: all fine, 1: a build or a check failed or a wrong argument, 3: no browser to check with.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import kit "../.."
import browser_drive "../../../browser_automation"
import web_build "../../../web_build"

OUTPUT :: "web_demos"
// tool/test keeps it: a library not on it has a demo that cannot be a page
WEB_LIST :: "tool/test/web_packages.txt"
// a page that started and drew nothing has one color
DRAWN_COLORS :: 4
// Pages whose first screen is stored: it stands still and each draws through something of its own (vector font shaders, textures, the 3D layer,
// the ui widgets). GOLDEN_SHARE is far under web_build's 1 %: a page can lose all its text and still differ in less than that.
PICTURED :: [?]string{"vector_font", "first_person_controller", "reports", "tilemap"}
GOLDEN_DIRECTORY :: "demo_kit/web_golden"
GOLDEN_SHARE :: 0.001
// reports is full of proportional text: a renderer without a graphics card (the Linux runner) puts single letters a pixel beside where the GPU does,
// measured 0.32 % of the pixels. The pictures are made on a machine with one.
GOLDEN_SHARE_PROPORTIONAL_TEXT :: 0.005
// time a page gets to play its scripts, and how many frames of them it plays each time the browser asks for a frame
SCRIPTS_MS :: 240_000
SCRIPT_STEPS :: 4

main :: proc() {
    // the paths are relative to odin_utilities
    _ = os.set_working_directory(#directory + "../../..")
    libraries: [dynamic]string
    odin_arguments: [dynamic]string
    all, list, check, scripts, goldens, update_golden, chooser: bool
    browser: Maybe(browser_drive.Browser)
    pictures: string
    arguments: []string = os.args[1:]
    for i := 0; i < len(arguments); i += 1 {
        switch arguments[i] {
        case "--all": all = true
        case "--list": list = true
        case "--check": check = true
        case "--scripts": scripts, check = true, true
        case "--chooser": chooser = true
        case "--goldens": goldens, check = true, true
        case "--update-golden": goldens, check, update_golden = true, true, true
        case "--pictures":
            i += 1
            if i >= len(arguments) { fail("--pictures needs a folder") }
            pictures, check = arguments[i], true
        case "--browser":
            i += 1
            switch arguments[i] if i < len(arguments) else "" {
            case "chrome": browser = .CHROME
            case "edge": browser = .EDGE
            case "firefox": browser = .FIREFOX
            case: fail("--browser needs chrome, edge or firefox")
            }
        case:
            if strings.has_prefix(arguments[i], "-") {
                append(&odin_arguments, arguments[i])
            } else {
                append(&libraries, strings.trim_suffix(strings.trim_right(arguments[i], "/\\"), "/demo_common"))
            }
        }
    }

    if scripts {
        if pictures != "" { fail("--pictures shows the first screen of a page: not with --scripts, whose page plays on") }
        append(&odin_arguments, "-define:DEMO_TEST=true")
    }

    if goldens {
        if scripts || pictures != "" { fail("--goldens is the stored picture of a first screen: not with --scripts or --pictures") }
        if len(libraries) == 0 {
            pictured: [len(PICTURED)]string = PICTURED
            append(&libraries, ..pictured[:])
        }
    }

    available: []string = webDemos()
    if list {
        for library in available { fmt.println(library) }
        return
    }
    if all { append(&libraries, ..available) }
    if len(libraries) == 0 { fail("name a library, or --all (--list shows which have a demo for the web)") }
    for library in libraries {
        if !slice.contains(available, library) { fail(fmt.tprintf("%s has no demo that builds for the web (see --list; %s is the list of what does)", library, WEB_LIST)) }
    }
    if !os.exists("karl2d") { fail("the pages need the karl2d checkout in odin_utilities") }

    if pictures != "" && !os.exists(pictures) {
        if err := os.make_directory_all(pictures); err != nil { fail(fmt.tprintf("cannot make %s: %v", pictures, err)) }
    }

    failures, unchecked: int
    for library in libraries {
        config: web_build.WebBuildConfig = hostWrite(library, odin_arguments[:])
        built: web_build.WebBuildResult = web_build.WebBuildTry(config)
        if !built.ok {
            fmt.printfln("FAIL %-20s did not build: %s", library, built.message)
            failures += 1
            continue
        }
        if chooser {
            found: bool
            for entry in CHOOSERS {
                if entry.library != library { continue }
                found = true
                code: int = chooserDrive(entry, fmt.tprintf("%s/bin/web", config.source_directory), browser.? or_else .CHROME)
                if code == 3 { unchecked += 1 } else if code != 0 { failures += 1 }
            }
            if !found { fail(fmt.tprintf("%s has no chooser check (CHOOSERS in chooser.odin)", library)) }
            continue
        }
        if !check {
            fmt.printfln("ok   %-20s %s/bin/web", library, config.source_directory)
            continue
        }
        // writing a "golden" is how web_build saves what the page shows; nothing is compared
        flat: string = config.source_directory[len(OUTPUT) + 1:]
        picture: string = "" if pictures == "" else fmt.tprintf("%s/%s.png", pictures, flat)
        write_picture: bool = picture != ""
        if goldens {
            picture, write_picture = fmt.tprintf("%s/%s.png", GOLDEN_DIRECTORY, flat), update_golden
            if write_picture && !os.exists(GOLDEN_DIRECTORY) && os.make_directory_all(GOLDEN_DIRECTORY) != nil { fail(fmt.tprintf("cannot make %s", GOLDEN_DIRECTORY)) }
        }
        result: web_build.WebBuildCheckResult = web_build.WebBuildCheck(config, browser = browser, min_colors = DRAWN_COLORS, golden = picture, update_golden = write_picture, golden_share = GOLDEN_SHARE_PROPORTIONAL_TEXT if library == "reports" else GOLDEN_SHARE, until_log = kit.TEST_QUEUE_DONE if scripts else "", until_ms = SCRIPTS_MS)
        passed: bool = result.status == .PASSED && (!scripts || scriptsPassed(result.log))
        switch {
        case result.status == .NO_BROWSER: fmt.printfln("skip %-20s %s", library, result.message); unchecked += 1
        case passed && scripts: fmt.printfln("ok   %-20s scripts passed: %s", library, checksText(result.log))
        case passed && goldens: fmt.printfln("ok   %-20s %s %s", library, "picture written to" if update_golden else "looks as", picture)
        case passed: fmt.printfln("ok   %-20s page starts and draws (%s)", library, result.browser)
        case:
            fmt.printfln("FAIL %-20s %s", library, result.message if result.status != .PASSED else "a script failed")
            failures += 1
        }
        if !passed && scripts { printReport(result.log) }
        free_all(context.temp_allocator)
    }
    if failures > 0 {
        fmt.printfln("FAILED: %d of %d pages", failures, len(libraries))
        os.exit(1)
    }
    if unchecked > 0 { os.exit(3) }
    if goldens { fmt.printfln("%d pages %s", len(libraries), "pictured" if update_golden else "look as stored") }
    if !check && !chooser { fmt.printfln("serve one with: odin run web_file_server/tool -- %s/<library>/bin/web --open", OUTPUT) }
}

// The line a TestQueue ends with names how many demos failed
scriptsPassed :: proc(log: string) -> bool {
    at: int = strings.index(log, kit.TEST_QUEUE_DONE)
    if at < 0 { return false }
    line: string = log[at:]
    if end := strings.index_byte(line, '\n'); end >= 0 { line = line[:end] }
    return strings.has_suffix(strings.trim_space(line), ", 0 failed")
}

// "3 demos, 41 checks, 1234 frames", from the report lines of the page
checksText :: proc(log: string) -> string {
    demos, checks, frames: int
    text: string = log
    for line in strings.split_lines_iterator(&text) {
        if !strings.contains(line, " checks, ") { continue }
        demos += 1
        fields: []string = strings.fields(line, context.temp_allocator)
        for field, i in fields {
            if i == 0 { continue }
            value, _ := strconv.parse_int(fields[i - 1])
            if field == "checks," { checks += value }
            if field == "frames," { frames += value }
        }
    }
    return fmt.tprintf("%d demos, %d checks, %d frames", demos, checks, frames)
}

printReport :: proc(log: string) {
    text: string = log
    for line in strings.split_lines_iterator(&text) {
        if strings.contains(line, "[DEMO TEST]") { fmt.printfln("     %s", strings.trim_space(line)) }
    }
}

fail :: proc(message: string) {
    fmt.eprintln(message)
    os.exit(1)
}

// The libraries whose demo_common is on the list of web packages
webDemos :: proc() -> []string {
    data, err := os.read_entire_file(WEB_LIST, context.allocator)
    if err != nil { fail(fmt.tprintf("cannot read %s: %v", WEB_LIST, err)) }
    found: [dynamic]string
    text: string = string(data)
    for line in strings.split_lines_iterator(&text) {
        directory: string = strings.trim_space(line)
        if !strings.has_suffix(directory, "/demo_common") { continue }
        library: string = strings.trim_suffix(directory, "/demo_common")
        // some demos are for the desktop only, and the rest of their package still builds for the web
        demos, demos_err := os.read_entire_file(fmt.tprintf("%s/demos.odin", directory), context.temp_allocator)
        if demos_err == nil && !strings.has_prefix(string(demos), "#+build !js") { append(&found, library) }
    }
    return found[:]
}

HOST :: `#+build js
// Written by demo_kit/tool/web, do not edit: the demos of %[0]s as a web page (init, step, shutdown for web_build).
package game

import "../../karl2d"
import kit "../../demo_kit"
import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../../%[0]s/demo_common"

runner: kit.Runner
backend: kit.Backend
state: kit_karl2d.State
queue: kit.TestQueue       // the scripts, when the page is built to play them

init :: proc() {{
%[1]s    karl2d.init(1280, 720, "%[0]s", options = {{window_mode = .Windowed_Resizable%[2]s}})
    kit_karl2d.Init(&backend, &state)
    when !kit.DEMO_TEST {{
        kit.RunnerInit(&runner, demo_common.demos[:], &backend)
        runner.escape_exits = false
    }}
}}

step :: proc() -> bool {{
    defer free_all(context.temp_allocator)
    when kit.DEMO_TEST {{
        kit.TestQueueStep(&queue, demo_common.demos[:], &backend, %[3]d)
        return true
    }} else {{
        return kit.RunnerStep(&runner)
    }}
}}

shutdown :: proc() {{
    when !kit.DEMO_TEST {{ kit.RunnerShutdown(&runner) }}
}}
`

// What a library's page needs beside Karl2D: a JavaScript file, the object of its imports and the proc that gets the memory
Script :: struct {
    library, file, imports, set_memory: string,
}

SCRIPTS :: [?]Script{
    {"file_browser", "file_browser/file_browser.js", "fileBrowserJsImports", "setFileBrowserWasmMemory"},
    {"meshoptimizer", "file_browser/file_browser.js", "fileBrowserJsImports", "setFileBrowserWasmMemory"},
    {"peer_to_peer", "peer_to_peer/p2p.js", "p2pJsImports", "setP2pWasmMemory"},
    {"gaussian_splats", "gaussian_splats/splat_stream.js", "splatStreamJsImports", "setSplatStreamWasmMemory"},
}

// The files beside the main of demo_karl2d, as part of the host package. They are as deep as the host is, so only what points into the library changes.
desktopFiles :: proc(library, directory: string) {
    source: string = fmt.tprintf("%s/demo_karl2d", library)
    entries, err := os.read_all_directory_by_path(source, context.temp_allocator)
    if err != nil { return }
    for entry in entries {
        if !strings.has_suffix(entry.name, ".odin") || entry.name == "main.odin" || entry.name == "host.odin" { continue }
        data, read_err := os.read_entire_file(fmt.tprintf("%s/%s", source, entry.name), context.temp_allocator)
        if read_err != nil { fail(fmt.tprintf("cannot read %s/%s: %v", source, entry.name, read_err)) }
        text: string = string(data)
        text, _ = strings.replace(text, "package demo_karl2d", "package game", 1, context.temp_allocator)
        // `"../../x"` points beside the libraries from both places and stays; `"../x"` points into the library
        text, _ = strings.replace_all(text, `"../../`, `"<up>`, context.temp_allocator)
        text, _ = strings.replace_all(text, `".."`, fmt.tprintf(`"../../%s"`, library), context.temp_allocator)
        text, _ = strings.replace_all(text, `"../"`, fmt.tprintf(`"../../%s"`, library), context.temp_allocator)
        text, _ = strings.replace_all(text, `"../`, fmt.tprintf(`"../../%s/`, library), context.temp_allocator)
        text, _ = strings.replace_all(text, `"<up>`, `"../../`, context.temp_allocator)
        if write_err := os.write_entire_file(fmt.tprintf("%s/%s", directory, entry.name), transmute([]u8)text); write_err != nil { fail(fmt.tprintf("cannot write %s/%s: %v", directory, entry.name, write_err)) }
    }
}

// The statements at the top level of the desktop main that give demo_common something, and whether it asks for a depth buffer
desktopSetup :: proc(library: string) -> (setup: string, options: string) {
    data, err := os.read_entire_file(fmt.tprintf("%s/demo_karl2d/main.odin", library), context.temp_allocator)
    if err != nil { return }
    text: string = string(data)
    if strings.contains(text, "depth_test = true") { options = ", depth_test = true" }
    lines: strings.Builder
    for line in strings.split_lines_iterator(&text) {
        // one level deep: a deeper line belongs to a block, which reads things a page does not have (arguments)
        indent: int = 1 if strings.has_prefix(line, "\t") else 4 if strings.has_prefix(line, "    ") else 0
        if indent == 0 { continue }
        statement: string = strings.trim_right(line[indent:], "\r ")
        if strings.has_prefix(statement, "\t") || strings.has_prefix(statement, " ") { continue }
        assigns: bool = strings.has_prefix(statement, "demo_common.") && strings.contains(statement, " = ")
        chooses: bool = strings.has_prefix(statement, "when ") && strings.contains(statement, "{ demo_common.")
        if assigns || chooses { fmt.sbprintfln(&lines, "    %s", statement) }
    }
    return strings.to_string(lines), options
}

hostWrite :: proc(library: string, odin_arguments: []string) -> web_build.WebBuildConfig {
    // one level below OUTPUT whatever the library's depth is, so the imports of HOST are the same for all
    flat, _ := strings.replace_all(library, "/", "_")
    directory: string = fmt.aprintf("%s/%s", OUTPUT, flat)
    if !os.exists(directory) {
        if err := os.make_directory_all(directory); err != nil { fail(fmt.tprintf("cannot make %s: %v", directory, err)) }
    }
    setup, options := desktopSetup(library)
    desktopFiles(library, directory)
    source: string = fmt.aprintf(HOST, library, setup, options, SCRIPT_STEPS)
    if err := os.write_entire_file(fmt.tprintf("%s/host.odin", directory), transmute([]u8)source); err != nil { fail(fmt.tprintf("cannot write the host of %s: %v", library, err)) }
    // the sound of Karl2D needs its two scripts, also for a demo that plays nothing: the module imports them
    copy_files: [dynamic]string
    scripts: [dynamic]string
    append(&copy_files, "karl2d/audio_backend_web_audio.js", "karl2d/audio_backend_web_audio_processor.js")
    append(&scripts, "audio_backend_web_audio.js")
    imports: string = "...karl2dAudioJsImports"
    start: string = "setKarl2dAudioWasmMemory(exports.memory);"
    for script in SCRIPTS {
        if script.library != library { continue }
        append(&copy_files, script.file)
        append(&scripts, script.file[strings.last_index_byte(script.file, '/') + 1:])
        imports = fmt.aprintf("%s, ...%s", imports, script.imports)
        start = fmt.aprintf("%s %s(exports.memory);", start, script.set_memory)
    }
    return {
        source_directory = directory,
        title = fmt.aprintf("%s demo", library),
        copy_files = copy_files[:],
        scripts = scripts[:],
        imports_js = fmt.aprintf("{{ %s }}", imports),
        start_js = start,
        odin_arguments = odin_arguments,
    }
}

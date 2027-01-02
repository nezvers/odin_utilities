// A library's demo as a web page, without writing anything in the library. Run from any folder:
//
//   odin run demo_kit/tool/web -- tilemap tween [--check] [--browser chrome|edge|firefox] [odin arguments such as -o:size]
//   odin run demo_kit/tool/web -- --all --check
//   odin run demo_kit/tool/web -- --list
//   odin run demo_kit/tool/web -- --all --scripts      (plays the input script of every demo in its page and fails on a failed check)
//   odin run demo_kit/tool/web -- --goldens            (the first screen of the pages of PICTURED has to look as the stored picture; --update-golden writes them)
//   odin run demo_kit/tool/web -- meshoptimizer --chooser [--browser firefox]   (clicks the open button of a page in a browser and answers its file chooser; CHOOSERS)
//   odin run demo_kit/tool/web -- --all --pictures web_demos/pictures      (checks, and saves <folder>/<library>.png of each page to look at)
//   odin run demo_kit/tool/web -- --all --phone                         (loads each page in Firefox on the Android phone over the cable: it has to start and draw at least half of what phone_pages.txt stores; --update-phone writes that file; --scripts plays the scripts of every demo of the page on the phone; --touch also taps the demo menu of the page with a finger event and wants the list to open and the demo to change; a page that passed and was built the same is not loaded again, --again loads it anyway)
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
import "core:hash"
import "core:os"
import "core:path/slashpath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:testing"
import kit "../.."
import cross "../../../cross_platform_development"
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
// pages whose scripts take longer in the software renderer of a headless browser (WebGL on the CPU). None now: a page that was slow there
// plays a shorter script of what the web can break, and its desktop runs test the rest (2026-12-26: box3d_physics 1 200 s -> about 30 s,
// particles_gpu_2d 492 s -> 7 s). Prefer that to a longer time here.
SLOW_SCRIPTS :: [0]struct { library: string, ms: int }{}
SCRIPT_STEPS :: 4
// Pages bound by fill rate get at most this many device pixels per CSS pixel (web_build max_pixel_ratio): a phone has 3, a canvas of 1080 x 1848, and box3d_physics took
// 558 ms a frame there, 148 ms at 1.5 (2026-12-31). A screen with a ratio of 1 or 2 is not changed by it. Add a page when it is slow on the phone and the time follows the pixels
// (`DEMO_PHONE_DPR`), not for CPU bound ones (`gaussian_splats` takes 860 ms at any ratio).
PIXEL_RATIO_CAPS :: [?]struct { library: string, ratio: f32 }{
    {"box3d_physics", 1.5},
}

pixelRatioCap :: proc(library: string) -> f32 {
    for cap in PIXEL_RATIO_CAPS {
        if cap.library == library { return cap.ratio }
    }
    return 0
}

main :: proc() {
    // the paths are relative to odin_utilities
    _ = os.set_working_directory(#directory + "../../..")
    libraries: [dynamic]string
    odin_arguments: [dynamic]string
    all, list, check, scripts, goldens, update_golden, chooser, phone, update_phone, touch, again: bool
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
        case "--phone": phone = true
        case "--touch": phone, touch = true, true
        case "--update-phone": phone, update_phone = true, true
        case "--again": again = true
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
    phone_link: cross.Termux_Link
    phone_device: cross.Android_Device
    phone_shares: [dynamic]PhoneShare
    if phone {
        problem: string
        phone_link, phone_device, problem = cross.AndroidLinkAdb(cross.Tools(), cross.ToolsDir())
        if problem != "" { fail(problem) }
        phone_shares = phoneShares()
    }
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
                code: int = chooserDrive(entry, web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory, browser.? or_else .CHROME)
                if code == 3 { unchecked += 1 } else if code != 0 { failures += 1 }
            }
            if !found { fail(fmt.tprintf("%s has no chooser check (CHOOSERS in chooser.odin)", library)) }
            continue
        }
        if phone && scripts {
            // the page was built to play its scripts: the phone plays them and the console comes back through the wrapper page
            log, ended, report := cross.AndroidPageScripts(phone_link.adb, phone_device, web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory, kit.TEST_QUEUE_DONE, scriptsMs(library) * PHONE_SCRIPTS_SLOWER)
            if ended && scriptsPassed(log) {
                fmt.printfln("ok   %-20s phone scripts passed: %s", library, checksText(log))
            } else {
                fmt.printfln("FAIL %-20s phone scripts: %s", library, report if !ended else "a script failed")
                if ended { printReport(log) }
                if os.get_env("DEMO_PHONE_LOG", context.temp_allocator) != "" { fmt.println(log) } // everything the page printed: shader logs and errors too
                failures += 1
            }
            continue // no free_all of the temp memory here: the path of adb lives in it
        }
        if phone {
            flat_name: string = config.source_directory[len(OUTPUT) + 1:]
            stored: cross.Page_Baseline = phoneShareOf(phone_shares[:], flat_name)
            // a page that starts with another demo than the stored one (-define:DEMO_FIRST) has its own picture: nothing stored fits it
            other_demo: bool
            for argument in odin_arguments { if strings.has_prefix(argument, "-define:DEMO_FIRST=") { other_demo = true } }
            if update_phone || other_demo { stored = {} } else { stored.share *= PHONE_SHARE_KEPT }
            page_folder: string = web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory
            // the page as built, the phone and what it is held to are the same as at the last pass: loading it again would say the same (`--again` loads it anyway)
            pass_key: string = pagePassKey(page_folder, phone_device.serial, touch, stored)
            pass_file: string = fmt.tprintf("%s/phone.passed", config.source_directory)
            kept: bool = !again && !update_phone && pagePassRead(pass_file, pass_key)
            if kept {
                fmt.printfln("ok   %-20s phone: unchanged since it passed on this phone (not loaded; --again loads it)", library)
            } else {
                ok, report, share := cross.AndroidPageCheck(phone_link.adb, phone_device, page_folder, stored = stored, touch = touch)
                if ok {
                    fmt.printfln("ok   %-20s phone: %s", library, report)
                    if !other_demo { phoneShareSet(&phone_shares, flat_name, share) }
                    pagePassWrite(pass_file, pass_key, true)
                } else {
                    fmt.printfln("FAIL %-20s phone: %s", library, report)
                    pagePassWrite(pass_file, pass_key, false)
                    failures += 1
                }
            }
            if !check { continue }
        }
        if !check {
            fmt.printfln("ok   %-20s %s", library, web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory)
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
        result: web_build.WebBuildCheckResult = web_build.WebBuildCheck(config, browser = browser, min_colors = DRAWN_COLORS, golden = picture, update_golden = write_picture, golden_share = GOLDEN_SHARE_PROPORTIONAL_TEXT if library == "reports" else GOLDEN_SHARE, until_log = kit.TEST_QUEUE_DONE if scripts else "", until_ms = scriptsMs(library))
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
    if update_phone && failures == 0 { phoneSharesWrite(phone_shares[:]) }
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

// The files beside the main of demo_karl2d, as part of the host package (`OUTPUT/<flat>`, two folders below the root whatever the library's depth).
// Every relative path in them is re-pointed (`relocatePaths`), so imports and #load paths keep their target.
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
        text = relocatePaths(text, library)
        writeChanged(fmt.tprintf("%s/%s", directory, entry.name), text)
    }
}

// Every string literal that is a relative path (`".."`, `"../..."`) in a file of `<library>/demo_karl2d`, written again from a folder two levels
// below the root: resolved against the demo's folder, then `../../` in front. Replacing the `../` prefixes did it for a library one folder
// deep only: `particles/particles_gpu_2d` kept a `..` too many in `"../../../karl2d"`.
relocatePaths :: proc(text, library: string, allocator := context.temp_allocator) -> string {
    out: strings.Builder = strings.builder_make(allocator)
    rest: string = text
    for {
        at: int = strings.index(rest, `"..`)
        if at < 0 { break }
        strings.write_string(&out, rest[:at + 1])
        rest = rest[at + 1:]
        end: int = strings.index_byte(rest, '"')
        literal: string = rest[:end] if end >= 0 else ""
        if end < 0 || (literal != ".." && !strings.has_prefix(literal, "../")) { continue }
        resolved: string = slashpath.join({library, "demo_karl2d", literal}, context.temp_allocator)
        trailing: string = "/" if strings.has_suffix(literal, "/") else ""
        fmt.sbprintf(&out, "../../%s%s", resolved, trailing)
        rest = rest[end:]
    }
    strings.write_string(&out, rest)
    return strings.to_string(out)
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
        if assigns || chooses || installs(statement) { fmt.sbprintfln(&lines, "    %s", statement) }
    }
    return strings.to_string(lines), options
}

scriptsMs :: proc(library: string) -> int {
    for slow in SLOW_SCRIPTS {
        if slow.library == library { return slow.ms }
    }
    return SCRIPTS_MS
}

// A call of a proc of the desktop package without arguments (`particlesInstall()`): the proc is in the copied files, and it is where a demo
// that sets several hooks installs them. Before it was taken over, the particle pages ran their scripts without the GPU drawer.
installs :: proc(statement: string) -> bool {
    if !strings.has_suffix(statement, "()") { return false }
    name: string = statement[:len(statement) - 2]
    if len(name) == 0 { return false }
    for c in name {
        if !(c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')) { return false }
    }
    return true
}

// A file of the host package, written only when it differs: two runs at once (tool/test of two agents) make the same text, and a rewrite could be read
// half written by the compiler of the other run. What is served goes to a folder per run (web_build WEB_BUILD_OUT).
writeChanged :: proc(path: string, text: string) {
    now, _ := os.read_entire_file(path, context.temp_allocator)
    if string(now) == text { return }
    if err := os.write_entire_file(path, transmute([]u8)text); err != nil { fail(fmt.tprintf("cannot write %s: %v", path, err)) }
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
    writeChanged(fmt.tprintf("%s/host.odin", directory), source)
    // the sound of Karl2D needs its two scripts, also for a demo that plays nothing: the module imports them
    copy_files: [dynamic]string
    scripts: [dynamic]string
    append(&copy_files, "karl2d/audio_backend_web_audio.js", "karl2d/audio_backend_web_audio_processor.js")
    append(&scripts, "audio_backend_web_audio.js")
    // the on-screen keyboard of a touch device: a hidden input, see glue_karl2d/keyboard_web.js
    append(&copy_files, "demo_kit/glue_karl2d/keyboard_web.js")
    append(&scripts, "keyboard_web.js")
    arguments: [dynamic]string
    append(&arguments, ..odin_arguments)
    append(&arguments, "-define:DEMO_WEB_KEYBOARD=true")
    imports: string = "...karl2dAudioJsImports, ...demoKitKeyboardJsImports"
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
        odin_arguments = arguments[:],
        max_pixel_ratio = pixelRatioCap(library),
    }
}

@(test)
relocate_paths_keeps_the_targets_at_any_depth :: proc(t: ^testing.T) {
    one: string = `import gp ".."` + "\n" + `import k2 "../../karl2d"` + "\n" + `import gk "../glue_karl2d"` + "\n" + `data :: #load("../../assets/a.png")`
    testing.expect_value(t, relocatePaths(one, "tilemap"),
        `import gp "../../tilemap"` + "\n" + `import k2 "../../karl2d"` + "\n" + `import gk "../../tilemap/glue_karl2d"` + "\n" + `data :: #load("../../assets/a.png")`)
    two: string = `import gp ".."` + "\n" + `import k2 "../../../karl2d"` + "\n" + `import demo_common "../demo_common"` + "\n" + `path :: "../"`
    testing.expect_value(t, relocatePaths(two, "particles/particles_gpu_2d"),
        `import gp "../../particles/particles_gpu_2d"` + "\n" + `import k2 "../../karl2d"` + "\n" + `import demo_common "../../particles/particles_gpu_2d/demo_common"` + "\n" + `path :: "../../particles/particles_gpu_2d/"`)
    // a string that only starts with dots is no path, and text without paths stays as it was
    testing.expect_value(t, relocatePaths(`s := "...and more"`, "tilemap"), `s := "...and more"`)
}

@(test)
a_page_in_the_cap_table_gets_its_ratio_and_others_none :: proc(t: ^testing.T) {
    testing.expect_value(t, pixelRatioCap("box3d_physics"), 1.5)
    testing.expect_value(t, pixelRatioCap("tilemap"), 0)
}

@(test)
installs_takes_a_bare_call_only :: proc(t: ^testing.T) {
    testing.expect(t, installs("particlesInstall()"))
    testing.expect(t, !installs("kit_karl2d.Run(\"x\", demo_common.demos[:])"))
    testing.expect(t, !installs("setup(arguments)"))
    testing.expect(t, !installs("()"))
}

// --- a page that passed on the phone is not loaded again while nothing changed: the key is the content of every file of the built page (the wasm, the scripts, the html), the phone, the touch
// check and the values the page is held to. The file lives in the git ignored folder of the page's host package. Firefox on the phone is not in it: `--again` after updating it. ---
pagePassKey :: proc(folder, serial: string, touch: bool, stored: cross.Page_Baseline) -> string {
    state: u64 = 0xcbf29ce484222325
    pageHash(&state, folder, "", 0)
    return fmt.tprintf("%x|%s|%v|%v %x %v", state, serial, touch, stored.share, stored.cells, stored.frame_ms)
}

pageHash :: proc(state: ^u64, path, shown: string, depth: int) {
    entries, error := os.read_all_directory_by_path(path, context.temp_allocator)
    if error != nil || depth > 6 { return }
    names: [dynamic]string
    names.allocator = context.temp_allocator
    for entry in entries { append(&names, entry.name) }
    slice.sort(names[:])
    for name in names {
        full: string = fmt.tprintf("%s/%s", path, name)
        label: string = fmt.tprintf("%s/%s", shown, name)
        state^ = hash.fnv64a(transmute([]byte)label, state^)
        if os.is_directory(full) {
            pageHash(state, full, label, depth + 1)
        } else if data, read_error := os.read_entire_file(full, context.temp_allocator); read_error == nil {
            state^ = hash.fnv64a(data, state^)
        }
    }
}

pagePassRead :: proc(file, key: string) -> bool {
    data, error := os.read_entire_file(file, context.temp_allocator)
    return error == nil && strings.trim_space(string(data)) == key
}

pagePassWrite :: proc(file, key: string, passed: bool) {
    if passed { _ = os.write_entire_file(file, key) } else { os.remove(file) }
}

// --- the phone: what a page drew when it was last stored (phone_pages.txt: `<page folder name> <share of the page area that is not background> <hex mask of the 8 x 8 cells that hold ink>`) ---

PHONE_PAGES :: #load("phone_pages.txt", string)
PHONE_SCRIPTS_SLOWER :: 3 // the phone gets this many times the time a script needs on the computer
PHONE_SHARE_KEPT :: 0.5 // a page has to draw at least this part of what is stored: an animation or a changed demo moves it a little, a half drawn page a lot

PhoneShare :: struct {
    name:     string,
    baseline: cross.Page_Baseline,
}

phoneShares :: proc() -> [dynamic]PhoneShare {
    shares: [dynamic]PhoneShare
    text: string = PHONE_PAGES
    for line in strings.split_lines_iterator(&text) {
        fields: []string = strings.fields(line, context.temp_allocator)
        if len(fields) < 2 || strings.has_prefix(fields[0], "#") { continue }
        value, _ := strconv.parse_f32(fields[1])
        cells: u64
        if len(fields) >= 3 { cells, _ = strconv.parse_u64_of_base(fields[2], 16) } // a line without the mask only holds the share
        frame_ms: f32
        if len(fields) >= 4 { frame_ms, _ = strconv.parse_f32(fields[3]) } // and one without the frame time asks nothing about it
        append(&shares, PhoneShare{strings.clone(fields[0]), {value, cells, frame_ms}})
    }
    return shares
}

phoneShareOf :: proc(shares: []PhoneShare, name: string) -> cross.Page_Baseline {
    for entry in shares {
        if entry.name == name { return entry.baseline }
    }
    return {} // not stored yet: only "starts and draws" is asked
}

phoneShareSet :: proc(shares: ^[dynamic]PhoneShare, name: string, baseline: cross.Page_Baseline) {
    for &entry in shares {
        if entry.name == name {
            entry.baseline = baseline
            return
        }
    }
    append(shares, PhoneShare{strings.clone(name), baseline})
}

phoneSharesWrite :: proc(shares: []PhoneShare) {
    sorted: []PhoneShare = slice.clone(shares, context.temp_allocator)
    slice.sort_by(sorted, proc(a, b: PhoneShare) -> bool { return a.name < b.name })
    out: strings.Builder = strings.builder_make(context.temp_allocator)
    strings.write_string(&out, "# The share of the page area (below the status bar and the toolbar of Firefox on the phone) that is not the page's background colour, per page. `--phone` holds a page to half of it. The hex number is the mask of the 8 x 8 cells of that area that hold ink (bit row * 8 + column): 60 % of those cells have to keep ink. The last number is the average milliseconds between two animation frames (1 s after the start, up to 90 frames): a page may take 1.5 times that plus 4 ms.\n# Written by `odin run demo_kit/tool/web -- --all --update-phone`.\n")
    for entry in sorted { fmt.sbprintfln(&out, "%s %.4f %x %.1f", entry.name, entry.baseline.share, entry.baseline.cells, entry.baseline.frame_ms) }
    if os.write_entire_file(#directory + "phone_pages.txt", strings.to_string(out)) != nil { fail("phone_pages.txt could not be written") }
    fmt.printfln("%d pages stored in phone_pages.txt", len(sorted))
}

@(test)
test_the_stored_shares_are_read_and_replaced :: proc(t: ^testing.T) {
    shares: [dynamic]PhoneShare
    phoneShareSet(&shares, "tilemap", {0.1, 1, 0})
    phoneShareSet(&shares, "tilemap", {0.2, 0xf0, 12.5})
    testing.expect_value(t, len(shares), 1)
    testing.expect_value(t, phoneShareOf(shares[:], "tilemap"), cross.Page_Baseline{0.2, 0xf0, 12.5})
    testing.expect_value(t, phoneShareOf(shares[:], "other"), cross.Page_Baseline{})
}

@(test)
test_a_pass_is_kept_only_for_the_same_page :: proc(t: ^testing.T) {
    folder: string = fmt.tprintf("%s/web_pass_test_%d", os.get_env("TEMP", context.temp_allocator) if os.get_env("TEMP", context.temp_allocator) != "" else "/tmp", os.get_pid())
    testing.expect(t, os.make_directory_all(folder) == nil || os.exists(folder))
    defer os.remove_all(folder)
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/a.wasm", folder), "one") == nil)
    stored: cross.Page_Baseline = {0.2, 0xf0, 12.5}
    key: string = pagePassKey(folder, "phone", false, stored)
    file: string = fmt.tprintf("%s.passed", folder)
    defer os.remove(file)
    testing.expect(t, !pagePassRead(file, key), "nothing passed yet")
    pagePassWrite(file, key, true)
    testing.expect(t, pagePassRead(file, key))
    testing.expect(t, pagePassRead(file, pagePassKey(folder, "phone", false, stored)), "the pass file is beside the page, not in it")
    testing.expect(t, !pagePassRead(file, pagePassKey(folder, "other phone", false, stored)))
    testing.expect(t, !pagePassRead(file, pagePassKey(folder, "phone", true, stored)), "the touch check is another check")
    testing.expect(t, os.write_entire_file(fmt.tprintf("%s/a.wasm", folder), "two") == nil)
    testing.expect(t, !pagePassRead(file, pagePassKey(folder, "phone", false, stored)), "another build")
    pagePassWrite(file, key, false)
    testing.expect(t, !pagePassRead(file, key))
}

package main

// `--android`: the tests of the selected packages on the Android phone. Which packages, and what a result means for the run, is decided here; the state of the phone and the
// computer (adb, the phone, the Termux link, building for ARM64, copy, run, remove) is the library `cross_platform_development`'s (android_tests.odin), which names no package.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:testing"
import "core:time"

import cross "../../cross_platform_development"
import dirs "../../make_directories"
import web_build "../../web_build"

ANDROID_SKIP :: #load("android_skip.txt", string)
ANDROID_DEMO_SKIP :: #load("android_demo_skip.txt", string)
ANDROID_DEMO_SMOKE_SECONDS :: 15        // a demo that is started and still runs after this long: the window, the GL context, the shaders and the files of the device work
ANDROID_DEMO_SECONDS :: 1500            // the script of a demo must end within this (software OpenGL: about 0.3 s a frame of a 3D demo, first_person_controller on Karl2D needs 13 minutes)
ANDROID_DEMO_DEFINES :: #load("android_demo_defines.txt", string)

// Why a package is not tried on the phone ("" when it is): the first entry of android_skip.txt that matches
androidSkipReason :: proc(dir: string, list: string = ANDROID_SKIP) -> string {
    rest: string = list
    for line in strings.split_lines_iterator(&rest) {
        text: string = strings.trim_space(line)
        if text == "" || text[0] == '#' { continue }
        gap: int = strings.index(text, "  ")
        pattern: string = text if gap < 0 else text[:gap]
        reason: string = "" if gap < 0 else strings.trim_space(text[gap:])
        matched: bool
        switch {
        case strings.has_prefix(pattern, "*/"): matched = dir == pattern[2:] || strings.has_suffix(dir, pattern[1:])
        case strings.has_suffix(pattern, "/"): matched = strings.has_prefix(dir, pattern)
        case: matched = dir == pattern
        }
        if matched { return reason if reason != "" else "not for a phone" }
    }
    return ""
}

// The first vendor import that the copy of Odin for the phone has no ARM64 library for ("" when all are there). Built for the phone (cross_platform_development
// `AndroidOdinRoot`): stb, Box2D, Box3D; the rest (raylib, miniaudio, SDL, ...) needs a window or a device the tests cannot have there.
androidUnsupportedVendor :: proc(imports: []string) -> string {
    for target in imports {
        if strings.has_prefix(target, "vendor:stb/") || target == "vendor:box2d" || target == "vendor:box3d" { continue }
        return target
    }
    return ""
}

// The `-define:` values a demo is built with on the phone: lines `<package> NAME=value` of android_demo_defines.txt.
androidDemoDefines :: proc(dir: string) -> []string {
    found: [dynamic]string = make([dynamic]string, context.temp_allocator)
    rest: string = ANDROID_DEMO_DEFINES
    for line in strings.split_lines_iterator(&rest) {
        text: string = strings.trim_space(line)
        if text == "" || text[0] == '#' { continue }
        gap: int = strings.index_byte(text, ' ')
        if gap > 0 && text[:gap] == dir { append(&found, strings.trim_space(text[gap:])) }
    }
    return found[:]
}

// The tests of a package that are about the device, not about the code: procs named `test_device_...` in the package folder (the code is tested where it is written, the phone adds
// what only a device shows: the processor (SIMD, floats, threads), a C library built for ARM64, the file system, the clock, the GPU). "package.name" for the runner's names.
androidDeviceChecks :: proc(dir: string) -> []string {
    entries, error := os.read_all_directory_by_path(dir, context.temp_allocator)
    if error != nil { return nil }
    names: [dynamic]string
    names.allocator = context.temp_allocator
    for entry in entries {
        if entry.type == .Directory || !strings.has_suffix(entry.name, ".odin") { continue }
        data, read_error := os.read_entire_file(entry.fullpath, context.temp_allocator)
        if read_error != nil { continue }
        append(&names, ..androidDeviceCheckNames(string(data)))
    }
    return names[:]
}

// The names of the device checks in one source text, each with the name of the package of that file
androidDeviceCheckNames :: proc(source: string) -> []string {
    package_name: string
    found: [dynamic]string
    found.allocator = context.temp_allocator
    rest: string = source
    for line in strings.split_lines_iterator(&rest) {
        if strings.has_prefix(line, "package ") { package_name = strings.trim_space(line[len("package "):]) }
        if !strings.has_prefix(line, "test_device_") { continue }
        end: int = strings.index_any(line, " :")
        if end > 0 && package_name != "" { append(&found, fmt.tprintf("%s.%s", package_name, line[:end])) }
    }
    return found[:]
}

// The demo whose script plays on the phone for a selected `<library>/demo_common` package: `<library>/demo_raylib` (the same demos, in a window of Termux:X11). "" for any other package.
androidDemoOf :: proc(dir: string, framework := "raylib") -> string {
    if !strings.has_suffix(dir, "/demo_common") { return "" }
    demo: string = fmt.tprintf("%s/demo_%s", strings.trim_suffix(dir, "/demo_common"), framework)
    return demo if os.exists(demo) else ""
}

// The Karl2D demo of a library as a native Android program (an APK, real touch, the phone's own GL and window system, no Termux): built, installed and started; it has to draw
// (`full`: its scripts play inside the program, minus the demos of `<library>/demo_common/phone_skip.txt`). A demo that does not build for Android is a failure: it is the device part.
androidPlayApk :: proc(link: cross.Termux_Link, device: cross.Android_Device, dir, demo: string, full: bool) -> (passed, failed, unchecked: int) {
    // the plain entries of the list (a demo that needs the Odin compiler or a desktop) hold for the APK too; `<dir>#karl2d` is for a reason that is the APK's own
    reason: string = androidSkipReason(dir, ANDROID_DEMO_SKIP)
    if reason == "" { reason = androidSkipReason(fmt.tprintf("%s#karl2d", dir), ANDROID_DEMO_SKIP) }
    if reason != "" {
        fmt.printfln("skip %-28s karl2d apk: %s", dir, reason)
        return 0, 0, 1
    }
    root, _ := filepath.abs(fmt.tprintf("%s../..", #directory), context.temp_allocator)
    report: strings.Builder = strings.builder_make(context.temp_allocator)
    started: time.Time = time.now()
    defines: [dynamic]string
    defines.allocator = context.temp_allocator
    for value in androidDemoDefines(dir) { append(&defines, fmt.tprintf("-define:%s", value)) }
    failure: string = cross.AndroidApkRun(link.adb, device, root, link.dir, demo, &report, defines[:], false, 1500 if full else 0)
    what: string = "apk script" if full else "apk start"
    // a C library of the demo that is not built for Android (Box2D, Box3D, ...): nothing of the demo's own is wrong, as with the Termux path
    if strings.contains(failure, "Compile time panic") {
        fmt.printfln("skip %-28s karl2d apk: a vendor or C library of the demo is not built for Android", dir)
        return 0, 0, 1
    }
    if failure == "" {
        fmt.printfln("ok   %-28s karl2d %s on the phone (%.0f s)", dir, what, time.duration_seconds(time.since(started)))
        return 1, 0, 0
    }
    fmt.printfln("FAIL %-28s karl2d %s did not pass on the phone: %s", dir, what, failure)
    lines: []string = strings.split_lines(strings.to_string(report), context.temp_allocator)
    // the failed checks first (they may be far above the end of a long report), then the last lines for the context
    for line in lines { if strings.contains(line, "failed on") || strings.contains(line, "check failed") || strings.contains(line, "FAILED") { fmt.printfln("     %s", strings.trim_space(line)) } }
    for line in lines[max(0, len(lines) - 6):] { if line != "" { fmt.printfln("     %s", line) } }
    return 0, 1, 0
}

// Plays the script of one demo on the phone. The window system is tried once (`window_ok`): without it every demo is unchecked, not failed.
androidPlayDemo :: proc(link: cross.Termux_Link, dir, demo: string, window_ok: ^int, framework := "raylib", again := false, full := false) -> (passed, failed, unchecked: int) {
    reason: string = androidSkipReason(dir, ANDROID_DEMO_SKIP)
    if framework == "karl2d" && reason == "" { reason = androidSkipReason(fmt.tprintf("%s#karl2d", dir), ANDROID_DEMO_SKIP) }
    if reason != "" {
        fmt.printfln("skip %-28s %s demo script: %s", dir, framework, reason)
        return 0, 0, 1
    }
    if window_ok^ == 0 {
        report, problem := cross.AndroidX11Check(link, proc(line: string) {})
        window_ok^ = -1 if problem != "" else 1
        if problem != "" { fmt.printfln("no window system on the phone, the demo scripts are unchecked: %s %s", problem, report) }
    }
    if window_ok^ < 0 { return 0, 0, 1 }
    // by default the demo is only started (the device part: window, GL, shaders, files) and has to be still running after a while; the script plays with `--full`
    script: bool = full
    played: cross.Phone_Demo = cross.AndroidRunDemo(link, demo, ANDROID_DEMO_SECONDS if script else ANDROID_DEMO_SMOKE_SECONDS, script, androidDemoDefines(dir), again)
    what: string = "demo script" if script else "demo start"
    if played.ran {
        if played.kept {
            fmt.printfln("ok   %-28s %s %s unchanged since it passed on this phone (not run; --again runs it)", dir, framework, what)
            return 1, 0, 0
        }
        fmt.printfln("ok   %-28s %s %s on the phone%s", dir, framework, what, fmt.tprintf(" (the window showed %d colours)", played.colors) if !script && played.colors >= 0 else "")
        return 1, 0, 0
    }
    if !played.built && strings.contains(played.output, "Compile time panic") {
        fmt.printfln("skip %-28s %s: a vendor or C library of the demo is not built for ARM64", dir, framework)
        return 0, 0, 1
    }
    fmt.printfln("FAIL %-28s %s %s did not pass on the phone", dir, framework, what)
    // the verdict lines first (the exit code, what the window showed), then errors without the audio noise of a phone that has no sound card
    printed: int
    lines: []string = strings.split_lines(played.output, context.temp_allocator)
    for pass in 0 ..< 2 {
        for line in lines {
            verdict: bool = strings.contains(line, "EXIT=") || strings.contains(line, "the window")
            noise: bool = strings.contains(line, "ALSA lib") || strings.contains(line, "pcm_open") || strings.contains(line, "gamepad hotplugging")
            wanted: bool = verdict if pass == 0 else (!verdict && !noise && (strings.contains(line, "rror") || strings.contains(line, "failed") || strings.contains(line, "panic")))
            if !wanted { continue }
            fmt.printfln("     %s", strings.trim_right(line, " "))
            printed += 1
            if printed >= MAX_ERROR_LINES { break }
        }
    }
    return 0, 1, 0
}

// The web build tests start the Odin compiler, which the phone lacks, so what the phone adds is the page: a tiny program is built for the web here, served to the phone over the cable and
// loaded in Firefox, which must start it (`cross_dev android firefox-install` puts Firefox there). Without Firefox the step is unchecked, not failed.
androidPlayPage :: proc(link: cross.Termux_Link, dir: string) -> (passed, failed, unchecked: int) {
    device: cross.Android_Device = {serial = link.serial}
    if !cross.AndroidFirefoxThere(link.adb, device) {
        fmt.printfln("skip %-28s web page in Firefox: not installed on the phone (odin run cross_platform_development/tool/cross_dev -- android firefox-install)", dir)
        return 0, 0, 1
    }
    temp, temp_error := os.temp_directory(context.temp_allocator)
    if temp_error != nil { return 0, 1, 0 }
    source: string = fmt.tprintf("%s/odin_utilities_android_page_%d", temp, os.get_pid())
    os.remove_all(source)
    defer os.remove_all(source)
    if dirs.DirsMake(source) != nil { return 0, 1, 0 }
    program :: "package tiny\n\ninit :: proc() {}\n\nstep :: proc() -> bool {\n\treturn true\n}\n\nshutdown :: proc() {}\n"
    if os.write_entire_file(fmt.tprintf("%s/tiny.odin", source), program) != nil { return 0, 1, 0 }
    config: web_build.WebBuildConfig = {source_directory = source, title = "Tiny"}
    if !web_build.WebBuild(config) {
        fmt.printfln("FAIL %-28s web page in Firefox: the page was not built", dir)
        return 0, 1, 0
    }
    ok, report, _ := cross.AndroidPageCheck(link.adb, device, web_build.WebBuildGetPaths(config, context.temp_allocator).output_directory, min_colors = 0) // the tiny page draws nothing: it only has to start
    if ok {
        fmt.printfln("ok   %-28s web page started in Firefox on the phone", dir)
        return 1, 0, 0
    }
    fmt.printfln("FAIL %-28s web page in Firefox: %s", dir, report)
    return 0, 1, 0
}

// The libraries that have a demo for the web (`demo_kit/tool/web -- --list`), asked once per run
androidWebList :: proc() -> []string {
    code, output, err := runToFile({command = {"odin", "run", "demo_kit/tool/web", "--", "--list"}}, "android_web_list.txt")
    if err != nil || code != 0 { return nil }
    return strings.split_lines(output, context.temp_allocator)
}

// The web page of the demo of a library, built here and loaded in Firefox on the phone: it has to start and draw at least half of what `demo_kit/tool/web/phone_pages.txt` stores
// (`demo_kit/tool/web -- <library> --phone` does it; this runs it). A library without a web demo is not part of this step, and without Firefox on the phone it is unchecked.
androidPlayWebDemo :: proc(link: cross.Termux_Link, dir: string, web_list: ^[]string, firefox: ^int, again := false) -> (passed, failed, unchecked: int) {
    library: string = strings.trim_suffix(dir, "/demo_common")
    if web_list^ == nil { web_list^ = androidWebList() }
    listed: bool
    for entry in web_list^ {
        if entry == library { listed = true }
    }
    if !listed { return }
    if firefox^ == 0 { firefox^ = 1 if cross.AndroidFirefoxThere(link.adb, {serial = link.serial}) else -1 }
    if firefox^ < 0 {
        fmt.printfln("skip %-28s web page in Firefox: not installed on the phone (odin run cross_platform_development/tool/cross_dev -- android firefox-install)", dir)
        return 0, 0, 1
    }
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, "odin", "run", "demo_kit/tool/web", "--", library, "--phone")
    if again { append(&command, "--again") }
    // a page that has a finger test of its own starts with that demo and gets the touch checks (swipe over a list, drag, the demo menu): immediate_ui has the `touch` demo
    if library == "immediate_ui" { append(&command, "--touch", "-define:DEMO_FIRST=touch") }
    code, output, err := runToFile({command = command[:]}, "android_web_page.txt")
    if err == nil && code == 0 {
        fmt.printfln("ok   %-28s web page started and drew in Firefox on the phone", dir)
        return 1, 0, 0
    }
    fmt.printfln("FAIL %-28s web page in Firefox on the phone", dir)
    printed: int
    for line in strings.split_lines(output, context.temp_allocator) {
        if !strings.contains(line, "FAIL") && !strings.contains(line, "phone:") && !strings.contains(line, "rror") { continue }
        fmt.printfln("     %s", strings.trim_right(line, " "))
        printed += 1
        if printed >= MAX_ERROR_LINES { break }
    }
    return 0, 1, 0
}

androidRun :: proc(order: []string, packages: map[string]^Package, serial: string, forced: bool, start: time.Tick, demos := true, demos_only := false, again := false, full := false) {
    tools: []cross.Tool = cross.Tools()
    tools_dir: string = cross.ToolsDir()
    if tools_dir == "" { fail("no folder for the tools: set CROSS_DEV_DIR") }
    link, device, problem := cross.AndroidLink(tools, tools_dir, serial)
    termux: bool = problem == ""
    if !termux && strings.contains(problem, "Termux") {
        // the native steps (the APK of a Karl2D demo, a page in Firefox) need adb only: the others are unchecked, and the line says why
        fmt.printfln("%s (the steps that run in Termux are unchecked)", problem)
        link, device, problem = cross.AndroidLinkAdb(tools, tools_dir, serial)
    }
    if problem != "" {
        fmt.println(problem)
        os.exit(1)
    }
    fmt.printfln("phone %s", device.model)
    // what an earlier run left drawing is moved to the background first: killing a drawing program restarted the phone
    cross.AndroidStopOurs(link.adb, device)
    defer cross.AndroidStopOurs(link.adb, device)
    watch: Phone_Watch
    phoneWatchStart(&watch, link)
    failures, unchecked, passed, only_built: int
    window_ok: int          // 0: not tried yet, 1: Termux:X11 answers, -1: it does not
    web_list: []string      // the libraries that have a demo for the web, asked at the first demo
    firefox: int            // 0: not asked yet, 1: Firefox is on the phone, -1: it is not
    for dir in order {
        package_found: ^Package = packages[dir]
        // the scripts of the demos of a library are played in a window, instead of the unit tests of its demo_common package
        // --demos-only: a package without a demo is not part of this run (not counted either)
        if demos_only && androidDemoOf(dir) == "" { continue }
        if demo := androidDemoOf(dir); demo != "" && demos {
            ok, bad, skipped: int
            if termux {
                ok, bad, skipped = androidPlayDemo(link, dir, demo, &window_ok, again = again, full = full)
            } else {
                fmt.printfln("skip %-28s raylib demo: Termux does not answer", dir)
                skipped = 1
            }
            passed, failures, unchecked = passed + ok, failures + bad, unchecked + skipped
            if karl2d := androidDemoOf(dir, "karl2d"); karl2d != "" {
                ok, bad, skipped = androidPlayApk(link, device, dir, karl2d, full)
                passed, failures, unchecked = passed + ok, failures + bad, unchecked + skipped
            }
            ok, bad, skipped = androidPlayWebDemo(link, dir, &web_list, &firefox, again)
            passed, failures, unchecked = passed + ok, failures + bad, unchecked + skipped
            continue
        }
        if dir == "web_build" {
            // its unit tests start the Odin compiler (android_skip.txt): the phone gets the page step instead, also when the package is named
            if !demos_only {
                ok, bad, skipped := androidPlayPage(link, dir)
                passed, failures, unchecked = passed + ok, failures + bad, unchecked + skipped
            }
            continue
        }
        if !termux {
            fmt.printfln("skip %-28s Termux does not answer", dir)
            unchecked += 1
            continue
        }
        if reason := androidSkipReason(dir); reason != "" && !forced {
            fmt.printfln("skip %-28s %s", dir, reason)
            unchecked += 1
            continue
        }
        switch {
        case buildsOnlyForWeb(dir, package_found):
            fmt.printfln("skip %-28s builds only for the web", dir)
            unchecked += 1
            continue
        }
        if unsupported := androidUnsupportedVendor(package_found.vendor[:]); unsupported != "" {
            fmt.printfln("skip %-28s needs the vendor library %s, not built for the phone", dir, unsupported)
            unchecked += 1
            continue
        }
        if missing := androidPrograms(link, dir); missing != "" {
            failures += 1
            fmt.printfln("FAIL %-28s %s", dir, missing)
            continue
        }
        files, inside := androidFiles(dir)
        // the phone is for what only a device shows: the tests named test_device_ run, a package without one is built and linked for the phone (`--full`: every test)
        device_checks: []string = androidDeviceChecks(dir) if !full else nil
        build_only: bool = !full && len(device_checks) == 0
        result: cross.Android_Test = cross.AndroidTestPackage(link, dir, files = files, inside = inside, names = device_checks, build_only = build_only)
        if result.passed {
            fmt.printfln("ok   %-28s %s (%s)", dir, result.summary, result.timing)
            passed += 1
            if build_only { only_built += 1 }
            continue
        }
        if !result.built && strings.contains(result.output, "Compile time panic") {
            // a C library that is not built for ARM64: nothing of the package's own is wrong (as with --cross)
            fmt.printfln("skip %-28s a vendor or C library is not built for ARM64", dir)
            unchecked += 1
            continue
        }
        if !result.built && strings.contains(result.output, "no procedures with @(test)") {
            // a package whose tests are not built for this architecture (vector_font): nothing to run
            fmt.printfln("skip %-28s has no tests for ARM64", dir)
            unchecked += 1
            continue
        }
        failures += 1
        fmt.printfln("FAIL %-28s %s", dir, result.summary)
        printed: int
        for line in strings.split_lines(result.output, context.temp_allocator) {
            if !strings.contains(line, "rror") && !strings.contains(line, "FAIL") && !strings.contains(line, " - ") { continue }
            fmt.printfln("     %s", strings.trim_right(line, " "))
            printed += 1
            if printed >= MAX_ERROR_LINES { break }
        }
    }
    seconds: f64 = time.duration_seconds(time.tick_since(start))
    failures += phoneWatchEnd(&watch)
    if failures > 0 {
        fmt.printfln("FAILED: %d of %d packages fail on the phone (%d passed, %d unchecked, %.1f s)", failures, len(order), passed, unchecked, seconds)
        os.exit(1)
    }
    fmt.printfln("%d packages pass on the phone (%d of them only build for it: no device checks), %d are unchecked (%.1f s)", passed, only_built, unchecked, seconds)
}

@(test)
androidDeviceCheckNamesTest :: proc(t: ^testing.T) {
    source: string = "#+build !js\npackage box2d_odin\n\n@(test)\ntest_device_a_stack_settles :: proc(t: ^testing.T) {\n}\n\n@(test)\ntest_world_steps :: proc(t: ^testing.T) {\n}\n\n@(test)\ntest_device_threads:: proc(t: ^testing.T) {\n}\n"
    names: []string = androidDeviceCheckNames(source)
    testing.expect_value(t, len(names), 2)
    if len(names) == 2 {
        testing.expect_value(t, names[0], "box2d_odin.test_device_a_stack_settles")
        testing.expect_value(t, names[1], "box2d_odin.test_device_threads")
    }
    testing.expect_value(t, len(androidDeviceCheckNames("test_device_x :: proc() {}\n")), 0)   // no package line: no name the runner could find
    testing.expect_value(t, len(androidDeviceCheckNames("package x\n    test_device_indented :: proc() {}\n")), 0)
}

@(test)
androidDemoDefinesTest :: proc(t: ^testing.T) {
    testing.expect_value(t, len(androidDemoDefines("tilemap/demo_common")), 0)
    defines: []string = androidDemoDefines("box3d_physics/demo_common")
    testing.expect_value(t, len(defines), 1)
    if len(defines) == 1 { testing.expect_value(t, defines[0], "DEMO_SHORT=true") }
}

@(test)
androidDemoOfTest :: proc(t: ^testing.T) {
    testing.expect_value(t, androidDemoOf("demo_common"), "")
    testing.expect_value(t, androidDemoOf("tilemap/glue_raylib"), "")
    // the demos are looked for on disk: a slim worktree without tilemap has none to find (SKIPPED says so, the full checkout runs it)
    if os.exists("tilemap/demo_raylib") {
        testing.expect_value(t, androidDemoOf("tilemap/demo_common"), "tilemap/demo_raylib")
        testing.expect_value(t, androidDemoOf("tilemap/demo_common", "karl2d"), "tilemap/demo_karl2d")
    } else {
        fmt.println("SKIPPED: tilemap is not checked out (slim worktree)")
    }
    testing.expect_value(t, androidDemoOf("nowhere_at_all/demo_common"), "")
    testing.expect_value(t, androidSkipReason("box3d_physics/demo_common", "box3d_physics/demo_common  slow\n"), "slow")
}

@(test)
androidVendorTest :: proc(t: ^testing.T) {
    testing.expect_value(t, androidUnsupportedVendor({}), "")
    testing.expect_value(t, androidUnsupportedVendor({"vendor:stb/image", "vendor:box2d", "vendor:box3d"}), "")
    testing.expect_value(t, androidUnsupportedVendor({"vendor:stb/image", "vendor:raylib", "vendor:miniaudio"}), "vendor:raylib")
}

@(test)
androidSkipTest :: proc(t: ^testing.T) {
    list: string = "# comment\n*/demo_common   a window\nopenfx/   host editor\nsound_effects  audio\n"
    testing.expect_value(t, androidSkipReason("tilemap/demo_common", list), "a window")
    testing.expect_value(t, androidSkipReason("demo_common", list), "a window")
    testing.expect_value(t, androidSkipReason("openfx/example", list), "host editor")
    testing.expect_value(t, androidSkipReason("sound_effects", list), "audio")
    testing.expect_value(t, androidSkipReason("sound_effects/x", list), "")
    testing.expect_value(t, androidSkipReason("tilemap", list), "")
    testing.expect_value(t, androidSkipReason("openfx", list), "")
}

// A package whose tests read files of the checkout (a model, a font, a fixture) lists them in `phone_files.txt` next to its sources, one path of the checkout per line (a folder or a
// file; keep it small: the files go over the cable; the folder of the package itself is added), and the word `inside` on a line of its own when the tests find their files by relative paths from the folder of the package
// (the packages that tool/test runs inside their own folder). They are copied to the phone before the tests run (`AndroidPutFiles`).
androidFiles :: proc(dir: string) -> (files: []string, inside: bool) {
    bytes, error := os.read_entire_file(fmt.tprintf("%s/phone_files.txt", dir), context.temp_allocator)
    if error != nil { return nil, false }
    list: [dynamic]string
    list.allocator = context.temp_allocator
    for line in strings.split_lines(string(bytes), context.temp_allocator) {
        text: string = strings.trim_space(line)
        if text == "" || text[0] == '#' { continue }
        if text == "inside" {
            inside = true
            continue
        }
        append(&list, text)
    }
    // the folder of the package too: a path made from `#directory + "../x"` goes through it, and a missing folder fails the lookup
    if len(list) > 0 { append(&list, dir) }
    return list[:], inside
}

// A package that starts a program of the repository in its tests (a stand-in for another program, built by the test with the compiler on a computer) lists it in
// `phone_programs.txt` next to its sources, one `<package of the program> <name>` per line: it is built for the phone and put there before the tests run, as a script
// that the test can start by path (`AndroidPutProgram`). The phone has no compiler.
androidPrograms :: proc(link: cross.Termux_Link, dir: string) -> string {
    bytes, error := os.read_entire_file(fmt.tprintf("%s/phone_programs.txt", dir), context.temp_allocator)
    if error != nil { return "" }
    for line in strings.split_lines(string(bytes), context.temp_allocator) {
        text: string = strings.trim_space(line)
        if text == "" || text[0] == '#' { continue }
        parts: []string = strings.fields(text, context.temp_allocator)
        if len(parts) != 2 { return fmt.tprintf("phone_programs.txt: want `<package> <name>`, got `%s`", text) }
        if problem := cross.AndroidPutProgram(link, parts[0], parts[1]); problem != "" { return problem }
    }
    return ""
}

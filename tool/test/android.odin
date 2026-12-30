package main

// `--android`: the tests of the selected packages on the Android phone. Which packages, and what a result means for the run, is decided here; the state of the phone and the
// computer (adb, the phone, the Termux link, building for ARM64, copy, run, remove) is the library `cross_platform_development`'s (android_tests.odin), which names no package.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"

import cross "../../cross_platform_development"

ANDROID_SKIP :: #load("android_skip.txt", string)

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

androidRun :: proc(order: []string, packages: map[string]^Package, serial: string, forced: bool, start: time.Tick) {
    tools: []cross.Tool = cross.Tools()
    tools_dir: string = cross.ToolsDir()
    if tools_dir == "" { fail("no folder for the tools: set CROSS_DEV_DIR") }
    link, device, problem := cross.AndroidLink(tools, tools_dir, serial)
    if problem != "" {
        fmt.println(problem)
        os.exit(1)
    }
    fmt.printfln("phone %s", device.model)
    failures, unchecked, passed: int
    for dir in order {
        package_found: ^Package = packages[dir]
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
        result: cross.Android_Test = cross.AndroidTestPackage(link, dir)
        if result.passed {
            fmt.printfln("ok   %-28s %s", dir, result.summary)
            passed += 1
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
    if failures > 0 {
        fmt.printfln("FAILED: %d of %d packages fail on the phone (%d passed, %d unchecked, %.1f s)", failures, len(order), passed, unchecked, seconds)
        os.exit(1)
    }
    fmt.printfln("%d packages pass on the phone, %d are unchecked (%.1f s)", passed, unchecked, seconds)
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

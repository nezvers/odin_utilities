package main

// `--android`: the tests of the selected packages on the Android phone. Which packages, and what a result means for the run, is decided here; the state of the phone and the
// computer (adb, the phone, the Termux link, building for ARM64, copy, run, remove) is the library `cross_platform_development`'s (android_tests.odin), which names no package.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

import cross "../../cross_platform_development"

androidRun :: proc(order: []string, packages: map[string]^Package, serial: string, start: time.Tick) {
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
        switch {
        case buildsOnlyForWeb(dir, package_found):
            fmt.printfln("skip %-28s builds only for the web", dir)
            unchecked += 1
            continue
        case len(package_found.vendor) > 0:
            fmt.printfln("skip %-28s needs the vendor library %s", dir, package_found.vendor[0])
            unchecked += 1
            continue
        }
        result: cross.Android_Test = cross.AndroidTestPackage(link, dir)
        if result.passed {
            fmt.printfln("ok   %-28s %s", dir, result.summary)
            passed += 1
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

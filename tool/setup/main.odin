package main

// Makes this checkout ready to build and run: the Karl2D checkout the `glue_karl2d` packages import, and what a window program needs from the computer
// (cross_platform_development: DesktopSetup). Running it again changes nothing that is already there.
//
//   odin run tool/setup                              gets and builds what is missing
//   odin run tool/setup -- --check                   changes nothing, says what is missing (exit 1)
//   odin run tool/setup -- quadtree/demo_karl2d      the same, then `odin run` of that package

import "core:fmt"
import "core:os"

import cross "../../cross_platform_development"

KARL2D_URL :: "https://github.com/nezvers/karl2d_fork.git"
KARL2D_BRANCH :: "render3d"

main :: proc() {
    check_only: bool
    run: string
    for argument in os.args[1:] {
        switch {
        case argument == "--check": check_only = true
        case argument[0] != '-' && run == "": run = argument
        case:
            fmt.eprintln("usage: odin run tool/setup -- [--check] [<package to run>]")
            os.exit(2)
        }
    }
    if !os.exists("tool/setup") {
        fmt.eprintln("run this from the odin_utilities folder: odin run tool/setup")
        os.exit(2)
    }
    ready: bool = karl2d(check_only)
    computer: cross.Computer = cross.ThisComputer()
    options: cross.Setup_Options = cross.ConsoleOptions("", false)
    ready = cross.DesktopSetup(&computer, &options, check_only) && ready
    if !ready { os.exit(1) }
    if run == "" || check_only { return }
    process, start_error := os.process_start({command = {"odin", "run", run}, stdin = os.stdin, stdout = os.stdout, stderr = os.stderr})
    if start_error != nil {
        fmt.eprintln("odin could not be started")
        os.exit(1)
    }
    state, _ := os.process_wait(process)
    os.exit(state.exit_code)
}

// `karl2d/`: the git submodule (the commit these libraries were tested with), or a link to a checkout kept elsewhere
karl2d :: proc(check_only: bool) -> bool {
    if os.exists("karl2d/karl2d.odin") { return true }
    fmt.println("missing: the Karl2D checkout in karl2d/")
    if check_only { return false }
    if os.exists(".gitmodules") && run({"git", "submodule", "update", "--init", "--depth", "1", "karl2d"}) && os.exists("karl2d/karl2d.odin") { return true }
    // a download without git history has no submodule to initialise: the branch tip is the best that is left
    if run({"git", "clone", "--branch", KARL2D_BRANCH, KARL2D_URL, "karl2d"}) { return true }
    fmt.printfln("  git could not get it: git submodule update --init karl2d (or git clone --branch %s %s karl2d)", KARL2D_BRANCH, KARL2D_URL)
    return false
}

run :: proc(command: []string) -> bool {
    process, start_error := os.process_start({command = command, stdout = os.stdout, stderr = os.stderr})
    if start_error != nil { return false }
    state, _ := os.process_wait(process)
    return state.exit_code == 0
}

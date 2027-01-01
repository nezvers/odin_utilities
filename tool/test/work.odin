package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import firewall_asked "../firewall/asked"

// Everything a run builds or logs goes into a folder of its own in the temp folder of the system (`os.temp_dir`, on every platform), never into the
// checkout: two runs at once (agents sharing a checkout, a push hook beside a run by hand) built `<package>_test_run.exe`, `web_stream.exe` and the
// hosts of random play under the same names, and one could not write what the other was running (Windows) or ran what the other was writing.
// The folder is removed at the end of a run, and kept when something failed (random play leaves the input of a failed seed there).
work_folder: string

@(private = "file")
out_count: int

@(private = "file")
asked_before: []string

// Makes the folder of this run; called once by `main` before any thread starts.
workStart :: proc() {
    temp, _ := os.temp_dir(context.allocator)
    work_folder = fmt.aprintf("%s/odin_utilities_test_%d", temp, os.get_pid())
    if !os.exists(work_folder) && os.make_directory_all(work_folder) != nil {
        fmt.eprintln("cannot make the folder of this run:", work_folder)
        os.exit(2)
    }
    asked_before = firewall_asked.Programs(firewallPart())
}

@(private = "file")
firewallPart :: proc() -> string {
    return fmt.tprintf("\\odin_utilities_test_%d\\", os.get_pid())
}

// The programs of this run that made Windows ask the person about the firewall: each is a failure
workFirewall :: proc(failures: ^int) {
    for program in firewall_asked.New(asked_before, firewall_asked.Programs(firewallPart())) {
        fmt.printfln("FAIL firewall: Windows asked the person about %s: it listens on all interfaces, a test has to bind 127.0.0.1 (AGENTS.md)", program)
        failures^ += 1
    }
}

// The end of a run: the folder goes, unless `keep` (a failure: what it holds may explain it).
workEnd :: proc(keep: bool) {
    if work_folder == "" { return }
    if keep {
        fmt.printfln("the files of this run are kept in %s", work_folder)
        return
    }
    os.remove_all(work_folder)
}

// A file of this run.
workPath :: proc(name: string, allocator := context.temp_allocator) -> string {
    return fmt.aprintf("%s/%s", work_folder, name, allocator = allocator)
}

// `odin run|build|test <package>` without an `-out:` would write its program into the working folder under the package's name: it gets one in the
// folder of this run, a name used once.
withOwnOut :: proc(command: []string) -> []string {
    if len(command) < 3 || command[0] != "odin" || !(command[1] == "run" || command[1] == "build" || command[1] == "test") { return command }
    for argument in command[3:] {
        if argument == "--" { break }
        if strings.has_prefix(argument, "-out:") { return command }
    }
    number: int = sync.atomic_add(&out_count, 1)
    flat, _ := strings.replace_all(strings.trim_right(command[2], "/\\."), "/", "_", context.allocator)
    if flat == "" { flat = "here" }
    result: []string = make([]string, len(command) + 1)
    copy(result, command[:3])
    result[3] = fmt.aprintf("-out:%s", workPath(fmt.tprintf("%s_%d.exe", flat, number)))
    copy(result[4:], command[3:])
    return result
}

@(test)
WithOwnOutTest :: proc(t: ^testing.T) {
    work_folder = "W"
    defer work_folder = ""
    run: []string = withOwnOut({"odin", "run", "noise/tool/webgl_check", "--", "chrome", "-out:not_ours"})
    testing.expect_value(t, len(run), 7)
    testing.expect(t, strings.has_prefix(run[3], "-out:W/noise_tool_webgl_check_") && strings.has_suffix(run[3], ".exe"), run[3])
    testing.expect_value(t, run[4], "--")
    testing.expect_value(t, run[6], "-out:not_ours")              // after `--` it is the program's own argument
    again: []string = withOwnOut({"odin", "run", "noise/tool/webgl_check"})
    testing.expect(t, again[3] != run[3], "a name used once")
    here: []string = withOwnOut({"odin", "test", ".", "-vet"})
    testing.expect(t, strings.has_prefix(here[3], "-out:W/here_"), here[3])
    // left as they are: an own -out, odin check, other programs
    testing.expect_value(t, len(withOwnOut({"odin", "build", "x", "-out:mine.exe"})), 4)
    testing.expect_value(t, len(withOwnOut({"odin", "check", "x"})), 3)
    testing.expect_value(t, len(withOwnOut({"git", "run", "x"})), 3)
}

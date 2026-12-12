package main

// The command line of cross_dev: what this computer can build and test for other systems, and getting what is missing.
//
//   odin run tool/cross_dev -- status
//   odin run tool/cross_dev -- setup                    walks through what is missing, waits for the manual steps
//   odin run tool/cross_dev -- setup --no-input         asks nothing: lists the steps, exit 1 when something is missing
//   odin run tool/cross_dev -- setup --interactive      asks even when the input does not look like a terminal (Git Bash's own window)
//   odin run tool/cross_dev -- linux-test <package> ... [--arch amd64]     the unit tests on Linux (ARM64 under QEMU), built here
//   odin run tool/cross_dev -- vm setup | start | stop | status            the Linux ARM64 machine
//   odin run tool/cross_dev -- vm run <command>         a command in the machine
//   odin run tool/cross_dev -- vm exec <command>        copies the project this runs in into the machine, then runs the command in it
//   odin run tool/cross_dev -- flash <file.bin> [address]                  to a board in its USB bootloader (Daisy bootloader: press RESET, then BOOT while the LED pulses)

import "core:fmt"
import "core:os"
import "core:strings"
import "core:terminal"

import cross "../.."

main :: proc() {
    command: string = os.args[1] if len(os.args) > 1 else "status"
    tools: []cross.Tool = cross.Tools()
    dir: string = cross.ToolsDir()
    if dir == "" {
        fmt.eprintln("no folder for the tools: set CROSS_DEV_DIR")
        os.exit(1)
    }
    switch command {
    case "status":
        out: strings.Builder = strings.builder_make(context.temp_allocator)
        cross.Status(tools, dir, &out)
        fmt.print(strings.to_string(out))
    case "setup":
        interactive: bool = terminal.is_terminal(os.stdin)
        for argument in os.args[2:] {
            switch argument {
            case "--no-input": interactive = false
            case "--interactive": interactive = true
            case:
                fmt.eprintln("unknown option", argument)
                os.exit(2)
            }
        }
        options: cross.Setup_Options = {dir = dir, interactive = interactive, read_line = read_line, open_page = open_page}
        result: cross.Setup_Result = cross.Setup(tools, &options)
        os.exit(1 if result.missing > 0 else 0)
    case "linux-test":
        os.exit(linux_test(os.args[2:], dir))
    case "vm":
        os.exit(machine(os.args[2:], tools, dir))
    case "flash":
        os.exit(flash(os.args[2:], tools, dir))
    case:
        usage()
    }
}

usage :: proc() {
    fmt.eprintln("usage: odin run tool/cross_dev -- status | setup | linux-test <package> ... | vm <setup|start|stop|status|run|exec> | flash <file.bin> [address]")
    os.exit(2)
}

// The folder of a tool, ends the program with what to do when it is missing
need :: proc(tools: []cross.Tool, id, dir: string) -> string {
    for tool in tools {
        if tool.id != id { continue }
        if found := cross.Find(tool, dir); found.ok { return found.folder }
        fmt.eprintfln("%s is missing: odin run tool/cross_dev -- setup", tool.name)
        os.exit(1)
    }
    fmt.eprintln("no such tool on this system:", id)
    os.exit(1)
}

linux_test :: proc(arguments: []string, dir: string) -> int {
    arch: cross.Linux_Arch = .ARM64
    packages: [dynamic]string
    for i := 0; i < len(arguments); i += 1 {
        if arguments[i] == "--arch" && i + 1 < len(arguments) {
            i += 1
            switch arguments[i] {
            case "amd64": arch = .AMD64
            case "arm64": arch = .ARM64
            case: usage()
            }
        } else {
            append(&packages, arguments[i])
        }
    }
    if len(packages) == 0 { usage() }
    out, _ := os.temp_dir(context.allocator)
    failed: int
    for package_ in packages {
        result: cross.Linux_Result = cross.LinuxTest({
            package_ = package_, arch = arch, arm_root = cross.LinuxArmRoot(dir), odin_flags = {"-strict-style", "-vet"},
            out_dir = fmt.tprintf("%s/cross_dev_linux/%s_%v", out, cross.ProjectName(package_), arch),
        })
        fmt.printfln("%s  %s  %s", "ok  " if result.ok else "FAIL", package_, result.summary if result.summary != "" else ("did not finish" if result.built else "does not build"))
        if !result.ok {
            failed += 1
            fmt.println(result.text)
        }
    }
    return 1 if failed > 0 else 0
}

machine :: proc(arguments: []string, tools: []cross.Tool, dir: string) -> int {
    if len(arguments) == 0 { usage() }
    vm: cross.Machine = {dir = cross.MachineDir(dir), qemu = need(tools, "qemu", dir)}
    switch arguments[0] {
    case "setup":
        return cross.MachineSetup(vm, cross.ReleaseOf(cross.Run({"odin", "version"}).text))
    case "start":
        return cross.MachineStart(vm)
    case "stop":
        return cross.MachineStop(vm)
    case "status":
        fmt.println("running" if cross.MachineAnswers(vm) else "not answering (vm start)", "-", vm.dir)
        return 0
    case "run":
        if len(arguments) < 2 { usage() }
        return cross.MachineRun(vm, strings.join(arguments[1:], " ", context.temp_allocator))
    case "exec":
        if len(arguments) < 2 { usage() }
        top: cross.Ran = cross.Run({"git", "rev-parse", "--show-toplevel"})
        root: string = strings.trim_space(top.text)
        if top.code != 0 {
            fmt.eprintln("run this inside the git project to copy")
            return 1
        }
        if !cross.MachineAnswers(vm) && cross.MachineStart(vm) != 0 { return 1 }
        if code := cross.MachineSync(vm, root); code != 0 { return code }
        return cross.MachineRun(vm, fmt.tprintf("cd ~/work/%s && %s", cross.ProjectName(root), strings.join(arguments[1:], " ", context.temp_allocator)))
    case:
        usage()
    }
    return 2
}

flash :: proc(arguments: []string, tools: []cross.Tool, dir: string) -> int {
    if len(arguments) == 0 { usage() }
    address: string = arguments[1] if len(arguments) > 1 else cross.DAISY_QSPI_ADDRESS
    text, ok := cross.BoardFlash(need(tools, "dfu_util", dir), arguments[0], address)
    fmt.println(text)
    fmt.println("written" if ok else "not written: is the board in its bootloader? On Windows its driver has to be WinUSB (the Zadig program sets it)")
    return 0 if ok else 1
}

// A line from the keyboard, byte by byte so nothing after the end of the line is taken
read_line :: proc(user: rawptr) -> (string, bool) {
    line: [dynamic]u8
    line.allocator = context.temp_allocator
    for {
        byte: [1]u8
        count, error := os.read(os.stdin, byte[:])
        if count == 0 || error != nil { return string(line[:]), len(line) > 0 }
        if byte[0] == '\n' { return strings.trim_right(string(line[:]), "\r"), true }
        append(&line, byte[0])
    }
}

open_page :: proc(user: rawptr, url: string) {
    command: []string = {"rundll32", "url.dll,FileProtocolHandler", url} when ODIN_OS == .Windows else ({"open", url} when ODIN_OS == .Darwin else {"xdg-open", url})
    if _, error := os.process_start({command = command}); error != nil {
        fmt.println("  could not open a browser, copy the address")
    }
}

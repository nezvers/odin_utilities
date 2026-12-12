#+build !js
// The walk through with the person at this program's own keyboard and screen, and the steps every program that works with a board takes the same way
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:terminal"

// `interactive` even when the input does not look like a terminal (Git Bash's own window)
ConsoleOptions :: proc(dir: string, interactive := false) -> Setup_Options {
    return {dir = dir, interactive = interactive || terminal.is_terminal(os.stdin), read_line = console_line, open_page = console_open}
}

// A line from the keyboard, byte by byte so nothing after the end of the line is taken
@(private)
console_line :: proc(user: rawptr) -> (string, bool) {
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

@(private)
console_open :: proc(user: rawptr, url: string) {
    command: []string = {"rundll32", "url.dll,FileProtocolHandler", url} when ODIN_OS == .Windows else ({"open", url} when ODIN_OS == .Darwin else {"xdg-open", url})
    if _, error := os.process_start({command = command}); error != nil { fmt.println("  could not open a browser, copy the address") }
}

// A probe for what can do with or without one: true when openocd is here and the chip answers, nothing is asked
ProbeIfThere :: proc(tools_dir: string) -> (probe: Probe, ok: bool) {
    for tool in Tools() {
        if tool.id != "openocd" { continue }
        found := Find(tool, tools_dir, context.allocator)
        if !found.ok { return }
        probe.openocd = found.folder
        _, problem, _ := ProbeIdentify(&probe)
        ok = problem == .NONE
    }
    return
}

// What a program does first: openocd is found (or a person is walked through getting it) and the chip answers (or they are walked through what keeps it from answering)
ProbeReady :: proc(probe: ^Probe, options: ^Setup_Options) -> (chip: Chip, ok: bool) {
    if probe.openocd == "" {
        for tool in Tools() {
            if tool.id != "openocd" { continue }
            if !Find(tool, options.dir).ok { Setup({tool}, options) }
            probe.openocd = Find(tool, options.dir, context.allocator).folder
        }
        if probe.openocd == "" {
            say(options, "openocd is missing: run this in a terminal and it offers the download")
            return
        }
    }
    problem: Problem
    chip, problem, _ = ProbeIdentify(probe)
    if problem == .NONE { return chip, true }
    if !ProbeBoard(probe, options) { return }
    chip, problem, _ = ProbeIdentify(probe)
    return chip, problem == .NONE
}

// `ProbeFlash` after a copy of what the flash held was saved; nothing is written without one
ProbeFlashKept :: proc(probe: Probe, chip: Chip, options: ^Setup_Options, file: string, address: u32 = INTERNAL_FLASH) -> bool {
    path, saved := ProbeBackup(probe, options.dir, chip.flash_kb)
    if !saved {
        say(options, "not written: what the flash holds could not be copied first")
        return false
    }
    say(options, "the flash as it was: %s", path)
    problem, text := ProbeFlash(probe, file, address)
    if problem != .NONE {
        say(options, "%s\n%v: %s", strings.trim_space(text), problem, Advice(problem))
        return false
    }
    say(options, "written and checked")
    return true
}

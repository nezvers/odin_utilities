package main

// The command line of cross_dev: what this computer can build and test for other systems, and getting what is missing.
//
//   odin run tool/cross_dev -- status
//   odin run tool/cross_dev -- setup                    walks through what is missing, waits for the manual steps
//   odin run tool/cross_dev -- setup --no-input         asks nothing: lists the steps, exit 1 when something is missing
//   odin run tool/cross_dev -- setup --interactive      asks even when the input does not look like a terminal (Git Bash's own window)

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
    case:
        fmt.eprintln("usage: odin run tool/cross_dev -- status | setup [--no-input | --interactive]")
        os.exit(2)
    }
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

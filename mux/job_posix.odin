#+build linux, darwin, freebsd, openbsd, netbsd
// A line for the shell, running beside the server (job.odin).
package mux

import "core:os"
import "core:strings"

JobProcess :: struct {
    process: os.Process,
    running: bool,
}

// `environment` are changes to ours ("NAME=value", "NAME" takes it away). `output` gets what it writes, also to the error stream with `errors_too`;
// `input` is what it reads. nil: nothing.
@(private)
JobProcessStart :: proc(p: ^JobProcess, line: string, folder: string, environment: []string, input: ^os.File, output: ^os.File, errors_too: bool) -> bool {
    ours, error := os.environ(context.temp_allocator)
    if error != nil {
        return false
    }
    entries: [dynamic]string = make([dynamic]string, context.temp_allocator)
    next: for entry in ours {
        name: string = EntryName(entry)
        for change in environment {
            if EntryName(change) == name {
                continue next
            }
        }
        append(&entries, entry)
    }
    for change in environment {
        if strings.index_byte(change, '=') >= 0 {
            append(&entries, change)
        }
    }
    process, start_error := os.process_start({
        working_dir = folder,
        command = {"/bin/sh", "-c", line},
        env = entries[:],
        stdin = input,
        stdout = output,
        stderr = output if errors_too else nil,
    })
    if start_error != nil {
        return false
    }
    p^ = {process = process, running = true}
    return true
}

@(private = "file")
EntryName :: proc(entry: string) -> string {
    equals: int = strings.index_byte(entry, '=')
    return entry[:equals] if equals >= 0 else entry
}

// Has the shell ended?
@(private)
JobProcessEnded :: proc(p: ^JobProcess) -> (ended: bool, code: int) {
    state, error := os.process_wait(p.process, 0)
    if error != nil || !state.exited {
        return
    }
    p^ = {}
    return true, state.exit_code
}

// Stops the shell (what it started in the background goes on).
@(private)
JobProcessKill :: proc(p: ^JobProcess) {
    if !p.running {
        return
    }
    _ = os.process_kill(p.process)
    _, _ = os.process_wait(p.process)
    p^ = {}
}

#+build !js
// Running other programs: with both outputs collected, an optional time limit and another Odin root.
package cross_dev

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

Ran :: struct {
    code: int,          // the exit code; -1 when it could not start or was stopped at the time limit
    text: string,       // standard output and standard error together, in the order written
    timed_out: bool,
}

Run_Options :: struct {
    working_dir: string,
    timeout: time.Duration,     // 0: none
    odin_root: string,          // ODIN_ROOT for this run (a copy of Odin with the libraries of another system)
    env: []string,              // "NAME=value" entries that replace the same names of the environment of this run
}

// The output goes to a file, not a pipe: a pipe is inherited by programs started meanwhile and is only read to its end when they end too
Run :: proc(command: []string, options := Run_Options{}, allocator := context.temp_allocator) -> (ran: Ran) {
    ran.code = -1
    log: string = fmt.tprintf("%s/cross_dev_run_%d_%d.log", temp_dir(), os.get_pid(), time.tick_now()._nsec)
    file, open_error := os.open(log, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if open_error != nil { return }
    defer os.remove(log)
    environment: []string
    if options.odin_root != "" || len(options.env) > 0 {
        current, _ := os.environ(context.temp_allocator)
        replaced: [dynamic]string
        replaced.allocator = context.temp_allocator
        if options.odin_root != "" { append(&replaced, fmt.tprintf("ODIN_ROOT=%s", options.odin_root)) }
        append(&replaced, ..options.env)
        list: [dynamic]string
        list.allocator = context.temp_allocator
        for entry in current {
            name: string = entry[:strings.index_byte(entry, '=') + 1] if strings.contains_rune(entry, '=') else entry
            overridden: bool
            for new in replaced {
                if strings.equal_fold(new[:min(len(name), len(new))], name) && len(new) >= len(name) { overridden = true }
            }
            if !overridden { append(&list, entry) }
        }
        append(&list, ..replaced[:])
        environment = list[:]
    }
    process, start_error := os.process_start({command = command, working_dir = options.working_dir, stdout = file, stderr = file, env = environment})
    os.close(file)
    if start_error != nil {
        ran.text = fmt.aprintf("cannot start %s: %v", command[0], start_error, allocator = allocator)
        return
    }
    state, wait_error := os.process_wait(process, options.timeout if options.timeout > 0 else os.TIMEOUT_INFINITE)
    if wait_error != nil || !state.exited {
        ran.timed_out = true
        // the whole tree: an emulator started by a shell would live on
        when ODIN_OS == .Windows {
            _, _, _, _ = os.process_exec({command = {"taskkill", "/F", "/T", "/PID", fmt.tprintf("%d", process.pid)}}, context.temp_allocator)
        } else {
            _ = os.process_kill(process)
        }
        _, _ = os.process_wait(process, 10 * time.Second)
    } else {
        ran.code = state.exit_code
    }
    data, _ := os.read_entire_file(log, context.temp_allocator)
    ran.text = strings.clone(string(data), allocator)
    return
}

@(private)
temp_dir :: proc() -> string {
    dir, error := os.temp_dir(context.temp_allocator)
    return dir if error == nil else "."
}

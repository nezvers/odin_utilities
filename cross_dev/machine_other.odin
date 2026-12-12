#+build !windows
#+build !js
// Starting a program that stays after this one ends
package cross_dev

import "core:fmt"
import "core:os"

// Runs `command` with its output in the file `log_path` and leaves it running
@(private)
start_detached :: proc(command: []string, log_path: string) -> bool {
    log, log_error := os.open(log_path, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if log_error != nil {
        fmt.eprintln("cannot write", log_path)
        return false
    }
    defer os.close(log)
    if _, error := os.process_start({command = command, stdout = log, stderr = log}); error != nil {
        fmt.eprintfln("cannot start %s: %v", command[0], error)
        return false
    }
    return true
}

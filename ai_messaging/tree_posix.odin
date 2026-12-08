#+build !windows
#+build !js
// A command and everything it starts, as one thing that can be stopped (remote.odin). Killing the shell alone leaves what it started
// running. The command gets a process group of its own, which os.process_start cannot do, hence the fork here. A group does not end with
// its parent, so a watcher in it reads a pipe that only this program can write: its end means the program is gone, however it went.
package ai_messaging

import "core:os"
import "core:strings"
import "core:sys/posix"
import "core:time"

// $1 is the command. The watcher is stopped when the command ends by itself, so what that left running is left alone.
@(private = "file")
SHELL_WATCHED :: `( cat <&3 >/dev/null 2>&1; kill -9 0 ) >/dev/null 2>&1 & watcher=$!
/bin/sh -c "$1" 3<&-
status=$?
kill $watcher 2>/dev/null
exit $status`

ShellTree :: struct {
    pid: posix.pid_t,
    life: posix.FD,                      // the write end of the watcher's pipe
}

// `arguments` is {"sh", "-c", command}. `out` gets both outputs. The caller holds agent_spawn_mutex.
ShellTreeStart :: proc(tree: ^ShellTree, arguments: []string, environment: []string, working_dir: string, out: ^os.File) -> os.Error {
    assert(len(arguments) == 3)
    // everything the child needs is made before the fork: after it only system calls are safe
    argv: [6]cstring = {"sh", "-c", SHELL_WATCHED, "sh", strings.clone_to_cstring(arguments[2], context.temp_allocator), nil}
    envp: []cstring = make([]cstring, len(environment) + 1, context.temp_allocator)
    for variable, i in environment {
        envp[i] = strings.clone_to_cstring(variable, context.temp_allocator)
    }
    folder: cstring = strings.clone_to_cstring(working_dir if working_dir != "" else ".", context.temp_allocator)
    out_fd: posix.FD = posix.FD(os.fd(out))
    null_fd: posix.FD = posix.open("/dev/null", {})
    if null_fd < 0 {
        return os.General_Error.Invalid_File
    }
    defer posix.close(null_fd)
    life: [2]posix.FD
    if posix.pipe(&life) != .OK {
        return os.General_Error.Invalid_File
    }
    // neither end may reach another program: a copy of the write end would keep the watcher waiting
    posix.fcntl(life[0], .SETFD, i32(posix.FD_CLOEXEC))
    posix.fcntl(life[1], .SETFD, i32(posix.FD_CLOEXEC))
    pid: posix.pid_t = posix.fork()
    if pid == 0 {
        posix.setpgid(0, 0)
        if posix.chdir(folder) != .OK {
            posix._exit(126)
        }
        posix.dup2(null_fd, 0)
        posix.dup2(out_fd, 1)
        posix.dup2(out_fd, 2)
        // dup2 clears close-on-exec, but does nothing when the number is already right
        if life[0] == 3 {
            posix.fcntl(3, .SETFD, i32(0))
        } else {
            posix.dup2(life[0], 3)
        }
        posix.execve("/bin/sh", raw_data(argv[:]), raw_data(envp))
        posix._exit(127)
    }
    posix.close(life[0])
    if pid < 0 {
        posix.close(life[1])
        return os.General_Error.Invalid_File
    }
    posix.setpgid(pid, pid)              // also here, so that the group exists when this returns
    tree^ = {pid = pid, life = life[1]}
    return nil
}

// Has the shell ended by itself? What it left running is then left alone.
ShellTreeEnded :: proc(tree: ^ShellTree) -> (ended: bool, exit_code: i32) {
    status: i32
    if posix.waitpid(tree.pid, &status, {.NOHANG}) != tree.pid {
        return
    }
    posix.close(tree.life)
    return true, i32(posix.WEXITSTATUS(status)) if posix.WIFEXITED(status) else -1
}

// What the death of this program does to a running command, for the test: the system closes our end of the pipe.
ShellTreeAbandon :: proc(tree: ^ShellTree) {
    posix.close(tree.life)
    tree.life = -1
}

// Stops the shell and everything it started.
ShellTreeKill :: proc(tree: ^ShellTree) {
    posix.killpg(tree.pid, .SIGKILL)
    status: i32
    for start := time.tick_now(); posix.waitpid(tree.pid, &status, {.NOHANG}) == 0 && time.tick_since(start) < 3 * time.Second; {
        time.sleep(time.Millisecond)
    }
    posix.close(tree.life)
}

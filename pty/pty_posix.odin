#+build linux, darwin, freebsd, openbsd, netbsd
package pty

import "base:intrinsics"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:time"
import "core:sys/posix"

// `ioctl` is not in `core:sys/posix`; the requests are the same on Linux (every architecture Odin runs on) and differ on the BSDs and macOS.
foreign import libc "system:c"

foreign libc {
    environ: [^]cstring                                  // what the program started next gets
    ioctl :: proc(fd: c.int, request: c.ulong, #c_vararg args: ..any) -> c.int ---
}

when ODIN_OS == .Linux {
    TIOCSWINSZ :: 0x5414
    TIOCSCTTY :: 0x540E
} else {
    TIOCSWINSZ :: 0x80087467
    TIOCSCTTY :: 0x20007461
}

WinSize :: struct {
    rows, columns, x_pixels, y_pixels: u16,
}

Pty :: struct {
    master: posix.FD,
    pid: posix.pid_t,
    columns: int,
    rows: int,
    ended: bool,                                         // the exit status was collected
    exit_code: int,
}

open_lock: sync.Mutex

DefaultShell :: proc() -> string {
    if shell := os.get_env("SHELL", context.temp_allocator); shell != "" {
        return shell
    }
    return "/bin/sh"
}

@(private)
NativeOpen :: proc(p: ^Pty, config: PtyConfig) -> bool {
    // everything the child needs is made before the fork: nothing is allocated in the child
    command: []string = PtyCommand(config)
    argv: [^]cstring = make([^]cstring, len(command) + 1, context.temp_allocator)
    for argument, index in command {
        argv[index] = strings.clone_to_cstring(argument, context.temp_allocator)
    }
    argv[len(command)] = nil
    folder: cstring = strings.clone_to_cstring(config.folder, context.temp_allocator) if config.folder != "" else nil
    envp: [^]cstring = ChildEnvironment(config.environment)

    // `ptsname` answers with a static buffer: two threads opening at once would get each other's name, so the name is copied under a lock
    sync.mutex_lock(&open_lock)
    master: posix.FD = posix.posix_openpt({.RDWR, .NOCTTY})
    if master < 0 {
        sync.mutex_unlock(&open_lock)
        return false
    }
    // no other child may keep this master open (a program started by another thread meanwhile)
    posix.fcntl(master, .SETFD, c.int(posix.FD_CLOEXEC))
    if posix.grantpt(master) != .OK || posix.unlockpt(master) != .OK {
        posix.close(master)
        sync.mutex_unlock(&open_lock)
        return false
    }
    name: cstring = posix.ptsname(master)
    slave_name: cstring = strings.clone_to_cstring(string(name), context.temp_allocator) if name != nil else nil
    sync.mutex_unlock(&open_lock)
    if slave_name == nil {
        posix.close(master)
        return false
    }
    size: WinSize = {u16(config.rows), u16(config.columns), 0, 0}
    ioctl(c.int(master), TIOCSWINSZ, &size)

    pid: posix.pid_t = posix.fork()
    if pid < 0 {
        posix.close(master)
        return false
    }
    if pid == 0 {
        // the child: a new session whose terminal is the slave, the three standard streams, the environment, the program
        posix.close(master)
        posix.setsid()
        slave: posix.FD = posix.open(slave_name, {.RDWR})
        if slave < 0 {
            posix._exit(127)
        }
        ioctl(c.int(slave), TIOCSCTTY, 0)
        ioctl(c.int(slave), TIOCSWINSZ, &size)
        posix.dup2(slave, 0)
        posix.dup2(slave, 1)
        posix.dup2(slave, 2)
        if slave > 2 {
            posix.close(slave)
        }
        if folder != nil {
            posix.chdir(folder)
        }
        // only the pointer is set: `putenv` takes a lock that another thread may have held at the moment of the fork, and the child would wait for ever
        environ = envp
        posix.execvp(argv[0], argv)
        posix._exit(127)
    }
    flags: c.int = posix.fcntl(master, .GETFL)
    posix.fcntl(master, .SETFL, flags | c.int(posix.O_NONBLOCK))
    p.master, p.pid = master, pid
    return true
}

// This program's environment with the changes ("NAME=value" sets, "NAME" removes), TERM set unless a change names it. Temp memory.
@(private)
ChildEnvironment :: proc(changes: []string) -> [^]cstring {
    Name :: proc(entry: string) -> string {
        end: int = strings.index_byte(entry, '=')
        return entry if end < 0 else entry[:end]
    }
    own, _ := os.environ(context.temp_allocator)
    list: [dynamic]cstring = make([dynamic]cstring, context.temp_allocator)
    has_term: bool
    for change in changes {
        has_term ||= Name(change) == "TERM"
    }
    each: for entry in own {
        name: string = Name(entry)
        if name == "TERM" && !has_term {
            continue
        }
        for change in changes {
            if Name(change) == name {
                continue each
            }
        }
        append(&list, strings.clone_to_cstring(entry, context.temp_allocator))
    }
    for change in changes {
        if strings.index_byte(change, '=') >= 0 {
            append(&list, strings.clone_to_cstring(change, context.temp_allocator))
        }
    }
    if !has_term {
        append(&list, "TERM=xterm-256color")
    }
    append(&list, nil)
    return raw_data(list[:])
}

@(private)
NativeRead :: proc(p: ^Pty, buffer: []byte) -> (count: int, status: PtyRead_Status) {
    if p.master == 0 || len(buffer) == 0 {
        return 0, .CLOSED if p.master == 0 else .EMPTY
    }
    got: int = int(posix.read(p.master, raw_data(buffer), c.size_t(len(buffer))))
    switch {
    case got > 0:
        return got, .DATA
    case got == 0:
        return 0, .CLOSED                                // macOS: the other side is gone
    }
    #partial switch posix.errno() {
    case .EAGAIN:
        return 0, .EMPTY
    case:
        return 0, .CLOSED                                // Linux: EIO when the program closed its end
    }
}

@(private)
NativeWrite :: proc(p: ^Pty, data: []byte) -> bool {
    rest: []byte = data
    spins: int
    for len(rest) > 0 {
        wrote: int = int(posix.write(p.master, raw_data(rest), c.size_t(len(rest))))
        if wrote > 0 {
            rest = rest[wrote:]
            spins = 0
            continue
        }
        if wrote < 0 && posix.errno() == .EAGAIN && spins < 1000 {
            spins += 1
            fds: [1]posix.pollfd = {{fd = p.master, events = {.OUT}}}
            posix.poll(raw_data(fds[:]), 1, 10)          // the program does not read: give it a moment
            continue
        }
        return false
    }
    return true
}

@(private)
NativeResize :: proc(p: ^Pty, columns: int, rows: int) -> bool {
    size: WinSize = {u16(rows), u16(columns), 0, 0}
    return ioctl(c.int(p.master), TIOCSWINSZ, &size) == 0
}

@(private)
NativeWait :: proc(p: ^Pty, milliseconds: int) -> bool {
    fds: [1]posix.pollfd = {{fd = p.master, events = {.IN}}}
    return posix.poll(raw_data(fds[:]), 1, c.int(milliseconds)) > 0
}

@(private)
NativeAlive :: proc(p: ^Pty) -> (alive: bool, exit_code: int) {
    if p.ended {
        return false, p.exit_code
    }
    status: c.int
    result: posix.pid_t = posix.waitpid(p.pid, &status, {.NOHANG})
    if result == 0 {
        return true, 0
    }
    p.ended = true
    switch {
    case posix.WIFEXITED(status):
        p.exit_code = int(posix.WEXITSTATUS(status))
    case posix.WIFSIGNALED(status):
        p.exit_code = 128 + int(posix.WTERMSIG(status))
    }
    return false, p.exit_code
}

@(private)
NativeClose :: proc(p: ^Pty) {
    if p.master == 0 && p.pid == 0 {
        return
    }
    if alive, _ := NativeAlive(p); alive {
        posix.kill(p.pid, .SIGHUP)
        for _ in 0 ..< 20 {
            if alive, _ = NativeAlive(p); !alive {
                break
            }
            time.sleep(10 * time.Millisecond)
        }
        if alive {
            posix.kill(p.pid, .SIGKILL)
            status: c.int
            posix.waitpid(p.pid, &status, {})
        }
    }
    posix.close(p.master)
}

_ :: intrinsics

@(private)
NativeFolder :: proc(p: ^Pty) -> (folder: string, ok: bool) {
    own: string = fmt.tprintf("/proc/%d/cwd", p.pid)
    when ODIN_OS == .Linux {
        // the group in the foreground of the terminal, else the program itself
        pid: posix.pid_t = posix.tcgetpgrp(p.master)
        if pid <= 0 {
            pid = p.pid
        }
        target, error := os.read_link(fmt.tprintf("/proc/%d/cwd", pid), context.temp_allocator)
        if error != nil && pid != p.pid {
            target, error = os.read_link(own, context.temp_allocator)
        }
        return target, error == nil
    } else {
        return own, false                                // there is no /proc
    }
}

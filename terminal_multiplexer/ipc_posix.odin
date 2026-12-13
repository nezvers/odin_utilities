#+build linux, darwin, freebsd, openbsd, netbsd
package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// The local connection between the server and its clients, a Unix socket in a folder only its owner can enter. All reads and the server's writes return at once.

IpcConn :: struct {
    fd: posix.FD,
    open: bool,
    server: bool,
}

IpcListener :: struct {
    fd: posix.FD,
    path: [104]byte,                                     // the shortest `sun_path` of the systems
    path_length: int,
    open: bool,
}

@(private = "file")
SocketPath :: proc(name: string) -> (path: string, ok: bool) {
    base: string = os.get_env("MUX_TMPDIR", context.temp_allocator)
    if base == "" {
        base = "/tmp"
    }
    folder: string = fmt.tprintf("%s/mux-%d", base, posix.getuid())
    folder_c: cstring = strings.clone_to_cstring(folder, context.temp_allocator)
    posix.mkdir(folder_c, {.IRUSR, .IWUSR, .IXUSR})
    // a folder somebody else made under this name is not used
    info: posix.stat_t
    if posix.lstat(folder_c, &info) != .OK || !posix.S_ISDIR(info.st_mode) || info.st_uid != posix.getuid() || info.st_mode & {.IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH} != {} {
        return "", false
    }
    path = fmt.tprintf("%s/%s", folder, name)
    return path, len(path) < 104
}

@(private = "file")
Address :: proc(path: string) -> posix.sockaddr_un {
    address: posix.sockaddr_un = {sun_family = .UNIX}
    for i in 0 ..< min(len(path), len(address.sun_path) - 1) {
        address.sun_path[i] = auto_cast path[i]
    }
    return address
}

@(private = "file")
NonBlocking :: proc(fd: posix.FD) {
    flags: i32 = posix.fcntl(fd, .GETFL)
    posix.fcntl(fd, .SETFL, flags | transmute(i32)posix.O_Flags{.NONBLOCK})
    posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC))
}

IpcListen :: proc(l: ^IpcListener, name: string) -> (reason: string, ok: bool) {
    l^ = {}
    posix.signal(.SIGPIPE, cast(proc "c" (posix.Signal))posix.SIG_IGN)
    path, fine := SocketPath(name)
    if !fine {
        return "no private folder for the socket", false
    }
    if other, connected := IpcConnect(name); connected {
        other := other
        IpcClose(&other)
        return "a server of this name runs already", false
    }
    path_c: cstring = strings.clone_to_cstring(path, context.temp_allocator)
    posix.unlink(path_c)                                 // left over of a server that ended hard
    l.fd = posix.socket(.UNIX, .STREAM)
    if l.fd < 0 {
        return "cannot make a socket", false
    }
    address: posix.sockaddr_un = Address(path)
    if posix.bind(l.fd, cast(^posix.sockaddr)&address, size_of(address)) != .OK || posix.listen(l.fd, 16) != .OK {
        posix.close(l.fd)
        return "cannot listen on the socket", false
    }
    NonBlocking(l.fd)
    l.path_length = copy(l.path[:], path)
    l.open = true
    return "", true
}

IpcAccept :: proc(l: ^IpcListener) -> (conn: IpcConn, ok: bool) {
    if !l.open {
        return
    }
    fd: posix.FD = posix.accept(l.fd, nil, nil)
    if fd < 0 {
        return
    }
    NonBlocking(fd)
    return {fd, true, true}, true
}

IpcListenerClose :: proc(l: ^IpcListener) {
    if l.open {
        posix.close(l.fd)
        posix.unlink(strings.clone_to_cstring(string(l.path[:l.path_length]), context.temp_allocator))
        l.open = false
    }
}

IpcConnect :: proc(name: string) -> (conn: IpcConn, ok: bool) {
    path, fine := SocketPath(name)
    if !fine {
        return
    }
    fd: posix.FD = posix.socket(.UNIX, .STREAM)
    if fd < 0 {
        return
    }
    address: posix.sockaddr_un = Address(path)
    if posix.connect(fd, cast(^posix.sockaddr)&address, size_of(address)) != .OK {
        posix.close(fd)
        return
    }
    posix.fcntl(fd, .SETFD, i32(posix.FD_CLOEXEC))
    return {fd, true, false}, true
}

IpcRead :: proc(c: ^IpcConn, buffer: []byte) -> (count: int, ok: bool) {
    if !c.open {
        return 0, false
    }
    // the client's socket blocks: look first
    wait: [1]posix.pollfd = {{fd = c.fd, events = {.IN}}}
    if posix.poll(&wait[0], 1, 0) <= 0 {
        return 0, true
    }
    got: int = int(posix.recv(c.fd, raw_data(buffer), len(buffer), {}))
    if got > 0 {
        return got, true
    }
    if got < 0 && (posix.errno() == .EAGAIN || posix.errno() == .EINTR) {
        return 0, true
    }
    return 0, false
}

IpcWrite :: proc(c: ^IpcConn, data: []byte) -> (count: int, ok: bool) {
    if !c.open {
        return 0, false
    }
    sent: int = int(posix.send(c.fd, raw_data(data), len(data), {}))
    if sent >= 0 {
        return sent, true
    }
    if posix.errno() == .EAGAIN || posix.errno() == .EINTR {
        return 0, true
    }
    return 0, false
}

IpcClose :: proc(c: ^IpcConn) {
    if c.open {
        posix.close(c.fd)
        c.open = false
    }
}

// Starts this program again with `arguments`, on its own: a session of its own without a terminal.
IpcSpawnDetached :: proc(arguments: []string) -> bool {
    exe, error := os.get_executable_path(context.temp_allocator)
    if error != nil {
        return false
    }
    argv: []cstring = make([]cstring, len(arguments) + 2, context.temp_allocator)
    argv[0] = strings.clone_to_cstring(exe, context.temp_allocator)
    for argument, i in arguments {
        argv[i + 1] = strings.clone_to_cstring(argument, context.temp_allocator)
    }
    pid: posix.pid_t = posix.fork()
    if pid < 0 {
        return false
    }
    if pid == 0 {
        // the child: only calls that are safe between fork and exec
        posix.setsid()
        null: posix.FD = posix.open("/dev/null", {.RDWR})
        if null >= 0 {
            posix.dup2(null, 0)
            posix.dup2(null, 1)
            posix.dup2(null, 2)
        }
        posix.execv(argv[0], raw_data(argv))
        posix._exit(127)
    }
    return true
}

IpcSleep :: proc(milliseconds: int) {
    posix.poll(nil, 0, i32(milliseconds))
}

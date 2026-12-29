#+build linux, darwin, freebsd, openbsd, netbsd
package mux

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// The local connection between the server and its clients, a Unix socket in a folder only its owner can read (others may pass through it to the socket when
// `server-access` lists them: `IpcListenerAllow`). All reads and the server's writes return at once.

IpcConn :: struct {
    fd: posix.FD,
    open: bool,
    server: bool,
}

IpcListener :: struct {
    fd: posix.FD,
    path: [104]byte,                                     // the shortest `sun_path` of the systems
    path_length: int,
    private: bool,                                       // in its own folder (a name, not a path given with `-S`): the folder's mode is ours to set
    open: bool,
}

// A name is the server's (`default`) in the user's private folder, a path (`-S /tmp/mux-1000/default`) is taken as it is.
@(private = "file")
SocketPath :: proc(name: string) -> (path: string, ok: bool) {
    if strings.contains_rune(name, '/') {
        return name, len(name) < 104
    }
    base: string = os.get_env("MUX_TMPDIR", context.temp_allocator)
    if base == "" {
        base = "/tmp"
        // Android (Termux) has no /tmp: its temporary folder is TMPDIR
        if !os.exists(base) { base = os.get_env("TMPDIR", context.temp_allocator) if os.get_env("TMPDIR", context.temp_allocator) != "" else base }
    }
    folder: string = fmt.tprintf("%s/mux-%d", base, posix.getuid())
    folder_c: cstring = strings.clone_to_cstring(folder, context.temp_allocator)
    posix.mkdir(folder_c, {.IRUSR, .IWUSR, .IXUSR})
    // a folder somebody else made under this name is not used, nor one others can read or write (passing through is what `server-access` allows)
    info: posix.stat_t
    if posix.lstat(folder_c, &info) != .OK || !posix.S_ISDIR(info.st_mode) || info.st_uid != posix.getuid() || info.st_mode & {.IRGRP, .IWGRP, .IROTH, .IWOTH} != {} {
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
    l.private = !strings.contains_rune(name, '/')
    l.open = true
    return "", true
}

// Lets the users of `server-access` reach the socket (none: the owner alone): its own folder may be passed through and the socket written by others. Who
// may stay is decided by the server's list, as in tmux; a socket given with `-S` is left as its owner made it.
IpcListenerAllow :: proc(l: ^IpcListener, guests: []UserId) -> bool {
    if !l.open || !l.private {
        return l.open
    }
    path: string = string(l.path[:l.path_length])
    folder: string = path[:strings.last_index_byte(path, '/')]
    open: bool = len(guests) > 0
    folder_mode: posix.mode_t = {.IRUSR, .IWUSR, .IXUSR, .IXGRP, .IXOTH} if open else {.IRUSR, .IWUSR, .IXUSR}
    socket_mode: posix.mode_t = {.IRUSR, .IWUSR, .IRGRP, .IWGRP, .IROTH, .IWOTH} if open else {.IRUSR, .IWUSR}
    return posix.chmod(strings.clone_to_cstring(folder, context.temp_allocator), folder_mode) == .OK && posix.chmod(strings.clone_to_cstring(path, context.temp_allocator), socket_mode) == .OK
}

// The modes of the folder and the socket, for tests.
IpcListenerAccessText :: proc(l: ^IpcListener) -> string {
    path: string = string(l.path[:l.path_length])
    folder: string = path[:max(strings.last_index_byte(path, '/'), 0)]
    a, b: posix.stat_t
    posix.stat(strings.clone_to_cstring(folder, context.temp_allocator), &a)
    posix.stat(strings.clone_to_cstring(path, context.temp_allocator), &b)
    return fmt.tprintf("%o %o", ModeBits(a.st_mode) & 0o777, ModeBits(b.st_mode) & 0o777)
}

// mode_t is 4 bytes on Linux, 2 on macOS.
@(private = "file")
ModeBits :: proc(mode: posix.mode_t) -> u32 {
    when size_of(posix.mode_t) == 2 {
        return u32(transmute(u16)mode)
    } else {
        return transmute(u32)mode
    }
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

// The path of the socket, what another user gives `mux -S`.
IpcListenerPath :: proc(l: ^IpcListener, allocator := context.allocator) -> string {
    return strings.clone(string(l.path[:l.path_length]), allocator)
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

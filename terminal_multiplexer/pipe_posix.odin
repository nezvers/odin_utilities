#+build linux, darwin, freebsd, openbsd, netbsd
package mux

import "core:os"
import "core:sys/posix"

// A pipe whose writing end does not wait (both ends are closed in a program that is started, apart from the input it is given).
@(private)
PipeMake :: proc() -> (input: ^os.File, to: ^os.File, ok: bool) {
    read, write, error := os.pipe()
    if error != nil {
        return
    }
    fd: posix.FD = posix.FD(os.fd(write))
    flags: i32 = posix.fcntl(fd, .GETFL)
    posix.fcntl(fd, .SETFL, flags | transmute(i32)posix.O_Flags{.NONBLOCK})
    posix.signal(.SIGPIPE, cast(proc "c" (posix.Signal))posix.SIG_IGN)       // a reader that ends must not end us
    return read, write, true
}

// What fits now (0: nothing). False when the reading side is gone.
@(private)
PipeWrite :: proc(to: ^os.File, data: []byte) -> (written: int, ok: bool) {
    count: int = posix.write(posix.FD(os.fd(to)), raw_data(data), len(data))
    if count < 0 {
        error: posix.Errno = posix.errno()
        return 0, error == .EAGAIN || error == .EINTR
    }
    return count, true
}

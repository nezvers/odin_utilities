#+build !js
// A probe that stays connected: openocd runs as a server and takes commands on a local port (its TCL port), so a program can watch a running chip many times a second. Reading and writing
// memory does not halt the core. What the chip keeps in its data cache is not seen: put what is to be watched where nothing is cached (the DTCM of a Cortex-M7).
package cross_dev

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:time"

SESSION_PORT :: 6677            // not openocd's own 6666, so a session does not collide with one somebody else opened

Session :: struct {
    process: os.Process,
    socket: net.TCP_Socket,
    log: string,                // what openocd printed
    open: bool,
}

// Starts openocd for `probe` and connects to it. On failure `problem` says what is wrong (see `Advice`) and `text` holds what openocd printed.
SessionOpen :: proc(probe: Probe, port := SESSION_PORT, allocator := context.allocator) -> (session: Session, problem: Problem, text: string) {
    stop_leftover(port)
    command: [dynamic]string
    command.allocator = context.temp_allocator
    append(&command, tool_program(probe.openocd, "openocd"))
    append(&command, "-f", probe.interface_ if probe.interface_ != "" else "interface/stlink.cfg")
    append(&command, "-f", probe.target if probe.target != "" else "target/stm32h7x.cfg")
    append(&command, "-c", "gdb_port disabled", "-c", "telnet_port disabled", "-c", fmt.tprintf("tcl_port %d", port), "-c", "init")
    session.log = fmt.aprintf("%s/cross_dev_session_%d.log", temp_dir(), os.get_pid(), allocator = allocator)
    file, open_error := os.open(session.log, {.Write, .Create, .Trunc, .Inheritable}, os.Permissions_Default_File)
    if open_error != nil { return session, .OTHER, "cannot write the log" }
    process, start_error := os.process_start({command = command[:], stdout = file, stderr = file})
    os.close(file)
    if start_error != nil { return session, .OTHER, fmt.aprintf("cannot start %s: %v", command[0], start_error, allocator = allocator) }
    session.process = process

    endpoint: net.Endpoint = {address = net.IP4_Loopback, port = port}
    for _ in 0 ..< 60 {
        // (gone: it could not reach the probe)
        state, _ := os.process_wait(process, 0)
        if state.exited { break }
        socket, dial_error := net.dial_tcp_from_endpoint(endpoint)
        if dial_error == nil {
            _ = net.set_option(socket, .Receive_Timeout, 2 * time.Second)
            session.socket = socket
            session.open = true
            return session, .NONE, ""
        }
        time.sleep(50 * time.Millisecond)
    }
    _ = os.process_kill(process)
    _, _ = os.process_wait(process, 5 * time.Second)
    data, _ := os.read_entire_file(session.log, context.temp_allocator)
    os.remove(session.log)
    delete(session.log, allocator)
    session.log = ""
    text = strings.clone(string(data), allocator)
    problem = Diagnose(1, text)
    return
}

// A program that was killed leaves its openocd holding the probe and the port: it is told to end before a new one starts
@(private = "file")
stop_leftover :: proc(port: int) {
    socket, error := net.dial_tcp_from_endpoint(net.Endpoint{address = net.IP4_Loopback, port = port})
    if error != nil { return }
    left: Session = {socket = socket}
    _ = net.set_option(socket, .Receive_Timeout, 1 * time.Second)
    _, _ = SessionCommand(&left, "shutdown")
    net.close(socket)
    time.sleep(500 * time.Millisecond)
}

// `allocator` as given to `SessionOpen`
SessionClose :: proc(session: ^Session, allocator := context.allocator) {
    if !session.open { return }
    session.open = false
    _, _ = SessionCommand(session, "shutdown", context.temp_allocator)
    net.close(session.socket)
    state, _ := os.process_wait(session.process, 3 * time.Second)
    if !state.exited {
        _ = os.process_kill(session.process)
        _, _ = os.process_wait(session.process, 5 * time.Second)
    }
    os.remove(session.log)
    delete(session.log, allocator)
}

// One openocd command and what it returns. False when the connection is gone.
SessionCommand :: proc(session: ^Session, command: string, allocator := context.temp_allocator) -> (reply: string, ok: bool) {
    if session.socket == {} { return }
    // the protocol ends both ways with a Ctrl-Z byte
    request: []byte = make([]byte, len(command) + 1, context.temp_allocator)
    copy(request, command)
    request[len(command)] = 0x1a
    if _, error := net.send_tcp(session.socket, request); error != nil { return }
    answer: [dynamic]byte
    answer.allocator = context.temp_allocator
    chunk: [4096]byte
    for {
        count, error := net.recv_tcp(session.socket, chunk[:])
        if error != nil || count == 0 { return }
        append(&answer, ..chunk[:count])
        if answer[len(answer) - 1] == 0x1a { break }
    }
    return strings.clone(string(answer[:len(answer) - 1]), allocator), true
}

// Numbers as openocd lists them ("0x1 0x2a"); false unless there are exactly len(words) of them
ParseWords :: proc(text: string, words: []u32) -> bool {
    rest: string = text
    count: int
    for field in strings.fields_iterator(&rest) {
        if count == len(words) || !strings.has_prefix(field, "0x") { return false }
        value, ok := strconv.parse_uint(field[2:], 16)
        if !ok { return false }
        words[count] = u32(value)
        count += 1
    }
    return count == len(words)
}

SessionRead :: proc(session: ^Session, address: u32, words: []u32) -> bool {
    reply, ok := SessionCommand(session, fmt.tprintf("read_memory 0x%x 32 %d", address, len(words)))
    return ok && ParseWords(reply, words)
}

SessionWrite :: proc(session: ^Session, address: u32, words: []u32) -> bool {
    text: strings.Builder = strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&text, "write_memory 0x%x 32 {{", address)
    for word, i in words { fmt.sbprintf(&text, "%s0x%x", " " if i > 0 else "", word) }
    strings.write_string(&text, "}")
    reply, ok := SessionCommand(session, strings.to_string(text))
    // success is silent
    return ok && reply == ""
}

@(test)
test_the_words_openocd_lists_are_read :: proc(t: ^testing.T) {
    words: [3]u32
    testing.expect(t, ParseWords("0xd7a17 0x0 0x3e9f1c58", words[:]))
    testing.expect_value(t, words, [3]u32{0xd7a17, 0, 0x3e9f1c58})
    testing.expect(t, !ParseWords("0x1 0x2", words[:]))
    testing.expect(t, !ParseWords("0x1 0x2 0x3 0x4", words[:]))
    testing.expect(t, !ParseWords("Error: timed out", words[:]))
}

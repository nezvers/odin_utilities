package spacetimedb

// A SpacetimeDB server of your own that a program starts and stops: the standalone server of the release (`spacetimedb-cli start`, downloaded by setup.odin) in a process of its own, its files
// (data, keys, configuration) in a folder you name so that nothing of the user's own installation is touched, its output shown or thrown away. This is what makes a test session possible without
// anything installed by hand, and what a game does for a local or LAN session.
//
//     server: Server
//     if ServerStart(&server, {root = "run/server", port = 3101}) {          // waits until it answers
//         ...                                                                  // publish a module, connect clients
//         ServerStop(&server)
//     }

import "core:crypto"
import "core:fmt"
import "core:net"
import "core:os"
import "core:time"
import "core:strings"
import "core:sync"
import "core:testing"
import dirs "../make_directories"

ServerOptions :: struct {
    cli: string,                // the spacetimedb-cli executable: "" is the one of setup.odin (`ServerCliPath`). The server cannot be started without the CLI: the CLI makes the keys that sign the identities (in `root`) and starts the standalone server as a child, which is why a stop kills the whole tree
    root: string,               // the folder for everything the server makes: data/, config, keys (made when it is missing)
    port: int,                  // on 127.0.0.1 (0: 3000; PORT_FREE: a free one picked by the system, read it from `Server.endpoint`: tests that run side by side never share a port)
    in_memory: bool,            // nothing is kept after the process ends (a test)
    show_output: bool,          // the output of the server goes to the output of this program (else it is thrown away unless `log_file` is set; the log of what a module writes is `DatabaseLogs`)
    log_file: string,           // the output of the server goes to this file (on Windows through a batch file with a redirection: a handle made by os.create is not inherited by a child there)
    lan: bool,                  // listen on every interface (0.0.0.0) so that other machines can connect to `LanEndpoint`; false: loopback only
    wait: time.Duration,        // how long to wait for it to answer (0: 30 seconds)
}

Server :: struct {
    process: os.Process,
    running: bool,
    endpoint: Endpoint,
    host: [16]u8,
    root: string,
    lan: bool,
    log_path: [256]u8,          // the log file of this start (a copy): ServerStop waits until the process has let go of it
    log_length: int,
}

SERVER_HOST :: "127.0.0.1"
PORT_FREE :: -1             // `ServerOptions.port`: take a free port

// A loopback TCP port that nobody listens on right now, from 20000 up to 29999: below the range the system gives to outgoing connections and to sockets bound with port 0 (49152 up
// on Windows, 32768 up on Linux). The first version bound port 0 and closed it again, and the ports freed that way were taken by the many processes that a test run starts at once
// before the server came to bind its port: 3 to 4 of 14 servers did not start. A port this process gave out before is not given out again, one that is in use is skipped.
@(private) free_ports_given: [512]int
@(private) free_ports_count: int
@(private) free_ports_lock: sync.Mutex
FREE_PORT_FIRST :: 20000
FREE_PORT_COUNT :: 10000

ServerFreePort :: proc() -> int {
    sync.mutex_lock(&free_ports_lock)
    defer sync.mutex_unlock(&free_ports_lock)
    for _ in 0 ..< 200 {
        random: [4]byte
        crypto.rand_bytes(random[:])
        port: int = FREE_PORT_FIRST + int(transmute(u32)random) % FREE_PORT_COUNT
        taken: bool
        for given in free_ports_given[:free_ports_count] {
            taken ||= given == port
        }
        if taken { continue }
        socket, error := net.listen_tcp({address = net.IP4_Loopback, port = port})
        if error != nil { continue }
        net.close(socket)
        if free_ports_count < len(free_ports_given) {
            free_ports_given[free_ports_count] = port
            free_ports_count += 1
        }
        return port
    }
    return 3000
}

SERVER_LAN_HOST :: "0.0.0.0"

// Starts the server and waits until `GET /v1/ping` is answered. False when the program is not there (run setup), the process cannot be made, or it does not answer in time (run it with `show_output` to see why).
ServerStart :: proc(server: ^Server, options: ServerOptions) -> bool {
    if options.port != PORT_FREE {
        ok, _ := serverStartAt(server, options, options.port if options.port > 0 else 3000)
        return ok
    }
    // a free port that something took before the server came to bind it: the program ends at once, so the next try takes another port
    for _ in 0 ..< 3 {
        ok, exited := serverStartAt(server, options, ServerFreePort())
        if ok || !exited { return ok }
    }
    return false
}

// One start on `port`. `exited`: the program ended before it answered (a port in use, a broken installation), so another port is worth a try.
@(private)
serverStartAt :: proc(server: ^Server, options: ServerOptions, port: int) -> (ok: bool, exited: bool) {
    server^ = {}
    cli: string = options.cli if options.cli != "" else ServerCliPath()
    if !os.exists(cli) { return false, false }
    dirs.DirsMake(options.root)
    data: string = fmt.tprintf("%s/data", options.root)
    command: [dynamic]string
    command.allocator = context.temp_allocator
    listen_host: string = SERVER_LAN_HOST if options.lan else SERVER_HOST
    append(&command, cli, "--root-dir", options.root, "start", "--listen-addr", fmt.tprintf("%s:%d", listen_host, port), "--data-dir", data, "--non-interactive")
    if options.in_memory { append(&command, "--in-memory") }
    output: ^os.File = os.stdout if options.show_output else nil
    error_output: ^os.File = os.stderr if options.show_output else nil
    log: ^os.File
    defer if log != nil { os.close(log) }
    if options.log_file != "" {
        when ODIN_OS == .Windows {
            // a batch file runs the server with the redirection (the shell of cmd does the inheriting that os.create cannot)
            line: [dynamic]u8
            line.allocator = context.temp_allocator
            for part, i in command {
                if i > 0 { append(&line, ' ') }
                append(&line, '"')
                append(&line, ..transmute([]u8)part)
                append(&line, '"')
            }
            append(&line, ..transmute([]u8)fmt.tprintf(" > \"%s\" 2>&1\r\n", options.log_file))
            script: string = fmt.tprintf("%s/start_server.cmd", options.root)
            if os.write_entire_file(script, line[:]) != nil { return false, false }
            clear(&command)
            backslashed: []u8 = make([]u8, len(script), context.temp_allocator)       // cmd reads a slash as a switch
            for character, i in transmute([]u8)script { backslashed[i] = '\\' if character == '/' else character }
            windows_script: string = string(backslashed)
            append(&command, "cmd", "/c", windows_script)
        } else {
            file, file_error := os.create(options.log_file)
            if file_error != nil { return false, false }
            log = file
            output, error_output = file, file
        }
    }
    process, start_error := os.process_start({command = command[:], stdout = output, stderr = error_output})
    if start_error != nil { return false, false }
    server.process, server.running, server.root, server.lan = process, true, options.root, options.lan
    server.log_length = copy(server.log_path[:], options.log_file)
    server.endpoint = {host = SERVER_HOST, port = port}
    wait: time.Duration = options.wait if options.wait > 0 else Scaled(30 * time.Second)
    start: time.Tick = time.tick_now()
    for time.tick_since(start) < wait {
        if ServerPing(server.endpoint) { return true, false }
        if _, wait_error := os.process_wait(server.process, 0); wait_error == nil {
            server.running = false                  // it ended by itself: nothing to kill, and its files are free
            return false, true
        }
        time.sleep(100 * time.Millisecond)
    }
    ServerStop(server)
    return false, false
}

// The address that other machines connect to when the server was started with `lan`: `local_address` is the address of this machine on the network (the caller knows it: an invitation, a
// discovery message of p2p), the port is the one of the server.
LanEndpoint :: proc(server: ^Server, local_address: string) -> Endpoint {
    return {host = local_address, port = server.endpoint.port}
}

@(test)
test_a_free_port_can_be_listened_on :: proc(t: ^testing.T) {
    // another program may take the port between the two calls (the window every free port picker has): a few tries, as a caller that sees ServerStart fail would
    for _ in 0 ..< 5 {
        port: int = ServerFreePort()
        testing.expect(t, port > 1023, "a port above the system ones")
        socket, error := net.listen_tcp({address = net.IP4_Loopback, port = port})
        if error == nil {
            net.close(socket)
            return
        }
    }
    testing.expect(t, false, "nobody held any of five free ports")
}

// Stops it (the process is killed: the data of a server that keeps data is safe, the database commits as it goes)
ServerStop :: proc(server: ^Server) {
    if !server.running { return }
    // the CLI started the server as a child: the whole tree goes (taskkill /T on Windows, the children of the pid elsewhere)
    when ODIN_OS == .Windows {
        _, _, _, _ = os.process_exec({command = {"taskkill", "/F", "/T", "/PID", fmt.tprintf("%d", server.process.pid)}}, context.temp_allocator)
    } else {
        _, _, _, _ = os.process_exec({command = {"pkill", "-KILL", "-P", fmt.tprintf("%d", server.process.pid)}}, context.temp_allocator)
    }
    _ = os.process_kill(server.process)
    _, _ = os.process_wait(server.process)
    server.running = false
    // the process has let go of its log file: a server started right after with the same log file would find it locked, its redirection would fail and it would never start
    if server.log_length > 0 {
        path: string = string(server.log_path[:server.log_length])
        for _ in 0 ..< 100 {
            file, open_error := os.open(path, {.Write})
            if open_error == nil {
                os.close(file)
                break
            }
            time.sleep(50 * time.Millisecond)
        }
    }
    // the port is free when nothing answers any more: a server that is started right after on the same port (a test, a game that goes back to its start screen) would find the old one
    for _ in 0 ..< 100 {
        if !ServerPing(server.endpoint) { break }
        time.sleep(50 * time.Millisecond)
    }
}

// Removes the folder of a server that was stopped. The files of its database are released a moment after the process is gone, so a first try can fail: it tries again for two seconds.
ServerRemove :: proc(root: string) {
    for _ in 0 ..< 40 {
        if os.remove_all(root) == nil { return }
        time.sleep(50 * time.Millisecond)
    }
}

// Does a server answer at the endpoint (`GET /v1/ping`)
ServerPing :: proc(endpoint: Endpoint) -> bool {
    response: [512]u8
    result: HttpResult = HttpRequest(endpoint, .GET, "/v1/ping", nil, nil, response[:], 2 * time.Second)
    return result.ok && result.status == 200
}

// ============================================================ tests

@(test)
test_a_server_writes_its_log_to_a_file_and_listens_on_the_network :: proc(t: ^testing.T) {
    if !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "spacetimedb_test_server_lan"
    log: string = fmt.tprintf("%s/server.log", root)
    dirs.DirsMake(root)
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true, log_file = log, lan = true}), "the server starts on every interface")
    testing.expect(t, ServerPing(server.endpoint), "and answers on the loopback")
    testing.expect_value(t, LanEndpoint(&server, "192.168.1.5"), Endpoint{host = "192.168.1.5", port = server.endpoint.port})
    ServerStop(&server)
    text, error := os.read_entire_file(log, context.temp_allocator)
    testing.expect(t, error == nil && len(text) > 0, "the output of the server is in the log file")
}

// Needs the internet: `SPACETIMEDB_LIVE=1 odin test spacetimedb`. The public cloud answers /v1/ping over TLS: the handshake, the certificate check and HTTP over it.
@(test)
test_https_to_the_public_cloud :: proc(t: ^testing.T) {
    if os.get_env("SPACETIMEDB_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live test against the public cloud, set SPACETIMEDB_LIVE=1")
        return
    }
    response: [1024]u8
    result: HttpResult = HttpRequest({host = "maincloud.spacetimedb.com", port = 443, secure = true}, .GET, "/v1/ping", nil, nil, response[:])
    testing.expectf(t, result.ok && result.status == 200, "ping over TLS: %v %d %s", result.ok, result.status, result.error)
    // and the websocket over TLS: a database that does not exist is refused with an HTTP answer, which proves the upgrade request went through the encrypted stream
    receive, message: [4096]u8
    socket: WebSocket
    protocols: [1]string = {PROTOCOL_V2}
    testing.expect(t, !WebSocketOpen(&socket, {host = "maincloud.spacetimedb.com", port = 443, secure = true}, "/v1/database/no-such-database-for-odin-test/subscribe", protocols[:], nil, receive[:], message[:]))
    testing.expect_value(t, socket.error, "the server refused the upgrade")
}

@(test)
test_identities_tokens_and_the_public_key :: proc(t: ^testing.T) {
    if !os.exists(ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "spacetimedb_test_server_auth"
    defer ServerRemove(root)
    server: Server
    testing.expect(t, ServerStart(&server, {root = root, port = PORT_FREE, in_memory = true}), "the server starts")
    defer ServerStop(&server)
    response: [4096]u8
    identity_view, token_view, made := IdentityCreate(server.endpoint, response[:])
    testing.expect(t, made)
    identity: string = fmt.tprintf("%s", identity_view)
    token: string = fmt.tprintf("%s", token_view)
    short_buffer: [4096]u8
    short, short_ok := IdentityWebsocketToken(server.endpoint, token, short_buffer[:])
    testing.expect(t, short_ok && len(short) > 20 && short != token, "a short lived token is made from the token")
    testing.expect(t, IdentityVerify(server.endpoint, identity, token, response[:]), "the identity and its token agree")
    testing.expect(t, !IdentityVerify(server.endpoint, identity, "not-a-token", response[:]), "a wrong token is refused")
    pem, has_pem := IdentityPublicKey(server.endpoint, response[:])
    testing.expect(t, has_pem && strings.contains(pem, "PUBLIC KEY"), "the public key that verifies tokens")
}

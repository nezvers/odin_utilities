// relay: the standalone relay of peer_to_peer/RELAY.md as a program (rooms, TCP and WebSocket clients, HTTP API), a check that plays host and guest against a running one, and the
// drain that ends one without dropping a game. The deployment (TLS proxy, service) is relay/DEPLOY.md.
//
//   odin run tool/relay -- serve [--config FILE] [--address 127.0.0.1] [--port 7777] [--http-port 7778] [--admin-key KEY] [--trust-proxy]
//   odin run tool/relay -- check [--address 127.0.0.1] [--port 7777] [--http-port 7778]
//   odin run tool/relay -- drain [--config FILE] [--address 127.0.0.1] [--http-port 7778] [--admin-key KEY] [--wait 60]
//
// Settings come from, last wins: the environment (RELAY_ADMIN_KEY), the config file (lines `name = value`, `#` starts a comment; names as the flags without `--`, `trust-proxy = true`),
// the flags. `serve` runs until it is drained and retired and says each minute how many rooms and players it holds. `drain` stops new rooms, waits for the running games to end
// (up to --wait seconds), then retires the relay (it exits by itself); exit 0 when it retired. `check` makes a room through the HTTP API, connects a host and a guest over TCP,
// sends a message each way and exits 0 when it came through. No TLS: put a TLS terminating proxy in front of a public relay.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import relay "../../relay"

DEFAULT_PORT :: 7777
DEFAULT_HTTP_PORT :: 7778

Settings :: struct {
    address:     string,
    port:        int,
    http_port:   int,
    admin_key:   string,
    trust_proxy: bool,
    wait:        int,                         // drain: seconds
}

// One setting by its name; false when the name is unknown
apply :: proc(settings: ^Settings, name: string, value: string) -> bool {
    switch name {
    case "address": settings.address = value
    case "port": settings.port, _ = strconv.parse_int(value, 10)
    case "http-port": settings.http_port, _ = strconv.parse_int(value, 10)
    case "admin-key": settings.admin_key = value
    case "trust-proxy": settings.trust_proxy = value == "true" || value == "1" || value == "yes"
    case "wait": settings.wait, _ = strconv.parse_int(value, 10)
    case: return false
    }
    return true
}

main :: proc() {
    arguments: []string = os.args[1:]
    if len(arguments) == 0 || (arguments[0] != "serve" && arguments[0] != "check" && arguments[0] != "drain") {
        fmt.println("usage: relay serve|check|drain [--config FILE] [--address A] [--port P] [--http-port P] [--admin-key K] [--trust-proxy] [--wait SECONDS]")
        os.exit(2)
    }
    settings: Settings = {address = "127.0.0.1", port = DEFAULT_PORT, http_port = DEFAULT_HTTP_PORT, admin_key = os.get_env("RELAY_ADMIN_KEY", context.allocator), wait = 60}
    for index := 1; index + 1 < len(arguments); index += 1 {
        if arguments[index] == "--config" {
            data, error := os.read_entire_file(arguments[index + 1], context.allocator)
            if error != nil {
                fmt.println("cannot read", arguments[index + 1])
                os.exit(2)
            }
            text: string = string(data)
            for raw in strings.split_lines_iterator(&text) {
                line: string = strings.trim_space(raw)
                if len(line) == 0 || line[0] == '#' { continue }
                equals: int = strings.index_byte(line, '=')
                if equals < 0 || !apply(&settings, strings.trim_space(line[:equals]), strings.trim_space(line[equals + 1:])) {
                    fmt.println("not understood in the config file:", line)
                    os.exit(2)
                }
            }
        }
    }
    for index := 1; index < len(arguments); index += 1 {
        flag: string = arguments[index]
        if flag == "--config" { index += 1; continue }
        if flag == "--trust-proxy" { settings.trust_proxy = true; continue }
        if !strings.has_prefix(flag, "--") || index + 1 >= len(arguments) || !apply(&settings, flag[2:], arguments[index + 1]) {
            fmt.println("unknown option or missing value:", flag)
            os.exit(2)
        }
        index += 1
    }
    parsed, ok := net.parse_ip4_address(settings.address)
    if !ok {
        fmt.println("not an IPv4 address:", settings.address)
        os.exit(2)
    }
    switch arguments[0] {
    case "serve": serve(parsed, settings)
    case "drain": drain(parsed, settings)
    case: check(parsed, settings.port, settings.http_port)
    }
}

serve :: proc(address: net.IP4_Address, settings: Settings) {
    port: int = settings.port
    http_port: int = settings.http_port
    key: string = settings.admin_key
    tcp: ^relay.TcpServer = new(relay.TcpServer)
    http: ^relay.HttpServer = new(relay.HttpServer)
    bound, ok := relay.TcpServerInit(tcp, address, port)
    if !ok {
        fmt.println("cannot listen on port", port)
        os.exit(1)
    }
    tcp.trust_proxy, http.trust_proxy = settings.trust_proxy, settings.trust_proxy
    http_bound, http_ok := relay.HttpServerInit(http, &tcp.relay, address, http_port, key)
    if !http_ok {
        fmt.println("cannot listen on port", http_port)
        os.exit(1)
    }
    fmt.printfln("relay: clients on %d, HTTP on %d%s%s", bound, http_bound, "" if len(key) > 0 else " (no admin key: drain and retire are off)", " (client addresses from X-Forwarded-For)" if settings.trust_proxy else "")
    start: time.Tick = time.tick_now()
    last_update, last_report: i64
    for {
        now: i64 = i64(time.duration_milliseconds(time.tick_since(start)))
        relay.TcpServerUpdate(tcp, now)
        relay.HttpServerUpdate(http, now)
        if now - last_update >= 30_000 { relay.RelayUpdate(&tcp.relay, now); last_update = now }
        if now - last_report >= 60_000 {
            stats: relay.Stats = relay.RelayStats(&tcp.relay)
            fmt.printfln("relay: %d rooms, %d players, %d connections, %d joins, %d bytes relayed; refused %d, failed logins %d, rate limited %d, rooms full %d", stats.rooms, stats.players, stats.connections, stats.joins, stats.relayed, stats.refused, stats.failures, stats.rate_limited, stats.room_full)
            last_report = now
        }
        if tcp.relay.retired && relay.RelayEmpty(&tcp.relay) { break }
        time.sleep(2 * time.Millisecond)
    }
    relay.TcpServerClose(tcp)
    relay.HttpServerClose(http)
    fmt.println("relay: retired")
}

// ---- check

fail :: proc(what: string) -> ! {
    fmt.println("FAIL", what)
    os.exit(1)
}

http_call :: proc(address: net.IP4_Address, port: int, request: string) -> string {
    socket, error := net.dial_tcp_from_endpoint({address = address, port = port})
    if error != nil { fail("connect to the HTTP port") }
    defer net.close(socket)
    net.set_option(socket, .Receive_Timeout, 3 * time.Second)
    net.send_tcp(socket, transmute([]u8)request)
    buffer: [2048]u8
    length: int
    for length < len(buffer) {
        count, receive_error := net.recv_tcp(socket, buffer[length:])
        if receive_error != nil || count == 0 { break }
        length += count
    }
    return strings.clone(string(buffer[:length]))
}

field :: proc(response: string, key: string) -> string {
    marker: string = fmt.tprintf("\"%s\":\"", key)
    start: int = strings.index(response, marker)
    if start < 0 { fail(fmt.tprintf("no %s in the answer: %s", key, response)) }
    rest: string = response[start + len(marker):]
    return rest[:strings.index_byte(rest, '"')]
}

// Frames of the relay: [length u16 LE][payload]
frame_send :: proc(socket: net.TCP_Socket, data: []u8) {
    frame: [2 + relay.FRAME_MAX]u8
    n: int = relay.FrameWrite(frame[:], data)
    net.send_tcp(socket, frame[:n])
}

frame_take :: proc(socket: net.TCP_Socket, out: []u8) -> int {
    header: [2]u8
    if !read_all(socket, header[:]) { fail("the relay closed or was silent") }
    length: int = int(header[0]) | int(header[1]) << 8
    if length > len(out) || !read_all(socket, out[:length]) { fail("bad frame") }
    return length
}

read_all :: proc(socket: net.TCP_Socket, out: []u8) -> bool {
    got: int
    for got < len(out) {
        count, error := net.recv_tcp(socket, out[got:])
        if error != nil || count == 0 { return false }
        got += count
    }
    return true
}

connect :: proc(address: net.IP4_Address, port: int, name: string, secret: string) -> net.TCP_Socket {
    socket, error := net.dial_tcp_from_endpoint({address = address, port = port})
    if error != nil { fail("connect to the client port") }
    net.set_option(socket, .Receive_Timeout, 3 * time.Second)
    message: [2 + relay.NAME_MAX + relay.SECRET_LENGTH]u8
    message[0], message[1] = relay.AUTH, u8(len(name))
    copy(message[2:], name)
    copy(message[2 + len(name):], secret)
    frame_send(socket, message[:2 + len(name) + relay.SECRET_LENGTH])
    return socket
}

check :: proc(address: net.IP4_Address, port: int, http_port: int) {
    name: string = fmt.tprintf("check-%d", time.now()._nsec % 1_000_000)
    created: string = http_call(address, http_port, fmt.tprintf("POST /rooms?name=%s HTTP/1.1\r\nHost: relay\r\n\r\n", name))
    if !strings.has_prefix(created, "HTTP/1.1 200") { fail(fmt.tprintf("create room: %s", created)) }
    host_secret: string = field(created, "host_secret")
    joined: string = http_call(address, http_port, fmt.tprintf("GET /rooms/%s/join HTTP/1.1\r\nHost: relay\r\n\r\n", name))
    guest_secret: string = field(joined, "client_secret")

    out: [64]u8
    host: net.TCP_Socket = connect(address, port, name, host_secret)
    defer net.close(host)
    if n: int = frame_take(host, out[:]); n != 1 || out[0] != u8(relay.Server.AUTHENTICATED) { fail("host not authenticated") }
    guest: net.TCP_Socket = connect(address, port, name, guest_secret)
    defer net.close(guest)
    if n: int = frame_take(guest, out[:]); n != 1 || out[0] != u8(relay.Server.AUTHENTICATED) { fail("guest not authenticated") }
    n: int = frame_take(host, out[:])
    if n != 5 || out[0] != u8(relay.Server.CLIENT_CONNECTED) { fail("host was not told of the guest") }
    guest_id: [4]u8
    copy(guest_id[:], out[1:5])

    frame_send(guest, {10, 20, 30})
    n = frame_take(host, out[:])
    if n != 8 || out[0] != u8(relay.Server.CLIENT_DATA) || out[5] != 10 || out[7] != 30 { fail("guest data did not reach the host") }
    reply: [7]u8 = {u8(relay.Host.SEND_ONE), guest_id[0], guest_id[1], guest_id[2], guest_id[3], 7, 9}
    frame_send(host, reply[:])
    n = frame_take(guest, out[:])
    if n != 2 || out[0] != 7 || out[1] != 9 { fail("host data did not reach the guest") }
    fmt.println("RESULT relay check passed")
}

// ---- drain

// POST with the admin key; the status line of the answer
admin_call :: proc(address: net.IP4_Address, port: int, path: string, key: string) -> string {
    return http_call(address, port, fmt.tprintf("POST %s HTTP/1.1\r\nHost: relay\r\nX-Admin-Key: %s\r\n\r\n", path, key))
}

drain :: proc(address: net.IP4_Address, settings: Settings) {
    if len(settings.admin_key) == 0 { fail("no admin key (--admin-key, the config file or RELAY_ADMIN_KEY)") }
    drained: string = admin_call(address, settings.http_port, "/drain", settings.admin_key)
    if !strings.has_prefix(drained, "HTTP/1.1 200") { fail(fmt.tprintf("drain refused: %s", drained)) }
    fmt.println("relay: draining, no new rooms")
    deadline: time.Time = time.time_add(time.now(), time.Duration(settings.wait) * time.Second)
    for {
        retired: string = admin_call(address, settings.http_port, "/retire", settings.admin_key)
        if strings.has_prefix(retired, "HTTP/1.1 200") {
            fmt.println("relay: retired")
            return
        }
        if time.diff(time.now(), deadline) <= 0 { fail("still holds players after the wait") }
        time.sleep(500 * time.Millisecond)
    }
}

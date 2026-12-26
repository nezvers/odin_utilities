#+build !js
package relay

// The HTTP side of the relay (peer_to_peer/RELAY.md, 4): rooms are made, found, handed over and the operator drains the relay with plain HTTP/1.1 requests. It calls the
// `Relay` directly, so it runs on the thread that updates the relay: no lock. One request per connection (`Connection: close`), no body is read, secrets travel in headers
// (a query string ends up in logs), names are limited to letters, digits, `_`, `-` and `.` (no URL decoding).
//
//   POST /rooms?name=N                          -> 200 {"host_secret"}                          (a room is made)
//   GET  /rooms/N/join                          -> 200 {"client_secret"}
//   POST /rooms/N/authorize?player=P            header X-Secret: host secret -> {"token","generation"}
//   POST /rooms/N/claim?player=P&generation=G   header X-Secret: host secret, token or client secret -> {"host_secret","client_secret","generation"}
//   GET  /status                                -> 200 {"rooms","players","connections","joins","draining"}
//   POST /drain, POST /retire                   header X-Admin-Key (the key given to `HttpServerInit`; no key set: refused)
//
// A page of another site may call it: every answer allows any origin and `OPTIONS` is answered (relay_client.js). Errors: 400 bad request or name, 403 wrong secret or key, 404 no such room, 409 the room exists or has a host or the generation moved on, 503 draining, retired or full.
// Limits: an address that gets FAILED_MAX answers of 403 or makes CREATED_MAX rooms in a minute gets 429 for a minute (`failures`, `creations`); no TLS (put a TLS terminating proxy in front), no keep alive, no body, headers up to REQUEST_MAX bytes, a request that is not complete in REQUEST_MS is dropped.

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"

HTTP_SLOTS :: 64
REQUEST_MAX :: 4096
RESPONSE_MAX :: 1280
REQUEST_MS :: 5000
FAILED_MAX :: 10                              // 403 answers to one address within a minute ...
CREATED_MAX :: 30                             // ... or rooms made by it ...
LIMIT_WINDOW_MS :: 60_000
LIMIT_BAN_MS :: 60_000                        // ... and its requests get 429 for this long

HttpSlot :: struct {
    used:      bool,
    socket:    net.TCP_Socket,
    since:     i64,
    address:   u32,
    status:    int,
    in_length: int,
    out_length: int,
    sent:      int,
    answered:  bool,
    input:     [REQUEST_MAX]u8,
    output:    [RESPONSE_MAX]u8,
}

HttpServer :: struct {
    relay:     ^Relay,
    listener:  net.TCP_Socket,
    open:      bool,
    admin_key: [64]u8,
    admin_length: int,
    trust_proxy: bool,                        // as TcpServer.trust_proxy
    failures:  Limiter,
    creations: Limiter,
    slots:     [HTTP_SLOTS]HttpSlot,
}

// `admin_key` empty: drain and retire are refused. Returns the port in use.
HttpServerInit :: proc(server: ^HttpServer, relay: ^Relay, address: net.Address, port: int, admin_key: string) -> (bound: int, ok: bool) {
    if len(admin_key) > len(server.admin_key) { return 0, false }
    server.relay = relay
    LimiterInit(&server.failures, FAILED_MAX, LIMIT_WINDOW_MS, LIMIT_BAN_MS)
    LimiterInit(&server.creations, CREATED_MAX, LIMIT_WINDOW_MS, LIMIT_BAN_MS)
    server.admin_length = copy(server.admin_key[:], admin_key)
    listener, error := net.listen_tcp({address = address, port = port})
    if error != nil { return 0, false }
    endpoint, endpoint_error := net.bound_endpoint(listener)
    if endpoint_error != nil { net.close(listener); return 0, false }
    net.set_blocking(listener, false)
    server.listener, server.open = listener, true
    return endpoint.port, true
}

HttpServerClose :: proc(server: ^HttpServer) {
    for &slot in server.slots {
        if slot.used { net.close(slot.socket); slot = {} }
    }
    if server.open { net.close(server.listener); server.open = false }
}

HttpServerUpdate :: proc(server: ^HttpServer, now_ms: i64) {
    for {
        client, source, error := net.accept_tcp(server.listener)
        if error != nil { break }
        net.set_blocking(client, false)
        index: int = -1
        for &slot, i in server.slots { if !slot.used { index = i; break } }
        if index < 0 { net.close(client); continue }
        server.slots[index] = {used = true, socket = client, since = now_ms, address = AddressOf(source.address)}
    }
    for &slot in server.slots {
        if !slot.used { continue }
        done: bool
        if !slot.answered {
            done = !http_read(server, &slot, now_ms)
        }
        if slot.answered && !done {
            for slot.sent < slot.out_length {
                count, error := net.send_tcp(slot.socket, slot.output[slot.sent:slot.out_length])
                if error != nil || count <= 0 {
                    if error != net.TCP_Send_Error.Would_Block { done = true }
                    break
                }
                slot.sent += count
            }
            if slot.sent >= slot.out_length { done = true }
        }
        if done || now_ms - slot.since >= REQUEST_MS {
            net.close(slot.socket)
            slot = {}
        }
    }
}

// false: the connection is to be closed
@(private)
http_read :: proc(server: ^HttpServer, slot: ^HttpSlot, now_ms: i64) -> bool {
    for slot.in_length < REQUEST_MAX {
        count, error := net.recv_tcp(slot.socket, slot.input[slot.in_length:])
        if error != nil || count == 0 {
            if error == net.TCP_Recv_Error.Would_Block || error == net.TCP_Recv_Error.Timeout { break }
            return false
        }
        slot.in_length += count
    }
    request: string = string(slot.input[:slot.in_length])
    end: int = strings.index(request, "\r\n\r\n")
    if end < 0 {
        if slot.in_length >= REQUEST_MAX { respond(slot, 431, "request too large") }
        return true
    }
    if server.trust_proxy && slot.address == LOOPBACK {
        if forwarded: u32 = ForwardedAddress(request[:end]); forwarded != 0 { slot.address = forwarded }
    }
    if LimiterBanned(&server.failures, slot.address, now_ms) || LimiterBanned(&server.creations, slot.address, now_ms) {
        server.relay.refused += 1
        respond(slot, 429, "{\"error\":\"TOO_MANY_REQUESTS\"}")
        return true
    }
    handle(server, slot, request[:end], now_ms)
    // a wrong secret or key counts against the address, so does every room it makes
    if slot.status == 403 { LimiterNote(&server.failures, slot.address, now_ms) }
    return true
}

@(private)
respond :: proc(slot: ^HttpSlot, status: int, body: string) {
    reason: string
    switch status {
    case 200: reason = "OK"
    case 400: reason = "Bad Request"
    case 403: reason = "Forbidden"
    case 404: reason = "Not Found"
    case 405: reason = "Method Not Allowed"
    case 409: reason = "Conflict"
    case 429: reason = "Too Many Requests"
    case 431: reason = "Request Header Fields Too Large"
    case: reason = "Service Unavailable"
    }
    text: string = fmt.bprintf(slot.output[:], "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nAccess-Control-Allow-Headers: X-Secret, X-Admin-Key\r\nAccess-Control-Allow-Methods: GET, POST, OPTIONS\r\nContent-Length: %d\r\nConnection: close\r\n\r\n%s", status, reason, len(body), body)
    slot.out_length, slot.answered, slot.status = len(text), true, status
}

@(private)
fault_response :: proc(slot: ^HttpSlot, fault: Fault) {
    status: int
    switch fault {
    case .NONE: status = 200
    case .BAD_NAME: status = 400
    case .NOT_FOUND: status = 404
    case .INVALID_SECRET: status = 403
    case .EXISTS, .HOST_CONNECTED, .GENERATION_MISMATCH: status = 409
    case .DRAINING, .RETIRED, .FULL: status = 503
    }
    body: [64]u8
    respond(slot, status, fmt.bprintf(body[:], "{{\"error\":\"%v\"}}", fault))
}

@(private)
header_value :: proc(headers: string, name: string) -> string {
    rest: string = headers
    for line in strings.split_lines_iterator(&rest) {
        colon: int = strings.index_byte(line, ':')
        if colon < 0 || !strings.equal_fold(line[:colon], name) { continue }
        return strings.trim_space(line[colon + 1:])
    }
    return ""
}

@(private)
query_value :: proc(query: string, key: string) -> (value: string, found: bool) {
    rest: string = query
    for pair in strings.split_iterator(&rest, "&") {
        equals: int = strings.index_byte(pair, '=')
        if equals > 0 && pair[:equals] == key { return pair[equals + 1:], true }
    }
    return "", false
}

@(private)
name_ok :: proc(name: string) -> bool {
    if len(name) == 0 || len(name) > NAME_MAX { return false }
    for c in transmute([]u8)name {
        if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '-' || c == '.') { return false }
    }
    return true
}

@(private)
secret_from :: proc(text: string) -> (secret: Secret, ok: bool) {
    if len(text) != SECRET_LENGTH { return {}, false }
    copy(secret[:], text)
    return secret, true
}

@(private)
handle :: proc(server: ^HttpServer, slot: ^HttpSlot, head: string, now_ms: i64) {
    relay: ^Relay = server.relay
    line_end: int = strings.index(head, "\r\n")
    request_line: string = head if line_end < 0 else head[:line_end]
    headers: string = "" if line_end < 0 else head[line_end + 2:]
    parts: [3]string
    rest: string = request_line
    for i in 0 ..< 3 {
        part, _ := strings.split_iterator(&rest, " ")
        parts[i] = part
    }
    method, target := parts[0], parts[1]
    if !strings.has_prefix(parts[2], "HTTP/1.") || len(target) == 0 || target[0] != '/' { respond(slot, 400, "{\"error\":\"BAD_REQUEST\"}"); return }
    path, query: string = target, ""
    if mark := strings.index_byte(target, '?'); mark >= 0 { path, query = target[:mark], target[mark + 1:] }
    // the preflight of a page of another site (the secrets travel in headers a page may not send without it)
    if method == "OPTIONS" { respond(slot, 200, "{}"); return }
    secret_text: string = header_value(headers, "X-Secret")
    body: [RESPONSE_MAX / 2]u8

    switch {
    case path == "/status":
        if method != "GET" { respond(slot, 405, "{\"error\":\"METHOD\"}"); return }
        stats: Stats = RelayStats(relay)
        respond(slot, 200, fmt.bprintf(body[:], "{{\"rooms\":%d,\"players\":%d,\"connections\":%d,\"joins\":%d,\"failures\":%d,\"refused\":%d,\"rate_limited\":%d,\"room_full\":%d,\"draining\":%v}}",
            stats.rooms, stats.players, stats.connections, stats.joins, stats.failures, stats.refused, stats.rate_limited, stats.room_full, relay.draining))
    case path == "/drain" || path == "/retire":
        if method != "POST" { respond(slot, 405, "{\"error\":\"METHOD\"}"); return }
        key: string = header_value(headers, "X-Admin-Key")
        if server.admin_length == 0 || !constant_time_equal(key, string(server.admin_key[:server.admin_length])) { fault_response(slot, .INVALID_SECRET); return }
        if path == "/drain" {
            RelayDrain(relay)
        } else if RelayUpdate(relay, now_ms); !RelayRetire(relay) {
            respond(slot, 409, "{\"error\":\"NOT_EMPTY\"}")
            return
        }
        respond(slot, 200, "{}")
    case path == "/rooms":
        if method != "POST" { respond(slot, 405, "{\"error\":\"METHOD\"}"); return }
        name, found := query_value(query, "name")
        if !found || !name_ok(name) { fault_response(slot, .BAD_NAME); return }
        host_secret, fault := RelayCreateRoom(relay, name, now_ms)
        if fault != .NONE { fault_response(slot, fault); return }
        LimiterNote(&server.creations, slot.address, now_ms)
        respond(slot, 200, fmt.bprintf(body[:], "{{\"host_secret\":\"%s\"}}", string(host_secret[:])))
    case strings.has_prefix(path, "/rooms/"):
        tail: string = path[len("/rooms/"):]
        slash: int = strings.index_byte(tail, '/')
        if slash < 0 { respond(slot, 404, "{\"error\":\"NOT_FOUND\"}"); return }
        name, action: string = tail[:slash], tail[slash + 1:]
        if !name_ok(name) { fault_response(slot, .BAD_NAME); return }
        player: u32
        if text, found := query_value(query, "player"); found {
            value, ok := strconv.parse_uint(text, 10)
            if !ok || value > 0xFFFFFFFF { fault_response(slot, .BAD_NAME); return }
            player = u32(value)
        }
        switch {
        case action == "join" && method == "GET":
            client_secret, fault := RelayJoin(relay, name)
            if fault != .NONE { fault_response(slot, fault); return }
            respond(slot, 200, fmt.bprintf(body[:], "{{\"client_secret\":\"%s\"}}", string(client_secret[:])))
        case action == "authorize" && method == "POST":
            secret, ok := secret_from(secret_text)
            if !ok { fault_response(slot, .INVALID_SECRET); return }
            token, generation, fault := RelayAuthorize(relay, name, secret, player, now_ms)
            if fault != .NONE { fault_response(slot, fault); return }
            respond(slot, 200, fmt.bprintf(body[:], "{{\"token\":\"%s\",\"generation\":%d}}", string(token[:]), generation))
        case action == "claim" && method == "POST":
            secret, ok := secret_from(secret_text)
            if !ok { fault_response(slot, .INVALID_SECRET); return }
            expected: int = -1
            if text, found := query_value(query, "generation"); found {
                value, parsed := strconv.parse_int(text, 10)
                if !parsed { fault_response(slot, .BAD_NAME); return }
                expected = value
            }
            host_secret, client_secret, generation, fault := RelayClaim(relay, name, secret, player, expected, now_ms)
            if fault != .NONE { fault_response(slot, fault); return }
            respond(slot, 200, fmt.bprintf(body[:], "{{\"host_secret\":\"%s\",\"client_secret\":\"%s\",\"generation\":%d}}", string(host_secret[:]), string(client_secret[:]), generation))
        case:
            respond(slot, 404, "{\"error\":\"NOT_FOUND\"}")
        }
    case:
        respond(slot, 404, "{\"error\":\"NOT_FOUND\"}")
    }
}

@(private)
constant_time_equal :: proc(a: string, b: string) -> bool {
    if len(a) != len(b) { return false }
    difference: u8
    for i in 0 ..< len(a) { difference |= a[i] ~ b[i] }
    return difference == 0
}

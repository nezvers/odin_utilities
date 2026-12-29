#+build !js
package relay

import "core:fmt"
import "core:net"
import "core:strings"
import "core:testing"
import "core:time"

// One request, answered when the server closes the connection
request :: proc(http: ^HttpServer, port: int, text: string, now: ^i64, response: []u8) -> string {
    // A connect that fails before anything was sent is tried again: a 2017 phone answered Invalid_Argument now and then (the kernel resets a socket whose peer was quick)
    socket: net.TCP_Socket
    error: net.Network_Error
    for _ in 0 ..< 3 {
        socket, error = net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = port})
        if error == nil { break }
        time.sleep(5 * time.Millisecond)
    }
    if error != nil { return "" }
    defer net.close(socket)
    net.set_blocking(socket, false)
    net.send_tcp(socket, transmute([]u8)text)
    length: int
    for _ in 0 ..< 2000 {
        HttpServerUpdate(http, now^)
        for length < len(response) {
            count, receive_error := net.recv_tcp(socket, response[length:])
            if receive_error != nil || count == 0 {
                if count == 0 && receive_error == nil { return string(response[:length]) }
                if receive_error != net.TCP_Recv_Error.Would_Block && receive_error != net.TCP_Recv_Error.Timeout { return string(response[:length]) }
                break
            }
            length += count
        }
        now^ += 1
        time.sleep(time.Millisecond)
    }
    return string(response[:length])
}

// Value of a "key":"..." field of the JSON answer
field :: proc(response: string, key: string) -> string {
    marker: string = fmt.tprintf("\"%s\":\"", key)
    start: int = strings.index(response, marker)
    if start < 0 { return "" }
    rest: string = response[start + len(marker):]
    return rest[:strings.index_byte(rest, '"')]
}

@(test)
test_the_http_api_makes_rooms_and_hands_them_over :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "operator")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    now: i64
    buffer: [1024]u8
    context.allocator = context.temp_allocator

    response: string = request(http, port, "POST /rooms?name=game-1 HTTP/1.1\r\nHost: x\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
    host_secret: string = strings.clone(field(response, "host_secret"))
    testing.expect_value(t, len(host_secret), SECRET_LENGTH)

    response = request(http, port, "POST /rooms?name=game-1 HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))        // nobody was admitted: made again
    host_secret = strings.clone(field(response, "host_secret"))

    response = request(http, port, "GET /rooms/game-1/join HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
    client_secret: string = strings.clone(field(response, "client_secret"))
    testing.expect_value(t, len(client_secret), SECRET_LENGTH)

    response = request(http, port, "GET /rooms/nothing/join HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 404"))
    response = request(http, port, "POST /rooms?name=bad/name HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 400"))
    response = request(http, port, "DELETE /status HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 405"))
    response = request(http, port, "nonsense\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 400"))

    // authorize needs the host secret, then a claim by the token moves the generation on; the old secret is dead
    response = request(http, port, "POST /rooms/game-1/authorize?player=0 HTTP/1.1\r\nX-Secret: 0123\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 403"))
    text: string = fmt.tprintf("POST /rooms/game-1/authorize?player=0 HTTP/1.1\r\nx-secret: %s\r\n\r\n", host_secret)
    response = request(http, port, text, &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
    token: string = strings.clone(field(response, "token"))
    text = fmt.tprintf("POST /rooms/game-1/claim?generation=5 HTTP/1.1\r\nX-Secret: %s\r\n\r\n", token)
    response = request(http, port, text, &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 409"))
    text = fmt.tprintf("POST /rooms/game-1/claim?generation=0 HTTP/1.1\r\nX-Secret: %s\r\n\r\n", token)
    response = request(http, port, text, &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
    testing.expect(t, strings.contains(response, "\"generation\":1"))
    testing.expect(t, field(response, "host_secret") != host_secret)

    response = request(http, port, "GET /status HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.contains(response, "\"rooms\":1") && strings.contains(response, "\"draining\":false"))
}

@(test)
test_only_the_operator_can_drain_and_retire :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "operator")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    now: i64
    buffer: [1024]u8

    response: string = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: guess\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 403") && !relay.draining)
    response = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: operator\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200") && relay.draining)
    response = request(http, port, "POST /rooms?name=late HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 503"))
    response = request(http, port, "POST /retire HTTP/1.1\r\nX-Admin-Key: operator\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200") && relay.retired)
}

@(test)
test_a_request_that_never_ends_is_dropped_and_no_key_means_no_operator :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    now: i64
    buffer: [1024]u8
    response: string = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: \r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 403") && !relay.draining)

    socket, error := net.dial_tcp_from_endpoint({address = net.IP4_Loopback, port = port})
    if !testing.expect(t, error == nil) { return }
    defer net.close(socket)
    net.send_tcp(socket, transmute([]u8)string("GET /status HTT"))
    for _ in 0 ..< 50 {
        HttpServerUpdate(http, now)
        time.sleep(time.Millisecond)
    }
    open: int
    for &slot in http.slots { if slot.used { open += 1 } }
    testing.expect_value(t, open, 1)
    HttpServerUpdate(http, now + REQUEST_MS)
    open = 0
    for &slot in http.slots { if slot.used { open += 1 } }
    testing.expect_value(t, open, 0)
}

@(test)
test_an_address_with_many_wrong_secrets_or_new_rooms_gets_429 :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "operator")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    now: i64
    buffer: [1024]u8

    for _ in 0 ..< FAILED_MAX {
        response: string = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: guess\r\n\r\n", &now, buffer[:])
        testing.expect(t, strings.has_prefix(response, "HTTP/1.1 403"))
    }
    // even the right key is answered 429 now; the limit ends with the ban
    response: string = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: operator\r\n\r\n", &now, buffer[:])
    testing.expectf(t, strings.has_prefix(response, "HTTP/1.1 429") && !relay.draining, "response [%s] draining %v", response, relay.draining)
    now += LIMIT_BAN_MS
    response = request(http, port, "POST /drain HTTP/1.1\r\nX-Admin-Key: operator\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200") && relay.draining)

    // room making: a fresh relay state
    relay.draining = false
    now += LIMIT_WINDOW_MS
    for i in 0 ..< CREATED_MAX {
        text: string = fmt.tprintf("POST /rooms?name=r%d HTTP/1.1\r\n\r\n", i)
        response = request(http, port, text, &now, buffer[:])
        testing.expectf(t, strings.has_prefix(response, "HTTP/1.1 200"), "room %d: %q", i, response)
    }
    response = request(http, port, "POST /rooms?name=more HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 429"))
    testing.expect(t, RelayStats(relay).refused >= 2)
}

@(test)
test_behind_a_proxy_the_limit_follows_the_forwarded_address :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "operator")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    http.trust_proxy = true
    now: i64
    buffer: [1024]u8
    for _ in 0 ..< FAILED_MAX {
        request(http, port, "POST /drain HTTP/1.1\r\nX-Forwarded-For: 203.0.113.5\r\nX-Admin-Key: guess\r\n\r\n", &now, buffer[:])
    }
    response: string = request(http, port, "GET /status HTTP/1.1\r\nX-Forwarded-For: 203.0.113.5\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 429"))
    // another client behind the same proxy is not affected, nor is the proxy itself
    response = request(http, port, "GET /status HTTP/1.1\r\nX-Forwarded-For: 203.0.113.6\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
    response = request(http, port, "GET /status HTTP/1.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 200"))
}

@(test)
test_without_trust_the_forwarded_header_is_ignored :: proc(t: ^testing.T) {
    relay: ^Relay = new(Relay)
    defer free(relay)
    RelayInit(relay, nil, proc(user: rawptr, connection: u32, data: []byte) {}, proc(user: rawptr, connection: u32) {})
    http: ^HttpServer = new(HttpServer)
    defer free(http)
    port, ok := HttpServerInit(http, relay, net.IP4_Loopback, 0, "operator")
    if !testing.expect(t, ok) { return }
    defer HttpServerClose(http)
    now: i64
    buffer: [1024]u8
    for i in 0 ..< FAILED_MAX {
        text: string = fmt.tprintf("POST /drain HTTP/1.1\r\nX-Forwarded-For: 203.0.113.%d\r\nX-Admin-Key: guess\r\n\r\n", i)
        request(http, port, text, &now, buffer[:])
    }
    // every try came from the real address, so a fresh forged address does not help
    response: string = request(http, port, "GET /status HTTP/1.1\r\nX-Forwarded-For: 198.51.100.1\r\n\r\n", &now, buffer[:])
    testing.expect(t, strings.has_prefix(response, "HTTP/1.1 429"))
}

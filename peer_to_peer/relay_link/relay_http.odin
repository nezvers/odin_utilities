#+build !js
package relay_link

// The two HTTP calls a client of the relay needs after the room was made: the current client secret of a room (`HttpJoin`) and the handoff of a room whose host is gone (`HttpClaim`).
// Blocking, one request per connection, a few hundred bytes: call them from the moment that decides (a guest elected as the new host), not every frame.

import "core:fmt"
import "core:net"
import "core:strconv"
import "core:strings"
import "core:time"
import relay "../relay"

HTTP_TIMEOUT_MS :: 5000

// POST /rooms?name=N: makes the room, returns the secret of its host (409: the name is taken)
HttpCreateRoom :: proc(address: net.IP4_Address, port: int, room: string) -> (host_secret: relay.Secret, status: int) {
    body, code := request(address, port, fmt.tprintf("POST /rooms?name=%s HTTP/1.1\r\nHost: relay\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", room))
    if code != 200 { return {}, code }
    secret, ok := json_secret(body, "host_secret")
    return secret, 200 if ok else 0
}

// GET /rooms/N/join: the secret a guest logs in with
HttpJoin :: proc(address: net.IP4_Address, port: int, room: string) -> (client_secret: relay.Secret, ok: bool) {
    body, status := request(address, port, fmt.tprintf("GET /rooms/%s/join HTTP/1.1\r\nHost: relay\r\nConnection: close\r\n\r\n", room))
    if status != 200 { return {}, false }
    return json_secret(body, "client_secret")
}

// POST /rooms/N/authorize?player=P (the host): a one time token, valid for a minute, with which player P (0: any) can take the room over while the host is still there
HttpAuthorize :: proc(address: net.IP4_Address, port: int, room: string, host_secret: relay.Secret, player: u32) -> (token: relay.Secret, ok: bool) {
    host_secret: relay.Secret = host_secret
    body, status := request(address, port, fmt.tprintf("POST /rooms/%s/authorize?player=%d HTTP/1.1\r\nHost: relay\r\nX-Secret: %s\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", room, player, string(host_secret[:])))
    if status != 200 { return {}, false }
    return json_secret(body, "token")
}

// POST /rooms/N/claim: the room is handed over to whoever calls this with a secret that may take it (the host's, a one time token, or the guests' secret once the host is gone).
// `generation` < 0: any; else the generation the caller saw, so that two guests racing for the room do not both win (the loser gets `.GENERATION_MISMATCH`: HTTP 409).
// The answer holds the new secrets of the room and its new generation: the caller logs in as the host with `host_secret`, the guests with the new `client_secret`.
HttpClaim :: proc(address: net.IP4_Address, port: int, room: string, secret: relay.Secret, player: u32, generation: int) -> (host_secret: relay.Secret, client_secret: relay.Secret, new_generation: int, status: int) {
    secret: relay.Secret = secret
    text: string = fmt.tprintf("POST /rooms/%s/claim?player=%d%s HTTP/1.1\r\nHost: relay\r\nX-Secret: %s\r\nConnection: close\r\nContent-Length: 0\r\n\r\n", room, player, fmt.tprintf("&generation=%d", generation) if generation >= 0 else "", string(secret[:]))
    body, code := request(address, port, text)
    if code != 200 { return {}, {}, 0, code }
    host_ok, client_ok: bool
    host_secret, host_ok = json_secret(body, "host_secret")
    client_secret, client_ok = json_secret(body, "client_secret")
    value, found := json_number(body, "generation")
    if !host_ok || !client_ok || !found { return {}, {}, 0, 0 }
    return host_secret, client_secret, value, 200
}

@(private)
request :: proc(address: net.IP4_Address, port: int, text: string) -> (body: string, status: int) {
    socket, error := net.dial_tcp_from_endpoint({address = address, port = port})
    if error != nil { return "", 0 }
    defer net.close(socket)
    net.set_option(socket, .Receive_Timeout, time.Millisecond * HTTP_TIMEOUT_MS)
    if _, send_error := net.send_tcp(socket, transmute([]u8)text); send_error != nil { return "", 0 }
    buffer := make([]u8, 4096, context.temp_allocator)
    length: int
    for length < len(buffer) {
        count, recv_error := net.recv_tcp(socket, buffer[length:])
        if recv_error != nil || count == 0 { break }       // the server closes after the answer
        length += count
    }
    answer: string = string(buffer[:length])
    // "HTTP/1.1 200 OK"
    space: int = strings.index_byte(answer, ' ')
    if space < 0 || len(answer) < space + 4 { return "", 0 }
    code, ok := strconv.parse_int(answer[space + 1:space + 4], 10)
    if !ok { return "", 0 }
    split: int = strings.index(answer, "\r\n\r\n")
    if split < 0 { return "", code }
    return answer[split + 4:], code
}

@(private)
json_secret :: proc(body: string, key: string) -> (secret: relay.Secret, ok: bool) {
    at: int = strings.index(body, fmt.tprintf("\"%s\":\"", key))
    if at < 0 { return {}, false }
    start: int = at + len(key) + 4
    if start + relay.SECRET_LENGTH > len(body) { return {}, false }
    copy(secret[:], body[start:start + relay.SECRET_LENGTH])
    return secret, true
}

@(private)
json_number :: proc(body: string, key: string) -> (value: int, ok: bool) {
    at: int = strings.index(body, fmt.tprintf("\"%s\":", key))
    if at < 0 { return 0, false }
    start: int = at + len(key) + 3
    end: int = start
    for end < len(body) && body[end] >= '0' && body[end] <= '9' { end += 1 }
    return strconv.parse_int(body[start:end], 10)
}

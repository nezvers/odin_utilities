#+build !js
package p2p

// The public Freenet gateways, read from freenet.org at startup like the node program does ("peers re-fetch this file at every startup"):
// `gateways.toml` names each gateway and the file of its key, the key file is the hex text of the static X25519 key. A gateway can move
// host or change key with that file only, so a program that shipped months ago still finds the network. Any failure (no network, a changed
// layout, a key that is not 64 hex characters) leaves the built in list in use: `FreenetGatewaysFetch` never returns a worse list than none.

import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import light "../freenet/light"

FREENET_GATEWAYS_URL_HOST :: "freenet.org"
FREENET_GATEWAYS_URL_DIR :: "/keys/"
FREENET_GATEWAYS_MAX :: 8
FREENET_GATEWAYS_STEP_MS :: 3000         // one request (connect and answer) gets this long; the whole fetch at most 1 + the number of gateways

// Where the parsed list lives: the strings of a `light.Gateway` point into `text`, so the struct has to outlive every Light that uses it.
FreenetGatewayList :: struct {
    gateways: [FREENET_GATEWAYS_MAX]light.Gateway,
    count: int,
    text: [2048]u8,
    used: int,
}

// What one `[[gateways]]` entry of the file said before the key was read.
@(private = "file")
GatewayEntry :: struct {
    hostname: string,
    key_file: string,
}

// Parses the TOML subset of the list ("name = "value"" lines, `[[gateways]]` starts an entry; comments and other lines are ignored).
// Returns the entries that have both a hostname and a key file, in file order.
@(private = "file")
freenetGatewaysParse :: proc(toml: string, entries: []GatewayEntry) -> int {
    count: int
    current: int = -1
    rest: string = toml
    for line in strings.split_lines_iterator(&rest) {
        text: string = strings.trim_space(line)
        if text == "[[gateways]]" {
            if count >= len(entries) {
                break
            }
            current = count
            entries[current] = {}
            count += 1
            continue
        }
        if current < 0 || len(text) == 0 || text[0] == '#' {
            continue
        }
        name, _, value := strings.partition(text, "=")
        name = strings.trim_space(name)
        value = strings.trim_space(value)
        if len(value) < 2 || value[0] != '"' {
            continue
        }
        end: int = strings.index_byte(value[1:], '"')
        if end < 0 {
            continue
        }
        value = value[1:1 + end]
        switch name {
        case "hostname":
            entries[current].hostname = value
        case "public_key":
            entries[current].key_file = value
        }
    }
    kept: int
    for i in 0 ..< count {
        if entries[i].hostname != "" && entries[i].key_file != "" {
            entries[kept] = entries[i]
            kept += 1
        }
    }
    return kept
}

@(private = "file")
freenetHexKey :: proc(body: string) -> (key: string, ok: bool) {
    key = strings.trim_space(body)
    if len(key) != 64 {
        return "", false
    }
    for c in transmute([]u8)key {
        if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
            return "", false
        }
    }
    return key, true
}

// A blocking HTTPS GET of `host`/`path`: the body (after the header, up to the end of the connection) into `buffer`.
@(private = "file")
freenetHttpsGet :: proc(host: string, path: string, buffer: []u8) -> (body: []u8, ok: bool) {
    socket, dial_error := net.dial_tcp_from_hostname_with_port_override(host, 443)
    if dial_error != nil {
        return nil, false
    }
    defer net.close(socket)
    timeout: time.Duration = FREENET_GATEWAYS_STEP_MS * time.Millisecond
    net.set_option(socket, .Receive_Timeout, timeout)
    net.set_option(socket, .Send_Timeout, timeout)
    tls := new(Tls)
    defer free(tls)
    if !TlsConnect(tls, socket, host) {
        return nil, false
    }
    defer TlsClose(tls)
    request: string = strings.concatenate({"GET ", path, " HTTP/1.1\r\nHost: ", host, "\r\nConnection: close\r\nUser-Agent: odin-freenet-light\r\n\r\n"}, context.temp_allocator)
    if !TlsWrite(tls, transmute([]u8)request) {
        return nil, false
    }
    start: time.Tick = time.tick_now()
    length: int
    for length < len(buffer) && time.tick_since(start) < timeout {
        count: int = TlsRead(tls, buffer[length:], true)
        if count < 0 {
            break               // closed: the whole answer is there (Connection: close)
        }
        length += count
    }
    text: string = string(buffer[:length])
    if !strings.has_prefix(text, "HTTP/1.1 200") && !strings.has_prefix(text, "HTTP/1.0 200") {
        return nil, false
    }
    header_end: int = strings.index(text, "\r\n\r\n")
    if header_end < 0 || length >= len(buffer) {
        return nil, false
    }
    return buffer[header_end + 4:length], true
}

@(private = "file")
freenetGatewaysStore :: proc(list: ^FreenetGatewayList, text: string) -> string {
    if list.used + len(text) > len(list.text) {
        return ""
    }
    at: int = list.used
    copy(list.text[at:], text)
    list.used += len(text)
    return string(list.text[at:list.used])
}

// Fetches the list into `list` (empty it first or use a new one). Returns the number of gateways read; 0 means "use the built in list".
// Blocks for up to a few seconds per request: call it before the session starts, not in a frame.
FreenetGatewaysFetch :: proc(list: ^FreenetGatewayList) -> int {
    list^ = {}
    page: [8192]u8
    body, ok := freenetHttpsGet(FREENET_GATEWAYS_URL_HOST, strings.concatenate({FREENET_GATEWAYS_URL_DIR, "gateways.toml"}, context.temp_allocator), page[:])
    if !ok {
        return 0
    }
    entries: [FREENET_GATEWAYS_MAX]GatewayEntry
    // the entries point into `page`, which the key requests would overwrite: keep them in the list text first
    count: int = freenetGatewaysParse(string(body), entries[:])
    hosts: [FREENET_GATEWAYS_MAX]string
    files: [FREENET_GATEWAYS_MAX]string
    for i in 0 ..< count {
        hosts[i] = freenetGatewaysStore(list, entries[i].hostname)
        files[i] = freenetGatewaysStore(list, entries[i].key_file)
    }
    for i in 0 ..< count {
        if hosts[i] == "" || files[i] == "" {
            continue
        }
        key_path: string = strings.concatenate({"/", files[i]}, context.temp_allocator)
        key_body, key_ok := freenetHttpsGet(FREENET_GATEWAYS_URL_HOST, key_path, page[:])
        if !key_ok {
            continue
        }
        key, valid := freenetHexKey(string(key_body))
        if !valid {
            continue
        }
        stored: string = freenetGatewaysStore(list, key)
        if stored == "" {
            continue
        }
        list.gateways[list.count] = {hosts[i], stored}
        list.count += 1
    }
    return list.count
}

// The process wide list: fetched once, then handed out again. `nil` means the built in list is to be used.
@(private = "file")
fetched_list: FreenetGatewayList
@(private = "file")
fetched_state: enum {
    UNTRIED,
    RUNNING,
    DONE,
}
@(private = "file")
fetched_thread: ^thread.Thread
@(private = "file")
fetched_lock: sync.Mutex

@(private = "file")
freenetGatewaysWork :: proc(_: ^thread.Thread) {
    FreenetGatewaysFetch(&fetched_list)
}

// Starts the fetch on a thread of its own and returns at once: call it as early as the program knows that Freenet will be used, so that
// `FreenetGatewaysCurrent` finds the list ready.
FreenetGatewaysPrefetch :: proc() {
    sync.mutex_guard(&fetched_lock)
    if fetched_state != .UNTRIED {
        return
    }
    fetched_state = .RUNNING
    fetched_thread = thread.create(freenetGatewaysWork)
    thread.start(fetched_thread)
}

// The list: waits for a prefetch that is still running, else fetches now (blocking).
FreenetGatewaysCurrent :: proc() -> []light.Gateway {
    sync.mutex_guard(&fetched_lock)
    switch fetched_state {
    case .UNTRIED:
        FreenetGatewaysFetch(&fetched_list)
    case .RUNNING:
        thread.join(fetched_thread)
        thread.destroy(fetched_thread)
        fetched_thread = nil
    case .DONE:
    }
    fetched_state = .DONE
    return fetched_list.gateways[:fetched_list.count] if fetched_list.count > 0 else nil
}

@(test)
FreenetGatewaysParseTest :: proc(t: ^testing.T) {
    toml: string = `# comment
[[gateways]]
public_key = "keys/a.pem"
[gateways.address]
hostname = "gw1.example.org:31337"

[[gateways]]
public_key = "keys/b.pem"
native = true
[gateways.address]
hostname = "gw2.example.org:31338" # trailing

[[gateways]]
hostname = "no-key.example.org:1"
`
    entries: [FREENET_GATEWAYS_MAX]GatewayEntry
    count: int = freenetGatewaysParse(toml, entries[:])
    testing.expect_value(t, count, 2)
    testing.expect_value(t, entries[0].hostname, "gw1.example.org:31337")
    testing.expect_value(t, entries[0].key_file, "keys/a.pem")
    testing.expect_value(t, entries[1].hostname, "gw2.example.org:31338")
    _, ok := freenetHexKey("25836988b1d2449f7971a3c553dc896619a170d9c6ad46e75c2443778d70585a\n")
    testing.expect(t, ok, "a key of 64 hex characters")
    _, ok = freenetHexKey("-----BEGIN PUBLIC KEY-----")
    testing.expect(t, !ok, "a PEM block is not a key")
}

// Against freenet.org itself (`P2P_LIVE=1`): the three gateways come back with 64 hex character keys.
@(test)
FreenetGatewaysLiveTest :: proc(t: ^testing.T) {
    if os.get_env("P2P_LIVE", context.temp_allocator) == "" {
        fmt.println("SKIPPED: set P2P_LIVE=1 to read the gateway list from freenet.org")
        return
    }
    list := new(FreenetGatewayList)
    defer free(list)
    count: int = FreenetGatewaysFetch(list)
    testing.expect(t, count >= 3, "the gateways of freenet.org were read")
    for i in 0 ..< count {
        testing.expect_value(t, len(list.gateways[i].key_hex), 64)
        fmt.println(list.gateways[i].address, list.gateways[i].key_hex)
    }
}

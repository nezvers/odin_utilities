#+build !js
package relay_link

// The relay as a way to play the sample game: `RelayDriverInstall` fills the hooks of demo_common/relay_driver.odin, so the menu offers "Host room on the relay" and "Join the
// room" and the whole handoff (relay_link/match.odin) runs under the game's own update. One game at a time: the state is global like the game's.

import "core:net"
import "core:strconv"
import "core:strings"
import p2p ".."
import demo "../demo_common"

@(private = "file")
Driver :: struct {
    match:     RelayMatch,
    address:   net.IP4_Address,         // of the open (or last tried) relay
    port:      int,
    http_port: int,
}

@(private = "file")
driver: Driver

// A desktop program calls this once, before the first frame: it makes the menu offer the relay, with the two fields filled in (they are typed over in the menu).
RelayDriverInstall :: proc(address: string, room: string) {
    demo.relay_fields_set(address, room)
    demo.relay_driver = {open_host = driver_open_host, open_guest = driver_open_guest, update = driver_update, link = driver_link, hand_over = driver_hand_over, close = driver_close}
}

// "IP", "IP:port" or "IP:port:http_port" (the defaults are what `tool/relay` listens on)
@(private = "file")
parse_address :: proc(text: string) -> (ok: bool) {
    driver.port, driver.http_port = 7777, 7778
    parts: []string = strings.split(strings.trim_space(text), ":", context.temp_allocator)
    address, parsed := net.parse_ip4_address(parts[0])
    if !parsed { return false }
    driver.address = address
    if len(parts) > 1 { driver.port = strconv.parse_int(parts[1]) or_return }
    if len(parts) > 2 { driver.http_port = strconv.parse_int(parts[2]) or_return }
    return true
}

@(private = "file")
driver_open_host :: proc(address: string, room: string) -> (link: ^p2p.Link, fault: string) {
    if driver.match.client != nil { driver_close() }
    if !parse_address(address) { return nil, "the relay address is not an IP address (IP or IP:port:http_port)" }
    if !RelayMatchHost(&driver.match, nil, driver.address, driver.port, driver.http_port, room) {
        RelayMatchClose(&driver.match)
        return nil, "the relay cannot be reached, or that room exists already"
    }
    return driver.match.link, ""
}

@(private = "file")
driver_open_guest :: proc(address: string, room: string) -> (link: ^p2p.Link, fault: string) {
    if driver.match.client != nil { driver_close() }
    if !parse_address(address) { return nil, "the relay address is not an IP address (IP or IP:port:http_port)" }
    if !RelayMatchGuest(&driver.match, nil, driver.address, driver.port, driver.http_port, room) {
        RelayMatchClose(&driver.match)
        return nil, "the relay cannot be reached, or there is no such room"
    }
    return driver.match.link, ""
}

@(private = "file")
driver_update :: proc(game: ^demo.Rollback, now_ms: i64) {
    if driver.match.client == nil { return }
    if game != nil { driver.match.game = game }
    RelayMatchUpdate(&driver.match, now_ms)
}

@(private = "file")
driver_link :: proc() -> ^p2p.Link {
    return driver.match.link
}

@(private = "file")
driver_hand_over :: proc(player: int, now_ms: i64) -> bool {
    if driver.match.client == nil { return false }
    return RelayMatchHandOver(&driver.match, player, now_ms)
}

@(private = "file")
driver_close :: proc() {
    if driver.match.client == nil { return }
    if driver.match.link != nil { p2p.LinkClose(driver.match.link) }       // the goodbyes go out through the relay connection
    RelayMatchClose(&driver.match)
}

// The command line of a demo program: `--relay IP[:port[:http_port]]` and `--room NAME` fill the menu's fields (default address 127.0.0.1). Installs the driver on any desktop
// program that calls it. Returns the other arguments (what the program reads as its own, e.g. a code to join).
RelayDriverFromArgs :: proc(args: []string, allocator := context.temp_allocator) -> (rest: []string) {
    address, room: string = "127.0.0.1", ""
    kept: [dynamic]string = make([dynamic]string, 0, len(args), allocator)
    for i := 0; i < len(args); i += 1 {
        value: string = args[i + 1] if i + 1 < len(args) else ""
        switch args[i] {
        case "--relay":
            address = value
            i += 1
        case "--room":
            room = value
            i += 1
        case:
            append(&kept, args[i])
        }
    }
    RelayDriverInstall(address, room)
    return kept[:]
}

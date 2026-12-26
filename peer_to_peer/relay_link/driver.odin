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
    address:   net.IP4_Address,
    port:      int,
    http_port: int,
}

@(private = "file")
driver: Driver

// A desktop program calls this once, before the first frame. `room` is what the menu's relay buttons use.
RelayDriverInstall :: proc(address: net.IP4_Address, port: int, http_port: int, room: string) {
    driver = {address = address, port = port, http_port = http_port}
    demo.RelayRoom = room
    demo.relay_driver = {open_host = driver_open_host, open_guest = driver_open_guest, update = driver_update, link = driver_link, hand_over = driver_hand_over, close = driver_close}
}

@(private = "file")
driver_open_host :: proc(room: string) -> ^p2p.Link {
    if driver.match.client != nil { driver_close() }
    if !RelayMatchHost(&driver.match, nil, driver.address, driver.port, driver.http_port, room) {
        RelayMatchClose(&driver.match)
        return nil
    }
    return driver.match.link
}

@(private = "file")
driver_open_guest :: proc(room: string) -> ^p2p.Link {
    if driver.match.client != nil { driver_close() }
    if !RelayMatchGuest(&driver.match, nil, driver.address, driver.port, driver.http_port, room) {
        RelayMatchClose(&driver.match)
        return nil
    }
    return driver.match.link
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

// The command line of a demo program: `--relay IP[:port[:http_port]] --room NAME` installs the driver (ports as `tool/relay` listens on by default, 7777 and 7778).
// Returns the other arguments (what the program reads as its own, e.g. a code to join).
RelayDriverFromArgs :: proc(args: []string, allocator := context.temp_allocator) -> (rest: []string) {
    address: net.IP4_Address
    port, http_port: int = 7777, 7778
    room: string
    found: bool
    kept: [dynamic]string = make([dynamic]string, 0, len(args), allocator)
    for i := 0; i < len(args); i += 1 {
        value: string = args[i + 1] if i + 1 < len(args) else ""
        switch args[i] {
        case "--relay":
            parts: []string = strings.split(value, ":", context.temp_allocator)
            parsed, ok := net.parse_ip4_address(parts[0])
            if ok {
                address, found = parsed, true
                if len(parts) > 1 { port = strconv.parse_int(parts[1]) or_else port }
                if len(parts) > 2 { http_port = strconv.parse_int(parts[2]) or_else http_port }
            }
            i += 1
        case "--room":
            room = value
            i += 1
        case:
            append(&kept, args[i])
        }
    }
    if found && room != "" { RelayDriverInstall(address, port, http_port, room) }
    return kept[:]
}

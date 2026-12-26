package demo_common

// The relay as a way to play: the menu offers it when a desktop program installed a driver (relay_link/driver.odin `RelayDriverInstall`). demo_common builds for the web too and
// the relay client is desktop only, so the game calls these procedures and knows nothing of sockets. A relay game is always the rollback mode: the host is a room's host, the
// guests join the room by name, and when the host goes (or leaves with `relay_leave`) a guest takes the room over without stopping the match.

import p2p ".."

RelayDriver :: struct {
    open_host:  proc(address: string, room: string) -> (link: ^p2p.Link, fault: string),     // makes the room and logs in as its host; nil: why not
    open_guest: proc(address: string, room: string) -> (link: ^p2p.Link, fault: string),     // `address`: IP[:port[:http_port]] of a `tool/relay`
    update:     proc(game: ^Rollback, now_ms: i64),     // every frame: the relay connection, the Link and the handoff of the match (`game` is nil until a match runs)
    link:       proc() -> ^p2p.Link,                    // the Link of now: a handoff gives the game a new one
    hand_over:  proc(player: int, now_ms: i64) -> bool, // a host that leaves on purpose names who hosts next
    close:      proc(),                                 // tells the others, closes the relay connection, frees the Links
}

relay_driver: RelayDriver
// What the menu's two text fields hold (the command line of the program fills them first)
RelayAddress: [64]u8
RelayAddressLength: int
RelayRoom: [relay_room_max]u8
RelayRoomLength: int
relay_address_focus, relay_room_focus: bool

relay_room_max :: 32

RELAY_LEAVE_MS :: 500           // a host that names a successor stays this long, so that the message goes out and the guest takes the room

relay_available :: proc() -> bool {
    return relay_driver.open_host != nil
}

// Puts text into the two fields (the program's command line)
relay_fields_set :: proc(address: string, room: string) {
    RelayAddressLength = copy(RelayAddress[:], address)
    RelayRoomLength = copy(RelayRoom[:], room)
}

// The two fields' texts; a room needs a name
@(private)
relay_fields :: proc() -> (address: string, room: string, ok: bool) {
    address, room = string(RelayAddress[:RelayAddressLength]), string(RelayRoom[:RelayRoomLength])
    if room == "" {
        say("type a room name first")
        return address, room, false
    }
    return address, room, true
}

// The host's button: a room of this name on the relay, everybody who joins it plays when the host presses Start
relay_host :: proc() {
    say("")
    address, room, ok := relay_fields()
    if !ok { return }
    link, fault := relay_driver.open_host(address, room)
    if link == nil {
        say(fault)
        return
    }
    game.link, game.relay, game.announced, game.hosting, game.rollback = link, true, true, true, true
    game.code_length = copy(game.code[:], room)
    game.screen = .PLAYING
}

relay_join :: proc() {
    say("")
    address, room, ok := relay_fields()
    if !ok { return }
    link, fault := relay_driver.open_guest(address, room)
    if link == nil {
        say(fault)
        return
    }
    game.link, game.relay, game.announced, game.hosting = link, true, true, false
    game.screen = .CONNECTING
}

// Leave a relay game. A host with a match and other players names the lowest of them to host on, and goes half a second later (`network` calls `leave` then).
relay_leave :: proc() {
    rb: ^Rollback = game.rb
    if game.relay && rb != nil && rb.is_host && game.leave_at_ms == 0 {
        for player in 0 ..< ROLLBACK_PLAYERS {
            if player == rb.me || rb.sync.active & u32(1 << uint(player)) == 0 { continue }
            if relay_driver.hand_over(player, p2p.LinkNow()) {
                game.leave_at_ms = p2p.LinkNow() + RELAY_LEAVE_MS
                return
            }
            break
        }
    }
    leave()
}

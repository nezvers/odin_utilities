#+build !js
package relay_link

// What a game does to play a rollback match through the relay and to survive the loss of its host: one `RelayMatch` per computer. `RelayMatchUpdate` every frame (before
// `rollback_update`) runs the relay client and the Link and, when the host is gone for good, the handoff:
//
//   - every guest sees `rollback_host_lost` and works out the same successor (`rollback_next_host`);
//   - the successor claims the room with the guests' secret and the generation it knows (`HttpClaim`), logs in as the host on a spare Link and calls `rollback_become_host`;
//   - the other guests ask the relay for the room's current secret every HANDOFF_POLL_MS (`HttpJoin`): a new secret means the room was handed over, so they move their relay
//     connection to a spare Link (`ClientAttach`) and call `rollback_follow`; the new host greets them through the relay as it did the first guests.
//
// A claim that is refused (409 someone else was faster or the generation moved on, 403 the room still has its host: the host is cut off but not gone) is tried again after
// HANDOFF_POLL_MS, as long as the host stays lost. The Links are big (4.4 MB each): both are allocated at the start, the spare one waits for the handoff.

import "core:net"
import p2p ".."
import demo "../demo_common"
import relay "../relay"

HANDOFF_POLL_MS :: 500
SUCCESSOR_MS    :: 4000     // a successor that has not taken the room after this long is passed over: the next player tries

RelayMatch :: struct {
    game:         ^demo.Rollback,
    address:      net.IP4_Address,
    port:         int,                            // the relay's TCP port
    http_port:    int,
    room:         [relay.NAME_MAX]u8,
    room_length:  int,
    host_secret:  relay.Secret,                   // the room's host secret while this computer hosts
    client_secret: relay.Secret,                  // the room's guest secret as far as this computer knows
    generation:   int,                            // the generation of the room as far as it knows
    client:       ^Client,
    link:         ^p2p.Link,
    spare_client: ^Client,
    spare_link:   ^p2p.Link,
    next_try_ms:  i64,
    lost_since_ms: i64,                           // when this computer first saw the host gone (0: not lost)
    http_blocked: bool,                           // test hook: the HTTP calls do not go out (a computer that cannot reach the relay's HTTP side)
    handover_ms:  i64,                            // host: when a named successor was told (the host stays on until it has taken the room)
    claimed:      bool,                           // this computer claimed the room and has `rollback_become_host` still to do
    handoffs:     int,                            // how often the host changed under this match
}

// A host: makes the room over HTTP and logs in. `game` is started by the caller once a guest is connected (`rollback_start_host`). false: no room (taken or no relay).
RelayMatchHost :: proc(match: ^RelayMatch, game: ^demo.Rollback, address: net.IP4_Address, port: int, http_port: int, room: string, config: p2p.LinkConfig = {}) -> bool {
    host_secret, status := HttpCreateRoom(address, http_port, room)
    if status != 200 { return false }
    guest_secret, joined := HttpJoin(address, http_port, room)
    if !joined { return false }
    open(match, game, address, port, http_port, room, guest_secret)
    match.host_secret = host_secret
    return ClientOpenHost(match.client, match.link, address, port, room, host_secret, config)
}

// A graceful leave: the host names `player` (1 and up) as the next host. The relay gives a one time token for it, every guest is told (`rollback_handover`) and `player` claims
// the room by it as soon as it has the message: the old host's relay connection ends then, so call this some frames before the program closes. false: not hosting, no relay.
RelayMatchHandOver :: proc(match: ^RelayMatch, player: int, now_ms: i64) -> bool {
    game: ^demo.Rollback = match.game
    if game == nil || !game.is_host { return false }
    token, ok := HttpAuthorize(match.address, match.http_port, string(match.room[:match.room_length]), match.host_secret, u32(player))
    if !ok { return false }
    token_copy: relay.Secret = token
    if !demo.rollback_handover(game, player, token_copy[:], now_ms) { return false }
    match.handover_ms = now_ms
    return true
}

// A guest of an existing room
RelayMatchGuest :: proc(match: ^RelayMatch, game: ^demo.Rollback, address: net.IP4_Address, port: int, http_port: int, room: string, config: p2p.LinkConfig = {}) -> bool {
    guest_secret, joined := HttpJoin(address, http_port, room)
    if !joined { return false }
    open(match, game, address, port, http_port, room, guest_secret)
    return ClientOpenGuest(match.client, match.link, address, port, room, guest_secret, config)
}

@(private)
open :: proc(match: ^RelayMatch, game: ^demo.Rollback, address: net.IP4_Address, port: int, http_port: int, room: string, guest_secret: relay.Secret) {
    match^ = {game = game, address = address, port = port, http_port = http_port, client_secret = guest_secret}
    match.room_length = copy(match.room[:], room)
    match.client, match.link = new(Client), new(p2p.Link)
    match.spare_client, match.spare_link = new(Client), new(p2p.Link)
}

RelayMatchClose :: proc(match: ^RelayMatch) {
    if match.client != nil { ClientClose(match.client) }
    if match.spare_client != nil { ClientClose(match.spare_client) }
    free(match.client); free(match.link); free(match.spare_client); free(match.spare_link)
    match^ = {}
}

// Every frame: the relay client and the Link, and the handoff when the host is lost
RelayMatchUpdate :: proc(match: ^RelayMatch, now_ms: i64) {
    ClientUpdate(match.client, match.link, now_ms)
    p2p.LinkUpdate(match.link, now_ms)
    game: ^demo.Rollback = match.game
    if game == nil || game.sync.tick == 0 { return }
    if match.claimed {
        // the room is ours; the old host leaves the match as soon as a checkpoint exists
        if demo.rollback_become_host(game, match.link) { match.claimed = false }
        return
    }
    // the named successor does not wait for the loss: its token takes the room from the host that is still there
    // (the other guests ask the relay for the new secret from then on: their connection is not cut when the room changes hands, only the old host's)
    handed: bool = game.successor > 0 && !game.is_host && !game.following
    if !demo.rollback_host_lost(game) && !handed {
        match.lost_since_ms = 0
        return
    }
    if match.lost_since_ms == 0 { match.lost_since_ms = now_ms }
    if now_ms < match.next_try_ms || match.http_blocked { return }
    match.next_try_ms = now_ms + HANDOFF_POLL_MS
    room: string = string(match.room[:match.room_length])
    // the first player in line has SUCCESSOR_MS, then the second, and so on; everybody counts from when it saw the loss, so the turns agree to within the detection delay.
    // A player whose turn has come may also find the room taken (409): it then follows like the others.
    turn: int = int((now_ms - match.lost_since_ms) / SUCCESSOR_MS)
    named: bool = game.successor > 0 && turn == 0           // the host said who is next: that player first, the others after SUCCESSOR_MS as before
    successor: int = game.successor - 1 if named else demo.rollback_nth_host(game, turn)
    if game.me >= 0 && successor == game.me {       // a watcher is never in line, it only follows
        secret: relay.Secret = match.client_secret
        if named { secret = relay.Secret(game.successor_token) }
        host_secret, client_secret, generation, status := HttpClaim(match.address, match.http_port, room, secret, u32(game.me), match.generation)
        if status != 200 {
            if status == 409 { follow(match, room) }      // somebody else was faster
            return                                        // else the host is still on the relay: asked again
        }
        match.client_secret, match.host_secret, match.generation = client_secret, host_secret, generation
        game.successor = 0
        ClientClose(match.client)
        match.client, match.spare_client = match.spare_client, match.client
        match.link, match.spare_link = match.spare_link, match.link
        if !ClientOpenHost(match.client, match.link, match.address, match.port, room, host_secret) { return }
        match.claimed, match.handoffs = true, match.handoffs + 1
        if demo.rollback_become_host(game, match.link) { match.claimed = false }
        return
    }
    follow(match, room)
}

// Has the room been handed over? Then move to the new Link and follow the new host.
@(private)
follow :: proc(match: ^RelayMatch, room: string) {
    game: ^demo.Rollback = match.game
    current, ok := HttpJoin(match.address, match.http_port, room)
    if !ok || current == match.client_secret { return }
    match.client_secret, match.generation = current, match.generation + 1
    ClientAttach(match.client, match.spare_link, current)
    match.link, match.spare_link = match.spare_link, match.link
    game.successor = 0
    demo.rollback_follow(game, match.link)
    match.handoffs += 1
}

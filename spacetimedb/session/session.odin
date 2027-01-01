#+build !js
package session

// How the players of a game get together, with no server of anybody's, for any game that has its module in a SpacetimeDB database: the host starts a SpacetimeDB server on its own machine with
// the game module published, makes a p2p invite code and hands it out; a guest pastes the code, gets a reply code to send back, and then talks to the host's server through a tunnel over the
// p2p Link (a local port that is the other computer's database). The game client does not know the difference: it connects to an endpoint. Nothing here is specific to a game: the module
// and the name of the database come with the options (the arena, odin_utilities/spacetimedb/arena, is one user; lobby.odin is the same in one object).
//
//     host:   HostStart(host, {name = "Ada"})  ->  HostInvite(host) is the code to give out  ->  HostAcceptReply(host, reply code of a guest)
//     guest:  GuestJoin(guest, invite code, "Bob") -> the reply code to send back  ->  GuestConnected(guest) -> GuestEndpoint(guest) is where the game connects
//     both:   HostUpdate(host) / GuestUpdate(guest) once a frame (and `SetIdle` for the blocking calls of the client, see below)
//
// The blocking calls of the client (an HTTP request, the websocket handshake) go through the tunnel too, so the thread that waits has to keep stepping the tunnel: `SetIdle(guest)` makes
// every wait of the client step it (spacetimedb.StreamIdle). A host process steps itself in its frame loop.

import "core:crypto"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strings"
import "core:time"
import "core:thread"
import st ".."
import p2p "../../peer_to_peer"
import "../tunnel"
import "core:testing"
import dirs "../../make_directories"

SERVER_PORT :: 3000
PING_INTERVAL_MS :: 500         // how often the other side is probed for the ping (about 30 bytes each)

HostOptions :: struct {
    root: string,               // the folder of the server (its data and keys)
    port: int,                  // of the server on this machine (0: SERVER_PORT; st.PORT_FREE: a free one)
    module_path: string,        // the built game module (a .wasm file): published into the database of the server
    server_folder: string,      // where `spacetimedb-cli` and `spacetimedb-standalone` are ("": where `tool/setup` put them), for a game that ships them
    database: string,           // the name of the database the module is published as: the game client connects to it
    name: string,               // the name of the host in the p2p session
    internet: bool,             // gather the public address with STUN so that a guest on another network can connect (needs the internet at the start)
    room: string,               // with `derp`: the name of the room ("" makes one): friends join by `HostRoom` (name and relay number), no long code. The name is the secret of the room.
    derp: bool,                 // also use a free DERP relay (Tailscale, no account): the invite names it, a guest connects through it with no reply code to send back, even behind strict NATs
    relays: string,             // with `derp`: relays of your own, names with commas between ("derp.example.com, other.example.org:8443"), used instead of the public ones; the fastest is taken
    relays_or_public: bool,     // none of `relays` answers: take a public one instead of going without a relay
    loopback: bool,             // both programs are on this computer (tests): the sockets bind 127.0.0.1 only, so Windows does not ask about the firewall; `internet` wins over it
    relay_only: bool,           // with `derp`: offer no address, everything goes through the relay (to measure what the fallback costs; needs `relay_only` on the guest too)
    break_clients: bool,        // publish a module whose change breaks older game clients over the database of the last session; without it the host fails to start
}

// Where a connection is, for a window that shows it (and for the loops of `HostStart` / `GuestJoin` that wait for it). The p2p side never blocks: `HostUpdate` / `GuestUpdate` move it on.
Stage :: enum u8 {
    IDLE,
    GATHERING,          // finding the addresses that a friend can reach (the network cards, the public one through STUN)
    RELAY,              // waiting for the free relay (DERP)
    FINDING,            // a guest with a room name: asking the relay who hosts it
    READY,              // a host: the invite code is made; a guest: joined, the reply code is made, waiting for the host to answer
    CONNECTED,          // a guest: the host answered (a host counts its friends: HostGuests)
    FAILED,
}

STAGE_GATHER_MS :: 5000
STAGE_RELAY_MS :: 8000
STAGE_FIND_MS :: 15000

// The stage times are for a quiet computer: a slower device (ODIN_SLOW, see spacetimedb.TimeScale) gets more
@(private)
stageMs :: proc(milliseconds: int) -> int {
    return stageMsFor(milliseconds, st.TimeScale)
}

@(private)
stageMsFor :: proc(milliseconds: int, scale: f64) -> int {
    return int(f64(milliseconds) * max(scale, 1))
}

Host :: struct {
    server: st.Server,
    link: ^p2p.Link,
    tunnel: ^tunnel.Tunnel,
    invite: [p2p.CODE_TEXT_MAX]u8,
    invite_length: int,
    error: string,
    stage: Stage,
    stage_started: time.Tick,
    options: HostOptions,
    port: int,
    relay_used: bool,
    room: [64]u8,               // "maple-otter-22": the name of the room and the number of the relay, what a friend types
    room_length: int,
    notice: [200]u8,            // the last thing the link wanted to say (a relay that failed, a friend who joined or left): shown by the window
    notice_length: int,
}

// Starts the server, publishes the module, opens the p2p side and makes the invite: `HostBegin` and then the waiting (a few hundred milliseconds with the internet). False with `host.error` set.
HostStart :: proc(host: ^Host, options: HostOptions) -> bool {
    if !HostBegin(host, options) { return false }
    for host.stage == .GATHERING || host.stage == .RELAY {
        HostUpdate(host)
        time.sleep(10 * time.Millisecond)
    }
    return host.stage == .READY
}

// The first part: the server (blocking, a second or two), the module, the link; then the stage is GATHERING and `HostUpdate` brings it to READY. False with `host.error` set.
HostBegin :: proc(host: ^Host, options: HostOptions) -> bool {
    host^ = {}
    host.options = options
    defer if host.error != "" { host.stage = .FAILED }
    module_path: string = options.module_path
    if options.database == "" {
        host.error = "no name for the database"
        return false
    }
    cli: string = st.ServerCliPath()
    if options.server_folder != "" { cli = fmt.tprintf("%s/%s", options.server_folder, st.SERVER_CLI_FILE) }
    own: [RELAY_MAX]string
    if _, listed := relayList(options.relays, &own); !listed {
        host.error = "the list of relays is not names with commas between (at most 8)"
        return false
    }
    if module_path == "" || !os.exists(module_path) || !os.exists(cli) {
        host.error = "the server or the module is not built: run `odin run spacetimedb/tool/setup`"
        return false
    }
    module, read_error := os.read_entire_file(module_path, context.allocator)
    if read_error != nil {
        host.error = "cannot read the module"
        return false
    }
    defer delete(module)
    port: int = options.port if options.port > 0 else SERVER_PORT
    if options.port == st.PORT_FREE { port = st.ServerFreePort() }
    log_file: string = fmt.tprintf("%s/server.log", options.root)
    dirs.DirsMake(options.root)
    if !st.ServerStart(&host.server, {cli = cli, root = options.root, port = port, log_file = log_file, wait = st.Scaled(60 * time.Second)}) {
        host.error = "the server does not start"
        if log, log_error := os.read_entire_file(log_file, context.temp_allocator); log_error == nil && len(log) > 0 {
            host.error = fmt.tprintf("the server does not start: %s", string(log[max(0, len(log) - 2500):]))
        }
        return false
    }
    response := make([]u8, 1 << 16)
    defer delete(response)
    // the identity that owns the database is kept in the folder of the server, so the next start can update the same database (the world of the last session is still there)
    token_file: string = fmt.tprintf("%s/owner.token", options.root)
    token: string
    if saved, saved_error := os.read_entire_file(token_file, context.temp_allocator); saved_error == nil && len(saved) > 20 {
        token = string(saved)
    } else {
        _, token_view, made := st.IdentityCreate(host.server.endpoint, response)
        if !made {
            host.error = "no identity"
            return false
        }
        token = strings.clone(string(token_view), context.temp_allocator)
        _ = os.write_entire_file(token_file, transmute([]u8)token)
    }
    // a server that answers its ping may still be starting its database (a start on an existing one replays it): a publish that fails to get through is tried again
    published: st.HttpResult
    for _ in 0 ..< 20 {
        published = st.DatabasePublish(host.server.endpoint, options.database, module, token, response, break_clients = options.break_clients)
        if published.ok && published.status < 500 { break }
        time.sleep(300 * time.Millisecond)
    }
    if !published.ok || published.status != 200 {
        host.error = fmt.tprintf("the module is not published: %s %d %s", published.error, published.status, string(published.body))
        return false
    }
    host.link = new(p2p.Link)
    host.tunnel = new(tunnel.Tunnel)
    if !p2p.LinkInit(host.link, {include_loopback = true, loopback_only = options.loopback && !options.internet, derp_only = options.relay_only}) {
        host.error = "no UDP socket"
        return false
    }
    p2p.LinkProbeSet(host.link, PING_INTERVAL_MS)
    if options.derp { host.relay_used = derpBegin(host.link, host) }
    gatherBegin(host.link, options.internet)
    host.port = port
    host.stage, host.stage_started = .GATHERING, time.tick_now()
    return true
}

// The invite is made once the addresses are known (and the relay is up, when one is used): the code then carries them
@(private)
hostFinish :: proc(host: ^Host) {
    p2p.LinkHost(host.link, host.options.name if host.options.name != "" else "host")
    text, encoded := p2p.InviteEncode(p2p.LinkMakeInvite(host.link), host.invite[:])
    if !encoded {
        host.error = "the invite does not fit"
        host.stage = .FAILED
        return
    }
    host.invite_length = len(text)
    tunnel.TunnelHostInit(host.tunnel, host.link, {address = net.IP4_Loopback, port = host.port})
    host.stage = .READY
}

HostElapsedMs :: proc(host: ^Host) -> int {
    return int(time.duration_milliseconds(time.tick_since(host.stage_started)))
}

// The number in a room name is the relay: a place in p2p.DERP_SERVERS, or above this one a place in the game's own `relays` (which both sides then need, in the same order)
ROOM_OWN_RELAY :: 100
RELAY_MAX :: p2p.DERP_RACE_MAX

// The names of a list with commas between, each a relay name; false when one is not a name or there are too many
@(private)
relayList :: proc(list: string, out: ^[RELAY_MAX]string) -> (count: int, ok: bool) {
    rest: string = list
    for part in strings.split_iterator(&rest, ",") {
        name: string = strings.trim_space(part)
        if name == "" { continue }
        if count >= RELAY_MAX || len(name) > p2p.DERP_HOST_MAX || !p2p.RelayNameOk(name) { return count, false }
        out[count] = name
        count += 1
    }
    return count, true
}

// The fastest relay, of the game's own when it names some, else of a few public ones, connected before the invite is made (the invite then carries it); the connection takes a moment, so the
// gathering waits for it. The host is also the key of a room at that relay (`DerpChannelKey` of the room name): a guest that knows the name and the relay number asks the relay who is there and
// gets the invite from the host, as in a private messaging program (channels).
@(private)
derpBegin :: proc(link: ^p2p.Link, host: ^Host) -> bool {
    own: [RELAY_MAX]string
    own_count, _ := relayList(host.options.relays, &own)
    server, number: int
    name: string
    if own_count > 0 {
        if at := p2p.DerpRaceHosts(own[:own_count], 6000); at >= 0 {
            name, server, number = own[at], p2p.DERP_CUSTOM, ROOM_OWN_RELAY + at + 1
        } else if !host.options.relays_or_public {
            host.notice_length = copy(host.notice[:], "none of the relays of the game answers: a friend has to send a reply code back")
            return false
        }
    }
    if server == 0 {
        candidates: [6]int = {4, 8, 1, 14, 22, 2}
        server = p2p.DerpRace(candidates[:], 6000)
        if server == 0 { return false }
        number = server
    }
    room: string = host.options.room if host.options.room != "" else randomRoom()
    private, _ := p2p.DerpChannelKey(room)
    link.config.derp_private, link.config.derp_private_set = private, true
    link.config.discoverable = true                 // a room is found by its name
    host.room_length = copy(host.room[:], fmt.tprintf("%s-%d", room, number))
    if server == p2p.DERP_CUSTOM {
        p2p.LinkDerpBeginHost(link, name, p2p.LinkNow())
    } else {
        p2p.LinkDerpBegin(link, server, p2p.LinkNow())
    }
    return true
}

ROOM_WORDS :: [?]string{"amber", "birch", "cedar", "dune", "ember", "fjord", "grove", "harbor", "iris", "juniper", "kelp", "lagoon", "maple", "nectar", "otter", "pebble"}

@(private)
randomRoom :: proc() -> string {
    words := ROOM_WORDS
    random: [2]u8
    crypto.rand_bytes(random[:])
    return fmt.tprintf("%s-%s", words[int(random[0]) % len(words)], words[int(random[1]) % len(words)])
}

// The room name and relay number to give to friends ("" when there is no relay)
HostRoom :: proc(host: ^Host) -> string {
    return string(host.room[:host.room_length])
}

// Looks up the public address (STUN) and starts the gathering; `LinkUpdate` finishes it
@(private)
gatherBegin :: proc(link: ^p2p.Link, internet: bool) {
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    count: int
    if internet { count = p2p.LinkResolveStun(servers[:]) }
    p2p.LinkGatherBegin(link, servers[:count], p2p.LinkNow())
}

// The code to hand out
HostInvite :: proc(host: ^Host) -> string {
    return string(host.invite[:host.invite_length])
}

// What a text is, looked at and not used: a person pastes it and the window says whether it is the right kind of code before anything is started.
CodeKind :: enum u8 {
    EMPTY,              // nothing (or only spaces)
    NOT_A_CODE,         // not an invite, not a reply, not a room name
    INVITE,             // the code of a host: a friend pastes it to join
    REPLY,              // the code of a guest that the host pastes (the host needs it when the invite names no relay)
    ROOM,               // a room name (maple-otter-22): the relay says who hosts it
}

// The kind of `text`, who made it (the name in the code, or the room name; temp memory) and whether a relay carries the answer (an invite without a relay needs a reply code sent back).
// Reading a code does not start or change anything.
CodeInspect :: proc(text: string) -> (kind: CodeKind, from: string, relay: bool) {
    trimmed: string = strings.trim_space(text)
    if trimmed == "" { return .EMPTY, "", false }
    if RoomLooksLike(trimmed) { return .ROOM, strings.clone(trimmed, context.temp_allocator), true }
    invite, decoded := p2p.InviteDecode(trimmed)
    if !decoded { return .NOT_A_CODE, "", false }
    name: string = strings.clone(p2p.InviteName(&invite), context.temp_allocator)
    switch invite.kind {
    case .INVITE: return .INVITE, name, invite.derp_server != 0
    case .REPLY: return .REPLY, name, false
    }
    return .NOT_A_CODE, "", false
}

// A room name is short (maple-otter-22: words and the number of the relay); an invite code is a few hundred letters in groups of five
RoomLooksLike :: proc(text: string) -> bool {
    if len(text) > 48 || strings.contains_rune(text, ' ') { return false }
    dash: int = strings.last_index_byte(text, '-')
    if dash <= 0 || dash + 1 >= len(text) { return false }
    for c in text[dash + 1:] { if c < '0' || c > '9' { return false } }
    return strings.count(text, "-") <= 3
}

// The reply code that a guest sent back: the guest is connected after a few updates
HostAcceptReply :: proc(host: ^Host, reply_text: string) -> bool {
    reply, decoded := p2p.InviteDecode(reply_text)
    if !decoded { return false }
    _, accepted := p2p.LinkAcceptReply(host.link, reply, p2p.LinkNow())
    return accepted
}

// Reading the events of the link, as a private messaging program does: a relay that failed or moved, a friend who came or went. The last one is kept as a notice for the window.
@(private)
linkEvents :: proc(link: ^p2p.Link, notice: []u8, notice_length: ^int, guest: bool) -> (peer_failed: bool, host_found: bool) {
    say :: proc(notice: []u8, notice_length: ^int, text: string) {
        notice_length^ = copy(notice, text)
    }
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok { break }
        switch event.kind {
        case .DERP_FAILED:
            say(notice, notice_length, fmt.tprintf("the relay cannot be used: %s. %s (it keeps trying)", link.derp.failure, p2p.DerpAdvice(link.derp.failure_kind)))
        case .DERP_SWITCHED:
            say(notice, notice_length, fmt.tprintf("the relay stayed down: moved to %s", p2p.LinkDerpHost(link)))
        case .DERP_LOST:
            say(notice, notice_length, "the relay connection was lost: reconnecting by itself")
        case .PEER_CONNECTED:
            if !guest { say(notice, notice_length, fmt.tprintf("%s joined", p2p.LinkPeerName(link, event.peer))) }
        case .PEER_LOST:
            say(notice, notice_length, "the other side left or went silent" if guest else fmt.tprintf("%s left", p2p.LinkPeerName(link, event.peer)))
        case .PEER_FAILED:
            say(notice, notice_length, "nobody answered: the code may be old, or a firewall blocks both ways (the free relay helps)")
            peer_failed = true
        case .DERP_HOST_FOUND:
            host_found = true
        case .GATHERED, .NAT_MEASURED, .RELAY_READY, .RELAY_FAILED, .DERP_READY, .BIG_RECEIVED, .BIG_SENT, .BIG_REFUSED:       // the session sends no large messages
        }
    }
    return
}

HostNotice :: proc(host: ^Host) -> string {
    return string(host.notice[:host.notice_length])
}

GuestNotice :: proc(guest: ^Guest) -> string {
    return string(guest.notice[:guest.notice_length])
}

HostGuests :: proc(host: ^Host) -> int {
    return p2p.LinkPeerCount(host.link)
}

// The friends whose connection is made (`HostGuests` also counts a reply that was accepted and has not connected yet)
HostConnectedGuests :: proc(host: ^Host) -> int {
    connected: int
    for i in 0 ..< p2p.MAX_PEERS {
        if p2p.LinkPeerPath(host.link, i) != .NONE { connected += 1 }
    }
    return connected
}

// Once a frame: the link, the tunnel, and the stage (GATHERING, RELAY, READY)
HostUpdate :: proc(host: ^Host) {
    now: i64 = p2p.LinkNow()
    p2p.LinkUpdate(host.link, now)
    tunnel.TunnelUpdate(host.tunnel, now)
    _, _ = linkEvents(host.link, host.notice[:], &host.notice_length, false)
    switch host.stage {
    case .GATHERING:
        if p2p.LinkGathered(host.link) || HostElapsedMs(host) > stageMs(STAGE_GATHER_MS) {
            if host.relay_used && host.link.derp.state == .CONNECTING {
                host.stage, host.stage_started = .RELAY, time.tick_now()
            } else {
                hostFinish(host)
            }
        }
    case .RELAY:
        if host.link.derp.state != .CONNECTING || HostElapsedMs(host) > stageMs(STAGE_RELAY_MS) { hostFinish(host) }
    case .IDLE, .FINDING, .READY, .CONNECTED, .FAILED:
    }
}

HostStop :: proc(host: ^Host) {
    if host.tunnel != nil {
        tunnel.TunnelClose(host.tunnel)
        free(host.tunnel)
    }
    if host.link != nil {
        p2p.LinkClose(host.link)
        free(host.link)
    }
    st.ServerStop(&host.server)
    host^ = {}
}

GuestOptions :: struct {
    no_derp: bool,              // ignore the relay that the invite names
    relays: string,             // the host's `relays`, for joining by a room name on one of them (an invite code names its relay itself)
    internet: bool,
    loopback: bool,             // the host is on this computer (as in HostOptions)
    relay_only: bool,           // do not offer our addresses either: the whole conversation goes through the relay
    name: string,
}

Guest :: struct {
    link: ^p2p.Link,
    tunnel: ^tunnel.Tunnel,
    reply: [p2p.CODE_TEXT_MAX]u8,
    reply_length: int,
    tunnel_started: bool,
    error: string,
    stage: Stage,
    stage_started: time.Tick,
    invite: p2p.Invite,
    options: GuestOptions,
    name: [32]u8,
    name_length: int,
    notice: [200]u8,
    notice_length: int,
    room_mode: bool,            // joining by a room name: the host is found through the relay
    room_public: p2p.BoxKey,
    relay_server: int,
}

// Takes the invite code of a host and waits until the reply code is made (`GuestBegin` and the waiting); `guest.reply` (GuestReply) is the code to send back
GuestJoin :: proc(guest: ^Guest, invite_text: string, options: GuestOptions) -> bool {
    if !GuestBegin(guest, invite_text, options) { return false }
    for guest.stage == .GATHERING || guest.stage == .RELAY {
        GuestUpdate(guest)
        time.sleep(10 * time.Millisecond)
    }
    return guest.stage == .READY || guest.stage == .CONNECTED
}

// Decodes the code and opens the link; the stage is GATHERING and `GuestUpdate` brings it to READY. False with `guest.error` set.
GuestBegin :: proc(guest: ^Guest, invite_text: string, options: GuestOptions) -> bool {
    guest^ = {}
    guest.options = options
    guest.name_length = copy(guest.name[:], options.name if options.name != "" else "guest")
    invite, decoded := p2p.InviteDecode(invite_text)
    if !decoded {
        guest.error, guest.stage = "that is not an invite code", .FAILED
        return false
    }
    guest.invite = invite
    guest.link = new(p2p.Link)
    guest.tunnel = new(tunnel.Tunnel)
    if !p2p.LinkInit(guest.link, {include_loopback = true, loopback_only = options.loopback && !options.internet, derp_only = options.relay_only}) {
        guest.error, guest.stage = "no UDP socket", .FAILED
        return false
    }
    p2p.LinkProbeSet(guest.link, PING_INTERVAL_MS)
    gatherBegin(guest.link, options.internet)
    // the invite names a relay: connect to it too, the reply then goes through it by itself
    if invite.derp_server != 0 && !options.no_derp { p2p.LinkDerpBeginInvite(guest.link, invite, p2p.LinkNow()) }
    guest.stage, guest.stage_started = .GATHERING, time.tick_now()
    return true
}

// Joins by the room that a host gave ("maple-otter-22": the name and the number of the relay): the relay says who hosts it and the host answers with its invite. Needs the internet; no code to paste.
GuestBeginRoom :: proc(guest: ^Guest, room: string, options: GuestOptions) -> bool {
    guest^ = {}
    guest.options = options
    guest.name_length = copy(guest.name[:], options.name if options.name != "" else "guest")
    dash: int = strings.last_index_byte(room, '-')
    server: int
    if dash > 0 && dash + 1 < len(room) {
        for c in room[dash + 1:] {
            if c < '0' || c > '9' { server = 0; break }
            server = server * 10 + int(c - '0')
        }
    }
    own: [RELAY_MAX]string
    own_count, listed := relayList(options.relays, &own)
    if !listed {
        guest.error, guest.stage = "the list of relays is not names with commas between (at most 8)", .FAILED
        return false
    }
    at: int = server - ROOM_OWN_RELAY - 1           // the place in `relays`, when the room is on one of them
    if at >= 0 && at >= own_count {
        guest.error, guest.stage = "that room is on a relay of the game's own: set the same relays as the host", .FAILED
        return false
    }
    if at < 0 && (server < 1 || server > len(p2p.DERP_SERVERS)) {
        guest.error, guest.stage = "that is not a room name (name-name-number) or an invite code", .FAILED
        return false
    }
    _, guest.room_public = p2p.DerpChannelKey(room[:dash])
    guest.room_mode, guest.relay_server = true, server if at < 0 else p2p.DERP_CUSTOM
    guest.link = new(p2p.Link)
    guest.tunnel = new(tunnel.Tunnel)
    if !p2p.LinkInit(guest.link, {include_loopback = true, loopback_only = options.loopback && !options.internet, derp_only = options.relay_only}) {
        guest.error, guest.stage = "no UDP socket", .FAILED
        return false
    }
    p2p.LinkProbeSet(guest.link, PING_INTERVAL_MS)
    gatherBegin(guest.link, options.internet)
    if at >= 0 {
        p2p.LinkDerpBeginHost(guest.link, own[at], p2p.LinkNow())
    } else {
        p2p.LinkDerpBegin(guest.link, server, p2p.LinkNow())
    }
    guest.options.relays = ""      // the caller's text: the link has its own copy of the name
    guest.stage, guest.stage_started = .GATHERING, time.tick_now()
    return true
}

GuestElapsedMs :: proc(guest: ^Guest) -> int {
    return int(time.duration_milliseconds(time.tick_since(guest.stage_started)))
}

@(private)
guestFinish :: proc(guest: ^Guest) {
    if !p2p.LinkJoin(guest.link, guest.invite, string(guest.name[:guest.name_length]), p2p.LinkNow()) {
        guest.error, guest.stage = "the invite cannot be used", .FAILED
        return
    }
    text, encoded := p2p.InviteEncode(p2p.LinkMakeInvite(guest.link), guest.reply[:])
    if !encoded {
        guest.error, guest.stage = "the reply does not fit", .FAILED
        return
    }
    guest.reply_length = len(text)
    guest.stage = .READY
}

GuestReply :: proc(guest: ^Guest) -> string {
    return string(guest.reply[:guest.reply_length])
}

// Once a frame (and while waiting for the connection): the link, the tunnel and the stage (GATHERING, RELAY, READY, CONNECTED)
GuestUpdate :: proc(guest: ^Guest) {
    now: i64 = p2p.LinkNow()
    p2p.LinkUpdate(guest.link, now)
    if guest.tunnel_started { tunnel.TunnelUpdate(guest.tunnel, now) }
    relay_wanted: bool = guest.invite.derp_server != 0 && !guest.options.no_derp
    peer_failed, host_found := linkEvents(guest.link, guest.notice[:], &guest.notice_length, true)
    if peer_failed && guest.stage == .READY {
        guest.error, guest.stage = GuestNotice(guest), .FAILED
    }
    switch guest.stage {
    case .GATHERING:
        if p2p.LinkGathered(guest.link) || GuestElapsedMs(guest) > stageMs(STAGE_GATHER_MS) {
            if guest.room_mode {
                guest.stage, guest.stage_started = .RELAY, time.tick_now()
            } else if relay_wanted && guest.link.derp.state == .CONNECTING {
                guest.stage, guest.stage_started = .RELAY, time.tick_now()
            } else {
                guestFinish(guest)
            }
        }
    case .RELAY:
        if guest.room_mode {
            if guest.link.derp.state == .READY {
                p2p.LinkDerpFind(guest.link, guest.room_public, now)
                guest.stage, guest.stage_started = .FINDING, time.tick_now()
            } else if guest.link.derp.state != .CONNECTING || GuestElapsedMs(guest) > stageMs(STAGE_RELAY_MS) {
                guest.error, guest.stage = "the relay of the room cannot be reached (offline, or TCP 443 is blocked)", .FAILED
            }
        } else if guest.link.derp.state != .CONNECTING || GuestElapsedMs(guest) > stageMs(STAGE_RELAY_MS) {
            guestFinish(guest)
        }
    case .FINDING:
        if host_found {
            guest.invite = guest.link.derp.found
            guestFinish(guest)
        } else if GuestElapsedMs(guest) > stageMs(STAGE_FIND_MS) {
            guest.error, guest.stage = "nobody hosts that room (is the name right? has the host started?)", .FAILED
        }
    case .READY:
        if p2p.LinkPeerCount(guest.link) == 1 { guest.stage = .CONNECTED }
    case .IDLE, .CONNECTED, .FAILED:
    }
}

GuestConnected :: proc(guest: ^Guest) -> bool {
    return p2p.LinkPeerCount(guest.link) == 1
}

// Opens the local port that is the host's database (when the p2p connection is up). The game connects to `GuestEndpoint`.
GuestStartTunnel :: proc(guest: ^Guest, port: int = 0) -> bool {
    if guest.tunnel_started { return true }
    if !GuestConnected(guest) || !tunnel.TunnelGuestInit(guest.tunnel, guest.link, 0, port) { return false }
    guest.tunnel_started = true
    return true
}

GuestEndpoint :: proc(guest: ^Guest) -> st.Endpoint {
    return {host = "127.0.0.1", port = guest.tunnel.port}
}

GuestStop :: proc(guest: ^Guest) {
    if guest.tunnel != nil {
        if guest.tunnel_started { tunnel.TunnelClose(guest.tunnel) }
        free(guest.tunnel)
    }
    if guest.link != nil {
        p2p.LinkUpdate(guest.link, p2p.LinkNow())      // the CLOSE frames of the tunnel go out before the goodbye of the link
        p2p.LinkClose(guest.link)
        free(guest.link)
    }
    guest^ = {}
}

@(private)
IdlePair :: struct {
    guest: ^Guest,
    host: ^Host,
}

// of the calling thread, as the hook itself is: a shared one had a thread step the guest of another (found as a crash of tests run side by side)
@(private, thread_local)
idle_pair: IdlePair

// Makes the blocking calls of the client (HTTP, the websocket handshake) step this guest while they wait: the tunnel is the way to the server, and this thread is the one that moves it
SetIdle :: proc(guest: ^Guest, host: ^Host = nil) {
    idle_pair = {guest, host}
    st.StreamIdle = proc(user: rawptr) {
        pair: ^IdlePair = cast(^IdlePair)user
        if pair.guest != nil { GuestUpdate(pair.guest) }
        if pair.host != nil { HostUpdate(pair.host) }       // one process that is both (a test): the host side is stepped too
    }
    st.StreamIdleUser = &idle_pair
}

ClearIdle :: proc() {
    st.StreamIdle = nil
    st.StreamIdleUser = nil
}

// ============================================================ tests

// The stages of a connection give a slower device more time
@(test)
test_the_stage_times_follow_the_time_scale :: proc(t: ^testing.T) {
    testing.expect_value(t, stageMsFor(STAGE_GATHER_MS, 1), 5000)
    testing.expect_value(t, stageMsFor(STAGE_RELAY_MS, 3), 24000)
    testing.expect_value(t, stageMsFor(STAGE_FIND_MS, 0.5), 15000)
    testing.expect_value(t, stageMs(STAGE_GATHER_MS), stageMsFor(STAGE_GATHER_MS, st.TimeScale))
}

@(test)
test_each_thread_steps_its_own_guest_while_it_waits :: proc(t: ^testing.T) {
    mine, other := new(Guest), new(Guest)      // on the heap: SetIdle keeps the pointer
    defer free(mine)
    defer free(other)
    SetIdle(mine)
    defer ClearIdle()
    worker := thread.create_and_start_with_data(other, proc(data: rawptr) {
        SetIdle(cast(^Guest)data)
        ClearIdle()
    })
    thread.join(worker)
    thread.destroy(worker)
    testing.expect(t, (cast(^IdlePair)st.StreamIdleUser).guest == mine, "another thread's SetIdle does not change what this thread steps")
}

@(test)
test_the_relays_of_a_game_are_names_with_commas_between :: proc(t: ^testing.T) {
    out: [RELAY_MAX]string
    count, ok := relayList(" derp.example.com, other.example.org:8443,, ", &out)
    testing.expect(t, ok)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, out[0], "derp.example.com")
    testing.expect_value(t, out[1], "other.example.org:8443")
    none, empty_ok := relayList("", &out)
    testing.expect(t, empty_ok && none == 0)
    _, url_ok := relayList("https://derp.example.com", &out)
    testing.expect(t, !url_ok, "an address is not a name")
    _, many_ok := relayList("a.b,a.b,a.b,a.b,a.b,a.b,a.b,a.b,a.b", &out)
    testing.expect(t, !many_ok, "more than RELAY_MAX")
}

@(test)
test_a_room_on_a_relay_of_the_game_needs_its_list :: proc(t: ^testing.T) {
    guest := new(Guest)
    defer free(guest)
    testing.expect(t, !GuestBeginRoom(guest, "maple-otter-102", {relays = "one.example.com"}), "the second relay of a list of one")
    testing.expect_value(t, guest.error, "that room is on a relay of the game's own: set the same relays as the host")
    testing.expect(t, !GuestBeginRoom(guest, "maple-otter-99", {}), "no such public relay")
    testing.expect(t, !GuestBeginRoom(guest, "maple-otter-101", {relays = "not a name"}))
}

// A host and a guest through `relays`: the first name does not exist, so the second is taken. SPACETIMEDB_LIVE=1 (needs the internet): a public relay stands in for one of the game's own, by name.
@(test)
test_a_host_and_a_guest_meet_on_a_relay_given_by_name :: proc(t: ^testing.T) {
    if os.get_env("SPACETIMEDB_LIVE", context.temp_allocator) != "1" {
        fmt.println("SKIPPED: a live relay test, set SPACETIMEDB_LIVE=1")
        return
    }
    module: string = st.FixturePath("basic-odin")
    if module == "" || !os.exists(st.ServerCliPath()) {
        fmt.println("SKIPPED: no SpacetimeDB server or module: odin run spacetimedb/tool/setup")
        return
    }
    root: string = "session_test_relay"
    st.ServerRemove(root)
    defer st.ServerRemove(root)
    relays: string = fmt.tprintf("relay.invalid, %s", p2p.DERP_SERVERS[3].host)
    relays = strings.clone(relays)                // HostUpdate and the waits free the temp memory of others
    defer delete(relays)
    host := new(Host)
    guest := new(Guest)
    defer free(host)
    defer free(guest)
    if !testing.expect(t, HostStart(host, {root = root, port = st.PORT_FREE, module_path = module, database = "basic", name = "Ada", derp = true, relays = relays}), host.error) { return }
    defer HostStop(host)
    testing.expect(t, host.relay_used)
    testing.expect(t, strings.has_suffix(HostRoom(host), "-102"), HostRoom(host))       // the second of the list
    invite, decoded := p2p.InviteDecode(HostInvite(host))
    testing.expect(t, decoded && invite.derp_server == p2p.DERP_CUSTOM)
    testing.expect_value(t, p2p.InviteDerpHost(&invite), p2p.DERP_SERVERS[3].host)      // a guest with the code needs no list

    if !testing.expect(t, GuestBeginRoom(guest, HostRoom(host), {name = "Bob", relays = relays}), guest.error) { return }
    defer GuestStop(guest)
    start: time.Tick = time.tick_now()
    for !GuestConnected(guest) && guest.stage != .FAILED && time.tick_since(start) < 40 * time.Second {
        HostUpdate(host)
        GuestUpdate(guest)
        time.sleep(5 * time.Millisecond)
    }
    testing.expectf(t, GuestConnected(guest), "connected by the room name: %v %s", guest.stage, guest.error)
}

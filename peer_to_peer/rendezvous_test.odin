#+build !js
package p2p

import "core:net"
import "core:testing"

// The flow of `LinkRendezvousUpdate` in the simulated internet: nobody pastes anything, the notes of a board are all that passes.
// Returns the milliseconds until every guest and the host see each other, or -1.
SimConnectBoard :: proc(sim: ^Sim, host: ^Link, guests: []^Link, now: ^i64, board: ^RendezvousBoard, limit_ms: i64 = 30000) -> i64 {
    servers: [2]net.Endpoint = {sim.stuns[0].endpoint, sim.stuns[1].endpoint}
    LinkGatherBegin(host, servers[:], now^)
    for guest in guests {
        LinkGatherBegin(guest, servers[:], now^)
    }
    for {
        done: bool = LinkGathered(host)
        for guest in guests {
            done &&= LinkGathered(guest)
        }
        if done {
            break
        }
        now^ += 10
        sim.now_ms = now^
        LinkUpdate(host, now^)
        for guest in guests {
            LinkUpdate(guest, now^)
        }
        if now^ > 20000 {
            return -1
        }
    }
    provider: Rendezvous = RendezvousBoardProvider(board)
    host_state: RendezvousState
    RendezvousBegin(&host_state, "room-one")
    LinkHost(host, "host")
    guest_states: [3]RendezvousState
    for i in 0 ..< len(guests) {
        RendezvousBegin(&guest_states[i], "room-one")
    }
    started: i64 = now^
    for now^ - started < limit_ms {
        now^ += 10
        sim.now_ms = now^
        LinkUpdate(host, now^)
        LinkRendezvousUpdate(host, provider, &host_state, "host", now^)
        connected: bool = LinkPeerCount(host) == len(guests)
        for guest, i in guests {
            LinkUpdate(guest, now^)
            LinkRendezvousUpdate(guest, provider, &guest_states[i], "guest", now^)
            connected &&= LinkPeerCount(guest) == 1
        }
        if connected {
            return now^ - started
        }
    }
    return -1
}

@(test)
RendezvousBoardTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    provider: Rendezvous = RendezvousBoardProvider(board)
    first: [3]byte = {1, 2, 3}
    second: [2]byte = {9, 9}
    testing.expect(t, provider.post(provider.user, "a", 0, first[:]))
    testing.expect(t, provider.post(provider.user, "a", 7, second[:]))
    testing.expect(t, provider.post(provider.user, "b", 0, second[:]))
    first[0] = 5
    testing.expect(t, provider.post(provider.user, "a", 0, first[:]))             // replaces, does not add

    out: [16]byte
    count: int
    for index in 0 ..< 8 {
        _, ok := provider.fetch(provider.user, "a", index, out[:])
        if ok {
            count += 1
        }
    }
    testing.expect_value(t, count, 2)
    length, ok := provider.fetch(provider.user, "b", 0, out[:])
    testing.expect(t, ok && length == 2)
    _, found := provider.fetch(provider.user, "c", 0, out[:])
    testing.expect(t, !found)

    // a full board refuses instead of overwriting somebody else's note
    for key in 100 ..< 100 + BOARD_NOTES {
        provider.post(provider.user, "a", u32(key), first[:])
    }
    testing.expect(t, !provider.post(provider.user, "z", 1, first[:]))
}

// Every pair of NAT kinds that the pasted codes can connect connects through the board too: it carries the same invites.
@(test)
RendezvousNatMatrixTest :: proc(t: ^testing.T) {
    for a in SimKind {
        for b in SimKind {
            if !SimExpected(a, b) {
                continue
            }
            sim: ^Sim = new(Sim)
            SimInit(sim)
            host_a: ^SimHost = SimAddHost(sim, -1 if a == .PUBLIC else SimAddNat(sim, SimConfigOf(a)))
            host_b: ^SimHost = SimAddHost(sim, -1 if b == .PUBLIC else SimAddNat(sim, SimConfigOf(b)))
            link_a: ^Link = SimLink(host_a)
            link_b: ^Link = SimLink(host_b)
            board: ^RendezvousBoard = new(RendezvousBoard)
            now: i64
            guests: [1]^Link = {link_b}
            milliseconds: i64 = SimConnectBoard(sim, link_a, guests[:], &now, board)
            testing.expectf(t, milliseconds >= 0, "%v with %v: not connected through the board", a, b)
            free(board)
            free(link_a)
            free(link_b)
            free(sim)
        }
    }
}

// Three guests find one host in the same room, and a guest of another room finds nothing.
@(test)
RendezvousManyGuestsTest :: proc(t: ^testing.T) {
    sim: ^Sim = new(Sim)
    defer free(sim)
    SimInit(sim)
    host: ^Link = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.PORT_RESTRICTED))))
    guests: [3]^Link
    for i in 0 ..< len(guests) {
        guests[i] = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.ADDRESS_RESTRICTED)) if i == 0 else -1))
    }
    stranger: ^Link = SimLink(SimAddHost(sim, -1))
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer {
        free(host)
        for guest in guests {
            free(guest)
        }
        free(stranger)
        free(board)
    }
    now: i64
    milliseconds: i64 = SimConnectBoard(sim, host, guests[:], &now, board)
    testing.expect(t, milliseconds >= 0)

    // the stranger asks for another room: it never gets a role
    servers: [2]net.Endpoint = {sim.stuns[0].endpoint, sim.stuns[1].endpoint}
    LinkGatherBegin(stranger, servers[:], now)
    for !LinkGathered(stranger) && now < 60000 {
        now += 10
        sim.now_ms = now
        LinkUpdate(stranger, now)
    }
    state: RendezvousState
    RendezvousBegin(&state, "room-two")
    for _ in 0 ..< 300 {
        now += 10
        LinkUpdate(stranger, now)
        LinkRendezvousUpdate(stranger, RendezvousBoardProvider(board), &state, "stranger", now)
    }
    testing.expect(t, stranger.role == .NONE)
}

// Invites that were in the room at the first poll are old (a host that stopped); one that appears later is a second host.
@(test)
RendezvousRivalTest :: proc(t: ^testing.T) {
    state: RendezvousState
    RendezvousBegin(&state, "room")
    rendezvousRival(&state, 11)
    testing.expect_value(t, state.rival, 0)
    state.polled = true
    rendezvousRival(&state, 11)
    testing.expect_value(t, state.rival, 0)
    rendezvousRival(&state, 22)
    testing.expect_value(t, state.rival, 22)

    a, b: ^Link = new(Link), new(Link)          // a Link is big
    defer free(a)
    defer free(b)
    a.id, b.id = 0x8000_0005, 5
    testing.expect(t, RendezvousHostKey(a) != RendezvousReplyKey(a) && RendezvousHostKey(b) != RendezvousReplyKey(b))
    testing.expect(t, RendezvousReplyKey(a) != 0)
}

// With a provider that says which notes are renewed, a host counts a second host that is live at once, however old its note is, and ignores one that is not.
@(test)
RendezvousLiveRivalTest :: proc(t: ^testing.T) {
    Fake :: struct {
        live: bool,
        note: [CODE_BINARY_MAX]byte,
        length: int,
    }
    fake: Fake
    link: ^Link = new(Link)
    defer free(link)
    link.id = 100
    link.role = .HOST
    link.gather = .DONE
    rival: ^Link = new(Link)                       // the other host: its own invite is the note
    defer free(rival)
    rival.id = 7
    rival.role = .HOST
    LinkAddCandidate(rival, {address = net.IP4_Address{203, 0, 113, 7}, port = 4000})      // a code without an address is not valid
    fake.length = InviteToBinary(LinkMakeInvite(rival), fake.note[:])
    testing.expect(t, fake.length > 0)
    provider: Rendezvous = {
        user = &fake,
        post = proc(user: rawptr, room: string, key: u32, data: []byte) -> bool { return true },
        fetch = proc(user: rawptr, room: string, index: int, out: []byte) -> (int, bool) {
            fake: ^Fake = cast(^Fake)user
            if index != 0 {
                return 0, false
            }
            copy(out, fake.note[:fake.length])
            return fake.length, true
        },
        live = proc(user: rawptr, room: string, index: int) -> bool { return (cast(^Fake)user).live },
    }
    state: RendezvousState
    RendezvousBegin(&state, "room")
    LinkRendezvousUpdate(link, provider, &state, "me", 1000)
    testing.expect_value(t, state.rival, 0)        // found at the first poll, never renewed: a host that left
    _, decoded := InviteFromBinary(fake.note[:fake.length])
    testing.expect(t, decoded, "the other host's invite decodes")
    testing.expect(t, LinkGathered(link), "gathered")
    fake.live = true
    LinkRendezvousUpdate(link, provider, &state, "me", 2000)
    testing.expect_value(t, state.rival, 7)        // renewed since: running
}

// A guest does not join an invite nobody renews (the leftover of a host that stopped, or of its own earlier run) while it can wait for a renewed one, but
// does when none shows up.
@(test)
RendezvousGuestPrefersRenewedInviteTest :: proc(t: ^testing.T) {
    Fake :: struct {
        live: bool,
        note: [CODE_BINARY_MAX]byte,
        length: int,
    }
    fake: Fake
    host: ^Link = new(Link)
    guest: ^Link = new(Link)
    defer free(host)
    defer free(guest)
    host.id = 7
    host.role = .HOST
    LinkAddCandidate(host, {address = net.IP4_Address{203, 0, 113, 7}, port = 4000})
    fake.length = InviteToBinary(LinkMakeInvite(host), fake.note[:])
    guest.id = 100
    guest.gather, guest.open = .DONE, true
    provider: Rendezvous = {
        user = &fake,
        post = proc(user: rawptr, room: string, key: u32, data: []byte) -> bool { return true },
        fetch = proc(user: rawptr, room: string, index: int, out: []byte) -> (int, bool) {
            fake: ^Fake = cast(^Fake)user
            if index != 0 {
                return 0, false
            }
            copy(out, fake.note[:fake.length])
            return fake.length, true
        },
        live = proc(user: rawptr, room: string, index: int) -> bool { return (cast(^Fake)user).live },
    }
    state: RendezvousState
    RendezvousBegin(&state, "room")
    LinkRendezvousUpdate(guest, provider, &state, "guest", 1000)
    testing.expect_value(t, guest.role, LinkRole.NONE)
    LinkRendezvousUpdate(guest, provider, &state, "guest", 2000)
    testing.expect_value(t, guest.role, LinkRole.NONE)
    fake.live = true
    LinkRendezvousUpdate(guest, provider, &state, "guest", 3000)
    testing.expect_value(t, guest.role, LinkRole.GUEST)

    // nobody renews it for the whole wait: it is taken then
    fake.live = false
    other: ^Link = new(Link)
    defer free(other)
    other.id = 101
    other.gather, other.open = .DONE, true
    state = {}
    RendezvousBegin(&state, "room")
    LinkRendezvousUpdate(other, provider, &state, "other", 10_000)
    testing.expect_value(t, other.role, LinkRole.NONE)
    LinkRendezvousUpdate(other, provider, &state, "other", 10_000 + RENDEZVOUS_LIVE_WAIT_MS)
    testing.expect_value(t, other.role, LinkRole.GUEST)
}

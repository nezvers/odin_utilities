#+build !js
package freenet

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:testing"
import "core:time"

import p2p "../peer_to_peer"
import st "../spacetimedb"

@(private = "file")
livePorts :: proc() -> (ports: [2]int, ok: bool) {
    text: string = os.get_env("FREENET_PORTS", context.temp_allocator)
    if len(text) == 0 {
        fmt.println("SKIPPED: a live test, set FREENET_PORTS=<port of node A>,<port of node B>")
        return
    }
    count: int
    rest: string = text
    for count < 2 && len(rest) > 0 {
        end: int = 0
        for end < len(rest) && rest[end] != ',' {
            end += 1
        }
        ports[count], _ = strconv.parse_int(rest[:end])
        count += 1
        rest = rest[min(end + 1, len(rest)):]
    }
    return ports, count == 2
}

// A live test of two members of one room, each at its own node: FREENET_PORTS=7511,7512 (the WebSocket ports of two nodes that are
// connected to each other, see AGENTS.md). Without them the test says so and returns.
@(test)
RoomNotesCrossBetweenNodesTest :: proc(t: ^testing.T) {
    ports, ports_ok := livePorts()
    if !ports_ok {
        return
    }

    a: ^Room = new(Room)
    b: ^Room = new(Room)
    defer free(a)
    defer free(b)
    name: string = fmt.tprintf("test room %v", time.now()._nsec)
    testing.expect(t, RoomOpen(a, name, st.Endpoint{host = "127.0.0.1", port = ports[0]}))
    testing.expect(t, RoomOpen(b, name, st.Endpoint{host = "127.0.0.1", port = ports[1]}))
    defer RoomClose(a)
    defer RoomClose(b)

    started: time.Time = time.now()
    for !(RoomReady(a) && RoomReady(b)) && time.since(started) < 20 * time.Second {
        RoomUpdate(a)
        RoomUpdate(b)
        time.sleep(10 * time.Millisecond)
    }
    testing.expectf(t, RoomReady(a) && RoomReady(b), "not subscribed: a %q b %q", a.error, b.error)

    // a note of A reaches B, a note of B reaches A, and a newer one of the same key replaces the older
    first: [3]u8 = {1, 2, 3}
    testing.expect(t, RoomPost(a, 0, first[:]))
    answer: [2]u8 = {9, 9}
    testing.expect(t, RoomPost(b, 77, answer[:]))
    seen_a, seen_b: bool
    buffer: [ROOM_NOTE_MAX]u8
    sent: time.Time = time.now()
    for !(seen_a && seen_b) && time.since(sent) < 15 * time.Second {
        RoomUpdate(a)
        RoomUpdate(b)
        for index in 0 ..< 4 {
            if length, ok := roomProviderFetch(b, "", index, buffer[:]); ok && length == 3 && buffer[0] == 1 {
                seen_b = true
            }
            if length, ok := roomProviderFetch(a, "", index, buffer[:]); ok && length == 2 && buffer[0] == 9 {
                seen_a = true
            }
        }
        time.sleep(10 * time.Millisecond)
    }
    testing.expectf(t, seen_b, "the note of A never reached B (%q)", b.error)
    testing.expectf(t, seen_a, "the note of B never reached A (%q)", a.error)
    fmt.printfln("notes crossed in %v", time.since(sent))
}

// The whole thing: two real UDP links (on this computer) that know only a room name find each other through two Freenet nodes, no code
// is passed by hand, and then talk.
@(test)
RoomConnectsTwoLinksTest :: proc(t: ^testing.T) {
    ports, ports_ok := livePorts()
    if !ports_ok {
        return
    }
    host: ^p2p.Link = new(p2p.Link)
    guest: ^p2p.Link = new(p2p.Link)
    room_host: ^Room = new(Room)
    room_guest: ^Room = new(Room)
    defer free(host)
    defer free(guest)
    defer free(room_host)
    defer free(room_guest)
    testing.expect(t, p2p.LinkInit(host, {include_loopback = true}))
    testing.expect(t, p2p.LinkInit(guest, {include_loopback = true}))
    defer p2p.LinkClose(host)
    defer p2p.LinkClose(guest)
    name: string = fmt.tprintf("link room %v", time.now()._nsec)
    testing.expect(t, RoomOpen(room_host, name, st.Endpoint{host = "127.0.0.1", port = ports[0]}))
    testing.expect(t, RoomOpen(room_guest, name, st.Endpoint{host = "127.0.0.1", port = ports[1]}))
    defer RoomClose(room_host)
    defer RoomClose(room_guest)

    now: i64 = p2p.LinkNow()
    p2p.LinkGatherBegin(host, nil, now)
    p2p.LinkGatherBegin(guest, nil, now)
    p2p.LinkHost(host, "Host")
    host_state, guest_state: p2p.RendezvousState
    p2p.RendezvousBegin(&host_state, name)
    p2p.RendezvousBegin(&guest_state, name)
    started: time.Time = time.now()
    for time.since(started) < 30 * time.Second {
        now = p2p.LinkNow()
        p2p.LinkUpdate(host, now)
        p2p.LinkUpdate(guest, now)
        RoomUpdate(room_host)
        RoomUpdate(room_guest)
        p2p.LinkRendezvousUpdate(host, RoomProvider(room_host), &host_state, "Host", now)
        p2p.LinkRendezvousUpdate(guest, RoomProvider(room_guest), &guest_state, "Guest", now)
        if p2p.LinkPeerCount(host) == 1 && p2p.LinkPeerCount(guest) == 1 {
            break
        }
        time.sleep(5 * time.Millisecond)
    }
    testing.expectf(t, p2p.LinkPeerCount(host) == 1 && p2p.LinkPeerCount(guest) == 1, "not connected: %q %q", room_host.error, room_guest.error)
    fmt.printfln("two links met through Freenet in %v", time.since(started))
    testing.expect_value(t, p2p.LinkPeerName(host, 0), "Guest")
    testing.expect_value(t, p2p.LinkPeerName(guest, 0), "Host")
}

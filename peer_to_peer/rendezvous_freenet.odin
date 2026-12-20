#+build !js
package p2p

// The meeting place on the public Freenet network, with no node program on the computer: the light node of `freenet/light` talks to a public
// gateway itself (a UDP session, polling every few seconds), so two programs that know only a room name find each other and then connect directly.
//
//     light := new(light.Light)                                  // about 600 kB: on the heap
//     if light.LightOpen(light, "a long secret room name") {
//         // every frame:
//         light.LightUpdate(light, now_ms)
//         LinkRendezvousUpdate(link, RendezvousFreenet(light), &state, "my name", now_ms)
//     }
//
// Latency is seconds (a poll every `poll_ms`, a gateway that routes), which is fine for finding each other and useless for game traffic: that stays on
// the direct link or the relay. The notes are the ones of the room contract (`freenet/notes.odin`), stamped by the writer's wall clock.

import "core:crypto/sha2"
import "core:net"
import "core:testing"

import light "../freenet/light"

RendezvousFreenet :: proc(node: ^light.Light) -> Rendezvous {
    return {user = node, post = rendezvousFreenetPost, fetch = rendezvousFreenetFetch, live = rendezvousFreenetLive}
}

@(private = "file")
rendezvousFreenetPost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    return light.LightPost(cast(^light.Light)user, key, data)
}

@(private = "file")
rendezvousFreenetLive :: proc(user: rawptr, room: string, index: int) -> bool {
    return light.LightLive(cast(^light.Light)user, index)
}

@(private = "file")
rendezvousFreenetFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    return light.LightFetch(cast(^light.Light)user, index, out)
}

// ---------------------------------------------------------------------------------------------------------------- the mailbox room

// The mailbox (mailbox.odin) has a room of its own on Freenet: the 32 notes of the invite room are for the invites and replies, the notes of the
// rings of every direction would crowd them out. The name is derived from the invite room (sha256 of "<room>:mailbox", hex), so nobody has to configure it, and the
// room is a room like the first (same contract, other parameters: the same put if missing flow). A second light node (its own gateway session, about
// 600 kB) is opened only when a mailbox path is needed: a peer that is still being punched after FREENET_MAILBOX_OPEN_MS (a direct path opens in a
// second or two, so a pair that connects directly never opens it), or one that is reached through the mailbox, or `LinkConfig.mailbox_only`. One session
// could carry several rooms, but the node's state machine (stages, cache, streams) is per room: a second node is the smaller change.
FREENET_MAILBOX_OPEN_MS :: 4000
FREENET_MAILBOX_POLL_MS :: 600              // the room is read this often while datagrams go through it

FreenetMailbox :: struct {
    node: ^light.Light,                     // nil until a mailbox path is needed
    room: [64]byte,
    options: light.LightOptions,            // gateways and the poll of an idle room; the gateways must outlive this
}

// The room name of the mailbox of the invite room `room`: 64 hex characters.
FreenetMailboxRoomName :: proc(room: string, out: ^[64]byte) {
    hasher: sha2.Context_256
    sha2.init_256(&hasher)
    sha2.update(&hasher, transmute([]byte)room)
    suffix: string = ":mailbox"
    sha2.update(&hasher, transmute([]byte)suffix)
    digest: [32]byte
    sha2.final(&hasher, digest[:])
    HEX := "0123456789abcdef"
    for value, i in digest {
        out[i * 2] = HEX[value >> 4]
        out[i * 2 + 1] = HEX[value & 15]
    }
}

// Starts the mailbox of `link` over its own room (nothing is opened yet). `state` and `mailbox` must not move.
FreenetMailboxBegin :: proc(state: ^FreenetMailbox, mailbox: ^Mailbox, link: ^Link, room: string, options: light.LightOptions) {
    state^ = {}
    state.options = options
    FreenetMailboxRoomName(room, &state.room)
    provider: Rendezvous = {user = state, post = freenetMailboxPost, fetch = freenetMailboxFetch}
    MailboxBegin(mailbox, provider, string(state.room[:]), link)
}

// Every frame, after LinkUpdate: opens the room when it is needed, runs its node and the mailbox.
FreenetMailboxUpdate :: proc(state: ^FreenetMailbox, mailbox: ^Mailbox, link: ^Link, now_ms: i64) {
    if state.node == nil && freenetMailboxNeeded(link, now_ms) {
        node: ^light.Light = new(light.Light)
        if !light.LightOpen(node, string(state.room[:]), state.options) {
            free(node)
            return
        }
        state.node = node
    }
    if state.node != nil {
        light.LightUpdate(state.node, now_ms)
        fast: bool = MailboxActive(mailbox, now_ms)
        light.LightSetPollMs(state.node, FREENET_MAILBOX_POLL_MS if fast && state.options.poll_ms == 0 else state.options.poll_ms)
    }
    MailboxUpdate(mailbox, link, now_ms)
}

FreenetMailboxClose :: proc(state: ^FreenetMailbox) {
    if state.node != nil {
        light.LightClose(state.node)
        free(state.node)
        state.node = nil
    }
}

@(private = "file")
freenetMailboxNeeded :: proc(link: ^Link, now_ms: i64) -> bool {
    if link.config.mailbox_only {
        return true
    }
    for i in 0 ..< MAX_PEERS {
        peer: ^Peer = &link.peers[i]
        if peer.state == .PUNCHING && now_ms - peer.punch_start_ms >= FREENET_MAILBOX_OPEN_MS {
            return true
        }
        if peer.state == .CONNECTED && peer.via_relay && IsMailboxEndpoint(peer.endpoint) {
            return true
        }
    }
    return false
}

@(private = "file")
freenetMailboxPost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    state: ^FreenetMailbox = cast(^FreenetMailbox)user
    return state.node != nil && light.LightPost(state.node, key, data)
}

@(private = "file")
freenetMailboxFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    state: ^FreenetMailbox = cast(^FreenetMailbox)user
    if state.node == nil {
        return
    }
    return light.LightFetch(state.node, index, out)
}

@(test)
FreenetMailboxNeededTest :: proc(t: ^testing.T) {
    link: ^Link = new(Link)
    defer free(link)
    LinkClear(link)
    testing.expect(t, !freenetMailboxNeeded(link, 100000))             // nobody to reach
    link.peers[0].state = .PUNCHING
    link.peers[0].punch_start_ms = 1000
    testing.expect(t, !freenetMailboxNeeded(link, 1000 + FREENET_MAILBOX_OPEN_MS - 1))      // a direct path opens in a second or two
    testing.expect(t, freenetMailboxNeeded(link, 1000 + FREENET_MAILBOX_OPEN_MS))
    link.peers[0].state = .CONNECTED
    link.peers[0].endpoint = {address = net.IP4_Address{203, 0, 113, 5}, port = 4000}
    testing.expect(t, !freenetMailboxNeeded(link, 100000))             // connected directly: the second room is never opened
    link.peers[0].via_relay = true
    link.peers[0].endpoint = MailboxEndpoint(77)
    testing.expect(t, freenetMailboxNeeded(link, 100000))
    link.peers[0].state = .EMPTY
    link.config.mailbox_only = true
    testing.expect(t, freenetMailboxNeeded(link, 0))
}

@(test)
FreenetMailboxRoomNameTest :: proc(t: ^testing.T) {
    a, b, c: [64]byte
    FreenetMailboxRoomName("room one", &a)
    FreenetMailboxRoomName("room one", &b)
    FreenetMailboxRoomName("room two", &c)
    testing.expect_value(t, a, b)
    testing.expect(t, a != c)
    testing.expect(t, string(a[:]) != "room one")
}

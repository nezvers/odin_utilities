// Two programs that know only a room name find each other through the public Freenet network (no node program, no code to paste), then
// connect directly and trade a few messages. A way to try `p2p.RendezvousFreenet` between two computers or two networks.
//
//   odin run peer_to_peer/tool/meet -- ROOM host [--seconds N]     one side leaves its invite in the room
//   odin run peer_to_peer/tool/meet -- ROOM guest [--seconds N]    the other side finds it
//   odin run peer_to_peer/tool/meet -- pair host [--seconds N]         makes a short code ("4711-acorn-nest"), prints it, waits for the other side
//   odin run peer_to_peer/tool/meet -- pair guest CODE [--seconds N]   the other side types the code (capitals and spaces do not matter)
//   (pair: the code is a password, not a room name: both sides run a key exchange in the public room `pair:<number>`, which makes the
//    secret room name for the rest; a wrong code fails once and says so, see PAIRING.md)
//   --soak: keep talking for the whole time (a message every 2 s each way) and print a line a minute: sent, received, path, errors
//   --mailbox-only on both sides: no address but the Freenet mailbox goes in the invites (the slow last-resort path, for a live test)
//
// The room name is the secret of the room (the invite note is only readable by those who know it): use a long random one. Updates through the
// network take seconds (a poll every 3 s), so finding each other takes a few of them. Exit 0 when a message of the other side arrived.
package main

import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:time"

import p2p "../.."
import light "../../../freenet/light"

main :: proc() {
    pairing: bool = len(os.args) >= 2 && os.args[1] == "pair"
    if pairing {
        // meet pair host | meet pair guest CODE: the room is made from the code, then the rest is as for a named room
        if len(os.args) < 3 || (os.args[2] != "host" && os.args[2] != "guest") || os.args[2] == "guest" && len(os.args) < 4 {
            fmt.eprintln("usage: meet pair host [--seconds N]   |   meet pair guest CODE [--seconds N]")
            os.exit(2)
        }
    } else if len(os.args) < 3 || (os.args[2] != "host" && os.args[2] != "guest") {
        fmt.eprintln("usage: meet ROOM host|guest [--seconds N]")
        os.exit(2)
    }
    room: string = os.args[1]
    is_host: bool = os.args[2] == "host"
    if pairing {
        room = PairStage(is_host, os.args[3] if !is_host else "")
    }
    first_option: int = 3 if !pairing || is_host else 4
    seconds: int = 120
    mailbox_only, soak: bool
    for i := first_option; i < len(os.args); i += 1 {
        if os.args[i] == "--seconds" && i + 1 < len(os.args) {
            seconds, _ = strconv.parse_int(os.args[i + 1])
        }
        mailbox_only ||= os.args[i] == "--mailbox-only"
        soak ||= os.args[i] == "--soak"
    }
    name: string = "host" if is_host else "guest"

    link: ^p2p.Link = new(p2p.Link)
    if !p2p.LinkInit(link, {mailbox_only = mailbox_only}) {
        fmt.eprintln("cannot open the UDP socket")
        os.exit(1)
    }
    servers: [p2p.STUN_MAX_SERVERS]net.Endpoint
    server_count: int = p2p.LinkResolveStun(servers[:])
    p2p.LinkGatherBegin(link, servers[:server_count], p2p.LinkNow())
    for !p2p.LinkGathered(link) {
        p2p.LinkUpdate(link, p2p.LinkNow())
        time.sleep(10 * time.Millisecond)
    }
    node: ^light.Light = new(light.Light)
    gateways: []light.Gateway = p2p.FreenetGatewaysCurrent()      // freenet.org's list today, nil: the built in one
    if !light.LightOpen(node, room, {gateways = gateways}) {
        fmt.eprintln("freenet:", node.error)
        os.exit(1)
    }
    provider: p2p.Rendezvous = p2p.RendezvousFreenet(node)
    mailbox: ^p2p.Mailbox = new(p2p.Mailbox)
    mailbox_room: p2p.FreenetMailbox
    p2p.FreenetMailboxBegin(&mailbox_room, mailbox, link, room, {gateways = gateways})
    state: p2p.RendezvousState
    p2p.RendezvousBegin(&state, room)
    if is_host {
        p2p.LinkHost(link, name)
    }
    fmt.printfln("%s: looking for the other side through Freenet (room name is the secret)", name)

    started: i64 = p2p.LinkNow()
    last_send, last_report: i64
    last_error: string
    sent, received, notes_seen: int
    reported_connected: bool
    buffer: [p2p.MAX_PAYLOAD]byte
    for p2p.LinkNow() - started < i64(seconds) * 1000 {
        now: i64 = p2p.LinkNow()
        light.LightUpdate(node, now)
        p2p.LinkUpdate(link, now)
        p2p.LinkRendezvousUpdate(link, provider, &state, name, now)
        p2p.FreenetMailboxUpdate(&mailbox_room, mailbox, link, now)
        visible: int
        for {
            _, found := light.LightFetch(node, visible, buffer[:])
            if !found { break }
            visible += 1
        }
        if visible != notes_seen {
            notes_seen = visible
            fmt.printfln("t %d s: %d note(s) in the room", (now - started) / 1000, visible)
        }
        if node.error != "" && node.error != last_error {
            last_error = node.error
            fmt.printfln("freenet: %s", node.error)
            if note: string = light.LightVersionNote(node); note != "" {
                fmt.printfln("freenet: %s", note)
            }
        }
        for {
            event, ok := p2p.LinkPollEvent(link)
            if !ok { break }
            if event.kind == .NAT_MEASURED {
                fmt.printfln("t %d s: this NAT: mapping %v (port step %d), filtering %v", (now - started) / 1000, link.nat_mapping, link.nat_port_delta, link.nat_filtering)
            }
            if event.kind == .PEER_FAILED {
                fmt.printfln("t %d s: connecting to the other side failed", (now - started) / 1000)
            }
        }
        if soak && now - last_report >= 60_000 {
            last_report = now
            fmt.printfln("t %d s: sent %d, received %d, notes %d, path %v, freenet error %q", (now - started) / 1000, sent, received, notes_seen, p2p.LinkPeerPath(link, 0) if p2p.LinkPeerCount(link) > 0 else p2p.PeerPath.NONE, node.error)
        }
        if p2p.LinkPeerCount(link) > 0 {
            if !reported_connected {
                reported_connected = true
                fmt.printfln("t %d s: connected, path %v, the peer's NAT: mapping %v, filtering %v", (now - started) / 1000, p2p.LinkPeerPath(link, 0), link.peers[0].nat_mapping, link.peers[0].nat_filtering)
            }
            if now - last_send >= (2000 if soak else 1000) {
                last_send = now
                text: string = fmt.tprintf("hello from %s %d", name, sent)
                if p2p.LinkSend(link, 0, transmute([]byte)text, true, now) { sent += 1 }
            }
            for {
                _, length, ok := p2p.LinkReceive(link, buffer[:])
                if !ok { break }
                received += 1
                if received <= 3 || soak && received % 50 == 0 { fmt.printfln("t %d s: received %q", (now - started) / 1000, string(buffer[:length])) }
            }
            if !soak && received >= 3 && sent >= 3 { break }
        }
        time.sleep(10 * time.Millisecond)
    }
    fmt.printfln("%s: sent %d, received %d, freenet ready %v, connected %v", name, sent, received, light.LightReady(node), reported_connected)
    light.LightClose(node)
    os.exit(0 if received > 0 else 1)
}

// Runs the pairing (the shared `PairHost` / `PairRun`) and answers the secret room name made from the key; exits on failure.
PairStage :: proc(is_host: bool, typed: string) -> string {
    secret: p2p.PairSecret
    state: p2p.PairRoomState
    log :: proc(text: string) { fmt.println(text) }
    if is_host {
        fmt.println("pairing: looking for a free number in Freenet...")
        state = p2p.PairHost("peer_to_peer meet", &secret, log, proc(code: string) {
            fmt.printfln("code: %s     (tell it to the other side: it works once)", code)
        })
    } else {
        code_buffer: [p2p.PAIR_CODE_MAX]byte
        code: string = p2p.PairCodeClean(code_buffer[:], typed)
        if _, ok, bad := p2p.PairCodeParse(code); !ok {
            suggestion_buffer: [p2p.PAIR_CODE_MAX]byte
            if fixed, found := p2p.PairCodeSuggest(suggestion_buffer[:], code); found {
                fmt.eprintfln("%q is not a code. Did you mean %s ?", bad, fixed)
            } else {
                fmt.eprintfln("%q is not a code: a number, then two words of the list (7-acorn-nest)", code)
            }
            os.exit(2)
        }
        parts, _, _ := p2p.PairCodeParse(code)
        fmt.println("pairing: waiting for the other side through Freenet...")
        state = p2p.PairRun(parts, code, "peer_to_peer meet", &secret, log)
    }
    switch state {
    case .DONE:
        fmt.println("pairing: done, the code was right")
        return fmt.aprintf("paired-%s", string(secret.room[:]))
    case .WRONG_CODE:
        fmt.eprintln("pairing: the other side did not know this code (or somebody is in between). It is used up: make a new one.")
    case .ROOM_FULL, .TAKEN:
        fmt.eprintln("pairing: that number is busy with other people. Try again.")
    case .BROKEN:
        fmt.eprintln("pairing: damaged notes in the room, or no Freenet.")
    case .IDLE, .WAITING_MESSAGE, .WAITING_SEALED:
        fmt.eprintln("pairing: nobody came within 5 minutes")
        os.exit(1)
    }
    os.exit(3)
}

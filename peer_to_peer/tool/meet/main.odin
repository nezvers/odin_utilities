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

import "core:crypto"
import "core:crypto/sha2"
import "core:encoding/hex"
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

// Our sealed note may still be on its way to the network, and the other side needs it (it is how a wrong code is found out there
// too): keep the node running a little, then close it.
PairLinger :: proc(node: ^light.Light) {
    for start: i64 = p2p.LinkNow(); p2p.LinkNow() - start < 15_000; {
        light.LightUpdate(node, p2p.LinkNow())
        time.sleep(10 * time.Millisecond)
    }
    light.LightClose(node)
}

// Runs the pairing in the room `pair:<number>` and answers the secret room name made from the key ("" never: it exits on failure).
PairStage :: proc(is_host: bool, typed: string) -> string {
    code_buffer: [p2p.PAIR_CODE_MAX]byte
    code: string
    if is_host {
        random: [4]byte
        crypto.rand_bytes(random[:])
        number: u32 = (u32(random[0]) | u32(random[1]) << 8) % 9999 + 1
        code = p2p.PairCodeMake(code_buffer[:], number, random[2:])
        fmt.printfln("code: %s     (tell it to the other side: it works once)", code)
    } else {
        code = p2p.PairCodeClean(code_buffer[:], typed)
        if _, ok, bad := p2p.PairCodeParse(code); !ok {
            suggestion_buffer: [p2p.PAIR_CODE_MAX]byte
            if fixed, found := p2p.PairCodeSuggest(suggestion_buffer[:], code); found {
                fmt.eprintfln("%q is not a code. Did you mean %s ?", bad, fixed)
            } else {
                fmt.eprintfln("%q is not a code: a number, then two words of the list (7-acorn-nest)", code)
            }
            os.exit(2)
        }
    }
    parts, _, _ := p2p.PairCodeParse(code)
    node: ^light.Light = new(light.Light)
    gateways: []light.Gateway = p2p.FreenetGatewaysCurrent()
    name: string = fmt.tprintf("pair:%s", parts.number)
    if !light.LightOpen(node, name, {gateways = gateways}) {
        fmt.eprintln("freenet:", node.error)
        os.exit(1)
    }
    provider: p2p.Rendezvous = p2p.RendezvousFreenet(node)
    entropy: [p2p.PAIR_ROOM_ENTROPY]byte
    crypto.rand_bytes(entropy[:])
    pair_room: ^p2p.PairRoom = new(p2p.PairRoom)
    // the secret room is what the pairing is for: the sealed note only has to be there, and has to read as an invite (an address of
    // the documentation range, nobody connects to it)
    placeholder: p2p.Invite = {kind = .INVITE}
    p2p.InviteAddCandidate(&placeholder, {address = net.IP4_Address{192, 0, 2, 1}, port = 9})
    if !p2p.PairRoomBegin(pair_room, parts.number, code, "peer_to_peer meet", entropy[:], placeholder) {
        fmt.eprintln("cannot start the pairing")
        os.exit(1)
    }
    fmt.println("pairing: waiting for the other side through Freenet...")
    started: i64 = p2p.LinkNow()
    last_note: i64
    for p2p.LinkNow() - started < 300_000 {
        now: i64 = p2p.LinkNow()
        light.LightUpdate(node, now)
        if now - last_note >= 10_000 {
            last_note = now
            visible: int
            probe: [p2p.RENDEZVOUS_NOTE_MAX]byte
            for {
                _, found := light.LightFetch(node, visible, probe[:])
                if !found { break }
                visible += 1
            }
            fmt.printfln("t %d s: freenet ready %v, %d note(s) in the room, pairing %v", (now - started) / 1000, light.LightReady(node), visible, pair_room.state)
        }
        #partial switch p2p.PairRoomUpdate(pair_room, provider, now) {
        case .DONE:
            digest: [32]byte
            context_ctx: sha2.Context_256
            sha2.init_256(&context_ctx)
            label: string = "peer_to_peer pair room v1"
            sha2.update(&context_ctx, transmute([]byte)label)
            sha2.update(&context_ctx, pair_room.key[:])
            sha2.final(&context_ctx, digest[:])
            fmt.println("pairing: done, the code was right; staying a few seconds so that the other side can finish")
            PairLinger(node)
            return fmt.aprintf("paired-%s", hex.encode(digest[:16], context.temp_allocator))
        case .WRONG_CODE:
            PairLinger(node)
            fmt.eprintln("pairing: the other side did not know this code (or somebody is in between). It is used up: make a new one.")
            os.exit(3)
        case .ROOM_FULL:
            fmt.eprintln("pairing: that number is busy with other people. Try again.")
            os.exit(3)
        case .BROKEN:
            fmt.eprintln("pairing: damaged notes in the room.")
            os.exit(3)
        }
        time.sleep(10 * time.Millisecond)
    }
    fmt.eprintln("pairing: nobody came within 5 minutes")
    os.exit(1)
}

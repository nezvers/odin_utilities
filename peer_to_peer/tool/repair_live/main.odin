// repair_live: the repair packets of the Link (link_repair.odin) over a real network between two computers. The connecting is the game's own (a code through the relay, then a
// direct path when there is one); after that the host sends a small reliable message every 16 ms, the guest sends each back at once, and the host measures the round trip of every
// one. Loss is made by both ends throwing away a share of what they receive (`Link.drop_percent`, the test hook), the line in between is real: the real delays, the real
// socket, the real clocks of two machines. Run it twice, with and without `--repairs`, same loss, and compare.
//
//   odin run tool/repair_live -- --host [--repairs] [--loss 10] [--seconds 20]       prints CODE: ...   (from peer_to_peer)
//   odin run tool/repair_live -- --join <code> [--repairs] [--loss 10]
//
// Both ends need the same --repairs. The host prints one RESULT line (round trip p50 / p95 / p99 / worst, messages, resends, repairs sent and used); the guest prints what it saw.
// Exit code 0: every message came back.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import p2p "../.."
import demo_common "../../demo_common"

MESSAGE_SIZE :: 100
SEND_EVERY_MS :: 16
WAIT_SECONDS :: 90
SETTLE_SECONDS :: 4

main :: proc() {
    hosting, repairs: bool
    code: string
    loss, seconds: int = 10, 20
    for i := 1; i < len(os.args); i += 1 {
        value: string = os.args[i + 1] if i + 1 < len(os.args) else ""
        switch os.args[i] {
        case "--host": hosting = true
        case "--repairs": repairs = true
        case "--join":
            code = value
            i += 1
        case "--loss":
            loss = strconv.parse_int(value) or_else loss
            i += 1
        case "--seconds":
            seconds = strconv.parse_int(value) or_else seconds
            i += 1
        case:
            fmt.eprintln("unknown argument", os.args[i])
            os.exit(2)
        }
    }
    if hosting == (code != "") {
        fmt.eprintln("one of --host or --join <code>")
        os.exit(2)
    }
    os.exit(run(hosting, code, repairs, loss, seconds))
}

run :: proc(hosting: bool, code: string, repairs: bool, loss: int, seconds: int) -> int {
    if hosting { demo_common.host() } else { demo_common.join(code) }
    defer demo_common.leave()
    game := &demo_common.game
    link: ^p2p.Link = game.link
    if link == nil {
        fmt.println("the link did not open")
        return 1
    }
    link.config.repairs = repairs          // before the first PUNCH goes out: it tells the peer
    opened: time.Tick = time.tick_now()
    printed: bool
    for {
        demo_common.network()
        if game.screen == .MENU {
            fmt.println("could not connect")
            return 1
        }
        if hosting && !printed && game.code_length > 0 {
            printed = true
            fmt.println("CODE:", string(game.code[:game.code_length]))
            os.flush(os.stdout)
        }
        if link.peers[0].state == .CONNECTED { break }
        if time.duration_seconds(time.tick_since(opened)) > WAIT_SECONDS {
            fmt.println("nobody came")
            return 1
        }
        time.sleep(2 * time.Millisecond)
    }
    // connected: a moment for the paths to settle (a relayed connection moves to the direct one), then loss on both ends
    settle: time.Tick = time.tick_now()
    for time.duration_seconds(time.tick_since(settle)) < 3 {
        p2p.LinkUpdate(link, p2p.LinkNow())
        time.sleep(2 * time.Millisecond)
    }
    link.drop_percent = loss
    path: string = "relay" if link.peers[0].via_relay else "direct"
    fmt.printfln("connected over the %s path, repairs %s, %d%% of what each end receives is thrown away", path, "on" if repairs else "off", loss)
    if hosting { return host_loop(link, repairs, loss, seconds) }
    return guest_loop(link)
}

now_ms :: proc() -> i64 { return p2p.LinkNow() }

host_loop :: proc(link: ^p2p.Link, repairs: bool, loss: int, seconds: int) -> int {
    total: int = seconds * 1000 / SEND_EVERY_MS
    sent_at: []i64 = make([]i64, total)
    rtt: []i64 = make([]i64, total)
    for &v in rtt { v = -1 }
    sent, echoed: int
    start: time.Tick = time.tick_now()
    next: i64 = now_ms()
    buffer: [p2p.MAX_PAYLOAD]byte
    end_by: f64 = f64(seconds + SETTLE_SECONDS)
    for time.duration_seconds(time.tick_since(start)) < end_by && echoed < total {
        now: i64 = now_ms()
        p2p.LinkUpdate(link, now)
        for sent < total && now >= next {
            message: [MESSAGE_SIZE]byte
            message[0] = 1
            message[1], message[2], message[3], message[4] = byte(sent), byte(sent >> 8), byte(sent >> 16), byte(sent >> 24)
            for i in 5 ..< MESSAGE_SIZE { message[i] = byte(sent * 31 + i) }
            if !p2p.LinkSend(link, 0, message[:], true, now) { break }
            sent_at[sent] = now
            sent += 1
            next += SEND_EVERY_MS
        }
        for {
            _, length, ok := p2p.LinkReceive(link, buffer[:])
            if !ok { break }
            if length == MESSAGE_SIZE && buffer[0] == 2 {
                index: int = int(buffer[1]) | int(buffer[2]) << 8 | int(buffer[3]) << 16 | int(buffer[4]) << 24
                if index < sent && rtt[index] < 0 {
                    rtt[index] = now - sent_at[index]
                    echoed += 1
                }
            }
        }
        if link.peers[0].state != .CONNECTED {
            fmt.println("the guest went away")
            break
        }
        time.sleep(time.Millisecond)
    }
    got: [dynamic]i64
    defer delete(got)
    for v in rtt { if v >= 0 { append(&got, v) } }
    slice.sort(got[:])
    at :: proc(values: []i64, percent: int) -> i64 { return values[min(len(values) - 1, len(values) * percent / 100)] if len(values) > 0 else -1 }
    peer: ^p2p.Peer = &link.peers[0]
    fmt.printfln("RESULT repairs=%s loss=%d%% path=%s sent=%d echoed=%d rtt_ms p50=%d p95=%d p99=%d worst=%d resent=%d repairs_sent=%d repairs_used=%d",
        "on" if repairs else "off", loss, "relay" if peer.via_relay else "direct", sent, echoed, at(got[:], 50), at(got[:], 95), at(got[:], 99), at(got[:], 100) if len(got) == 0 else got[len(got) - 1],
        peer.resent, peer.repairs_sent, peer.repairs_used)
    return 0 if echoed == sent && sent == total else 1
}

// Sends every message back at once, until the host has been quiet for a while
guest_loop :: proc(link: ^p2p.Link) -> int {
    buffer: [p2p.MAX_PAYLOAD]byte
    echoed: int
    last: time.Tick = time.tick_now()
    for {
        now: i64 = now_ms()
        p2p.LinkUpdate(link, now)
        for {
            _, length, ok := p2p.LinkReceive(link, buffer[:])
            if !ok { break }
            if length == MESSAGE_SIZE && buffer[0] == 1 {
                buffer[0] = 2
                for !p2p.LinkSend(link, 0, buffer[:length], true, now) { p2p.LinkUpdate(link, now_ms()) }
                echoed += 1
                last = time.tick_now()
            }
        }
        if link.peers[0].state != .CONNECTED || time.duration_seconds(time.tick_since(last)) > SETTLE_SECONDS + 3 {
            break
        }
        time.sleep(time.Millisecond)
    }
    peer: ^p2p.Peer = &link.peers[0]
    fmt.printfln("guest: echoed %d, resent %d, repairs sent %d, used %d", echoed, peer.resent, peer.repairs_sent, peer.repairs_used)
    return 0 if echoed > 0 else 1
}

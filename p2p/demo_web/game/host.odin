#+build js
package p2p_web_demo

// A web page in a p2p session over a relay, echoing what arrives: no download, and it plays with desktop programs. Opened plainly it hosts and prints
// its code; opened as ".../#<code>" it joins that host. It is what `odin run tool/webcheck` talks to.

import "core:fmt"
import p2p "../.."

RELAY :: #config(RELAY, 4)               // 1 = the first of p2p.DERP_SERVERS; both sides learn it from the code

link: ^p2p.Link
started: bool
joining: p2p.Invite
guest: bool
big: []byte                              // where a large message arrives, and is sent back from

init :: proc() {
    link = new(p2p.Link)
    big = make([]byte, 1024 * 1024)
    p2p.LinkInit(link)
    text: [p2p.CODE_TEXT_MAX]byte
    if code := p2p.PageCode(text[:]); code != "" {
        joining, guest = p2p.InviteDecode(code)
    }
    if !guest || !p2p.LinkDerpBeginInvite(link, joining, p2p.LinkNow()) {
        p2p.LinkDerpBegin(link, RELAY, p2p.LinkNow())
    }
    p2p.LinkGatherBegin(link, nil, p2p.LinkNow())
    fmt.println("p2p: connecting to the relay")
}

step :: proc() -> bool {
    now: i64 = p2p.LinkNow()
    p2p.LinkUpdate(link, now)
    if !started && p2p.LinkGathered(link) && guest {
        started = true
        fmt.println("p2p: joining" if p2p.LinkJoin(link, joining, "web", now) else "p2p: the code cannot be joined")
    } else if !started && p2p.LinkGathered(link) {
        started = true
        p2p.LinkHost(link, "web")
        text: [p2p.CODE_TEXT_MAX]byte
        code, ok := p2p.InviteEncode(p2p.LinkMakeInvite(link), text[:])
        fmt.printfln("CODE: %s", code if ok && link.derp.state == .READY else "none")
    }
    for {
        event, ok := p2p.LinkPollEvent(link)
        if !ok {
            break
        }
        #partial switch event.kind {
        case .PEER_CONNECTED:
            p2p.LinkBigReceiveInto(link, event.peer, big)
            fmt.printfln("p2p: connected with %s", p2p.LinkPeerName(link, event.peer))
        case .PEER_LOST:
            fmt.println("p2p: the other side left")
        case .BIG_RECEIVED:
            p2p.LinkBigSend(link, event.peer, p2p.LinkBigReceived(link, event.peer))
        case .DERP_FAILED:
            fmt.printfln("p2p: relay failed: %s", link.derp.failure)
        }
    }
    message: [p2p.MAX_PAYLOAD]byte
    for {
        peer, length, ok := p2p.LinkReceive(link, message[:])
        if !ok {
            break
        }
        // the first byte says how the guest sent it, so it goes back the same way
        p2p.LinkSend(link, peer, message[:length], length > 0 && message[0] == 'r', now)
    }
    return true
}

shutdown :: proc() {
    p2p.LinkClose(link)
}

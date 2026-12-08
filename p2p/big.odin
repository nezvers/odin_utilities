package p2p

// Messages larger than one datagram (a level, a saved game): the Link cuts them into pieces, sends them as reliable messages on a lane of their own and puts them together on the other end,
// in a buffer the caller provides. One at a time in each direction per peer.
//
//     p2p.LinkBigReceiveInto(link, peer, buffer)       // receiver, any time before (it stays for that peer index)
//     p2p.LinkBigSend(link, peer, data)                // sender: `data` has to stay as it is until BIG_SENT
//     ... BIG_RECEIVED: p2p.LinkBigReceived(link, peer) is the message, read it before the next LinkUpdate

BIG_LANE :: 1
@(private)
PIECE :: u16(0x4000)               // bits of the `after` field of a reliable message
@(private)
PIECE_FIRST :: u16(0x8000)         // its message starts with the length of the whole (u32)

@(private)
BigState :: struct {
    out: []byte,
    out_queued: int,            // bytes handed to the window
    out_active: bool,
    out_lane: int,
    out_last: u16,              // sequence of the newest piece
    in_total: int,
    in_have: int,
    in_refused: bool,
}

// Where a large message from this peer goes. A message that does not fit is thrown away (event BIG_REFUSED).
LinkBigReceiveInto :: proc(link: ^Link, peer: int, buffer: []byte) {
    assert(peer >= 0 && peer < MAX_PEERS)
    link.big_into[peer] = buffer
}

// Starts sending `data`; LinkUpdate does the work and reports BIG_SENT when all of it has arrived. False: not connected, or one is still under way.
LinkBigSend :: proc(link: ^Link, peer: int, data: []byte, lane: int = BIG_LANE) -> bool {
    if peer < 0 || peer >= MAX_PEERS || link.peers[peer].state != .CONNECTED || lane < 0 || lane >= LANES {
        return false
    }
    state: ^BigState = &link.peers[peer].big
    if state.out_active || len(data) == 0 || u64(len(data)) > u64(max(u32)) {
        return false
    }
    state.out, state.out_queued, state.out_active, state.out_lane = data, 0, true, lane
    return true
}

// The large message that BIG_RECEIVED announced.
LinkBigReceived :: proc(link: ^Link, peer: int) -> []byte {
    state: ^BigState = &link.peers[peer].big
    if state.in_refused || state.in_have != state.in_total {
        return nil
    }
    return link.big_into[peer][:state.in_total]
}

// How much of the one being sent has been handed to the window, and its size (0, 0 when none is under way).
LinkBigProgress :: proc(link: ^Link, peer: int) -> (queued: int, total: int) {
    state: ^BigState = &link.peers[peer].big
    if !state.out_active {
        return 0, 0
    }
    return state.out_queued, len(state.out)
}

@(private)
PeerBigPump :: proc(link: ^Link, index: int, peer: ^Peer, now_ms: i64) {
    state: ^BigState = &peer.big
    if !state.out_active {
        return
    }
    for state.out_queued < len(state.out) {
        head: [4]byte
        head_length: int
        flags: u16 = PIECE
        if state.out_queued == 0 {
            PutU32BE(head[:], u32(len(state.out)))
            head_length = 4
            flags |= PIECE_FIRST
        }
        size: int = min(len(state.out) - state.out_queued, MAX_PAYLOAD - head_length)
        sequence: u16 = peer.send_next
        if !PeerQueueReliable(link, peer, head[:head_length], state.out[state.out_queued:][:size], flags, state.out_lane, now_ms) {
            return
        }
        state.out_last = sequence
        state.out_queued += size
    }
    // all pieces are in the window: done when the newest has left it
    if int(state.out_last - peer.send_base) >= peer.send_count {
        state.out_active = false
        state.out = nil
        LinkPushEvent(link, {kind = .BIG_SENT, peer = index})
    }
}

@(private)
PeerBigPiece :: proc(link: ^Link, index: int, peer: ^Peer, flags: u16, piece: []byte) {
    state: ^BigState = &peer.big
    data: []byte = piece
    if flags & PIECE_FIRST != 0 {
        if len(data) < 4 {
            return
        }
        total: u32 = GetU32BE(data)
        state.in_total = int(min(total, u32(max(i32))))       // int is 32 bits in a page
        state.in_have = 0
        state.in_refused = u64(total) > u64(len(link.big_into[index]))
        data = data[4:]
        if state.in_refused {
            LinkPushEvent(link, {kind = .BIG_REFUSED, peer = index})
        }
    }
    if state.in_refused || len(data) == 0 || len(data) > state.in_total - state.in_have {
        return
    }
    // the buffer could have been exchanged for a smaller one in the middle of a message
    if state.in_total > len(link.big_into[index]) {
        state.in_refused = true
        LinkPushEvent(link, {kind = .BIG_REFUSED, peer = index})
        return
    }
    state.in_have += copy(link.big_into[index][state.in_have:], data)
    if state.in_have == state.in_total {
        LinkPushEvent(link, {kind = .BIG_RECEIVED, peer = index})
    }
}

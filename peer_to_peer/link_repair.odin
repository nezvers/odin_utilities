package p2p

// The glue between the reliable channel of link.odin and the repair codec (repair/): which messages a repair covers, how many repairs the loss asks for, and what a repair gives
// back. Reliable messages are the symbols: [after u16][bytes], numbered by their sequence. A repair is a REPAIR packet, sealed like the others; a message that comes back goes
// through the same receive path as one that arrived (so it is acknowledged, delivered in its lane and counted once). Not covered: unreliable messages (nothing resends them
// either), messages of a peer that did not say in its PUNCH that it decodes (an older program, or `repairs` off).

import "repair"

@(private)
REPAIR_SYMBOL_MAX :: repair.SYMBOL_MAX     // keeps the import used in a build without repairs

// Both ends said they decode: from now on repairs are sent to this peer and used from it
@(private)
PeerRepairStart :: proc(peer: ^Peer) {
    when REPAIRS {
        peer.repair_ok = true
        repair.DecoderInit(&peer.repair.decoder)
        peer.repair_interval_ms = 20
    }
}

// A reliable message that arrived: the decoder cancels it out of the repairs that wait for it
@(private)
PeerRepairNote :: proc(peer: ^Peer, sequence: u16, after: u16, message: []byte) {
    when REPAIRS {
        if !peer.repair_ok { return }
        symbol: [2 + MAX_PAYLOAD]byte
        PutU16BE(symbol[:], after)
        n: int = 2 + copy(symbol[2:], message)
        repair.DecoderPacket(&peer.repair.decoder, sequence, symbol[:n])
    }
}

// Everything before `recv_next` was delivered: a repair only has to restore what comes after
@(private)
PeerRepairFloor :: proc(peer: ^Peer) {
    when REPAIRS {
        if peer.repair_ok { repair.DecoderFloor(&peer.repair.decoder, peer.recv_next) }
    }
}

@(private)
PeerRepairReceive :: proc(link: ^Link, peer_index: int, peer: ^Peer, body: []byte) {
    when REPAIRS {
        if !peer.repair_ok { return }
        if repair.DecoderRepair(&peer.repair.decoder, body) == 0 { return }
        symbol: [repair.PACKET_MAX]byte
        for {
            sequence, length, ok := repair.DecoderTake(&peer.repair.decoder, symbol[:])
            if !ok { break }
            if length < 2 || length - 2 > MAX_PAYLOAD { continue }
            peer.repairs_used += 1
            LinkReceiveReliable(link, peer_index, peer, sequence, GetU16BE(symbol[:]), symbol[2:length])
        }
    }
}

// After `fresh` new reliable messages went out: the repairs they owe, from the loss towards the peer (probes) and the time between messages
@(private)
PeerRepairSend :: proc(link: ^Link, peer: ^Peer, now_ms: i64, fresh: int) {
    when REPAIRS {
        if !peer.repair_ok || fresh == 0 { return }
        peer.repair_count += fresh
        // the bytes the repairs may cost: a share of the data that went out, and a small allowance a second so a game's tiny messages can be covered: on a line that is full
        // of data the repairs must not be what overflows it
        data_bytes: int
        for k in 0 ..< fresh { data_bytes += int(peer.send_length[int(peer.send_next - 1 - u16(k)) % WINDOW]) + 40 }
        peer.repair_bytes += data_bytes - 40 * fresh
        elapsed: f32 = f32(now_ms - peer.repair_bucket_ms) if peer.repair_bucket_ms != 0 else 0
        peer.repair_bucket_ms = now_ms
        peer.repair_bucket = min(REPAIR_ALLOWANCE_BYTES, peer.repair_bucket + REPAIR_SHARE * f32(data_bytes) + REPAIR_ALLOWANCE_PER_MS * elapsed)
        if now_ms - peer.repair_rate_ms >= REPAIR_LOSS_MS {
            // the time between messages is what the sending of the last interval came to (a burst of a bulk transfer is many messages a millisecond, a game one every frame)
            if peer.repair_rate_ms != 0 {
                peer.repair_interval_ms = clamp(f32(now_ms - peer.repair_rate_ms) / f32(max(peer.repair_count, 1)), 0.05, 1000)
            }
            // bulk data (large messages) is left to the resend: measured, repairs cost a lot of its throughput on a full line and bought it little (tool/bench)
            bulk: bool = peer.repair_bytes > REPAIR_SMALL_BYTES * peer.repair_count
            peer.repair_count, peer.repair_bytes, peer.repair_rate_ms = 0, 0, now_ms
            index: int = int((uintptr(peer) - uintptr(&link.peers[0])) / size_of(Peer))
            loss: f32 = LinkPeerStats(link, index, now_ms).loss_out
            peer.repair_rate = 0 if bulk else f32(repair.RepairsPerPacket(f64(max(loss, 0)), f64(peer.repair_interval_ms)))
        }
        // A queue that is filling (the round trip is well above the best seen) is a line that is full: loss there is the queue's, and a repair is one more packet for it, lost
        // with the rest of the run. Repairs rest for REPAIR_HOLD_MS after each such sign (a queue that overflows does it again and again); the resend is the way out then.
        if peer.rtt_ms > 0 && peer.rtt_ms > peer.rtt_best_ms + max(peer.rtt_best_ms * 0.5, 40) { peer.repair_hold_ms = now_ms + REPAIR_HOLD_MS }
        if now_ms < peer.repair_hold_ms {
            peer.repair_credit = 0
            return
        }
        peer.repair_credit = min(4, peer.repair_credit + peer.repair_rate * f32(fresh))
        for peer.repair_credit >= 1 {
            peer.repair_credit -= 1
            if !PeerRepairWrite(link, peer, now_ms) { break }
        }
    }
}

// One repair over the newest messages that are not acknowledged yet (at most COVER_MAX, all within 64 sequences of the newest)
@(private)
PeerRepairWrite :: proc(link: ^Link, peer: ^Peer, now_ms: i64) -> bool {
    when REPAIRS {
        sources: [repair.COVER_MAX]repair.Source
        count: int
        newest: u16 = peer.send_next - 1
        for k in 0 ..< min(64, peer.send_count) {
            sequence: u16 = newest - u16(k)
            slot: int = int(sequence) % WINDOW
            if peer.send_acked[slot] { continue }
            symbol: []byte = peer.repair.scratch[count][:]
            PutU16BE(symbol, peer.send_after[slot])
            n: int = 2 + copy(symbol[2:], peer.send_data[slot][:peer.send_length[slot]])
            sources[count] = {sequence = sequence, data = symbol[:n]}
            count += 1
            if count == repair.COVER_MAX { break }
        }
        if count == 0 { return false }
        out: [repair.REPAIR_MAX]byte
        peer.repair_seed += 1
        length, ok := repair.RepairWrite(out[:], peer.repair_seed, sources[:count])
        if !ok || peer.repair_bucket < f32(length + 40) { return false }
        if link.config.repair_limit > 0 {
            // one bucket for the whole Link: half a second of the limit at most, so a quiet moment does not bank a flood
            limit: f32 = f32(link.config.repair_limit)
            if link.repair_bucket_ms == 0 {
                link.repair_bucket = limit / 2
            } else {
                link.repair_bucket = min(limit / 2, link.repair_bucket + limit * f32(now_ms - link.repair_bucket_ms) / 1000)
            }
            link.repair_bucket_ms = now_ms
            if link.repair_bucket < f32(length + 40) { return false }
            link.repair_bucket -= f32(length + 40)
        }
        peer.repair_bucket -= f32(length + 40)
        LinkSendPacket(link, peer, peer.endpoint, .REPAIR, out[:length], nil, peer.via_relay)
        peer.tx_packets += 1
        peer.repairs_sent += 1
        return true
    }
    return false
}

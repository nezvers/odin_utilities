// Link health per peer: ping, jitter and packet loss, measured the way the Godot project the Link grew out of does it (references/variant-ZombieShooter, game/scripts/net/NetStats.gd:
// a small numbered probe every 100 ms, answered at once, counted over a 3 second window with a half second grace for the answers still on the way) and with two measures that cost nothing:
//
//   loss_in   packets of the peer that never arrived, from the gaps in the nonce counters of the packets that opened (every packet carries a counter that grows by one, so a gap is a loss).
//             Always on, counts the real traffic, needs no probe.
//   loss_out  our packets that never arrived: the probe answer says how many packets the peer has opened so far, and we know how many we sealed. Needs probes.
//   loss_round  probes without an answer: loss in either direction.
//   rtt, jitter  round trip of the answered probes, mean and max - min. The reliable channel keeps its own smoothed round trip (`reliable_rtt_ms`) from the acknowledgements.
//
// Probes are off until `LinkProbeSet(link, interval_ms)`: the answering side always answers (a probe is about 30 bytes sealed). Fixed storage, nothing allocated.
package p2p

PROBE_RING :: 64                    // probes remembered per peer: 6 s at one per 100 ms
PROBE_WINDOW_MS :: 3000
PROBE_GRACE_MS :: 500
SNAPSHOT_RING :: 8
SNAPSHOT_MS :: 500                  // 8 snapshots cover 4 s
PROBE_DEFAULT_MS :: 100

Probe :: struct {
    used: bool,
    answered: bool,
    seq: u32,
    sent_ms: i64,
    counter: u64,                   // the nonce counter of the probe packet: how many packets we had sealed for this peer
    rtt_ms: f32,
    opened: u32,                    // packets the peer had opened from us when it answered
}

Snapshot :: struct {
    ms: i64,
    top: u64,                       // highest counter that opened
    opened: u64,
}

// What a peer keeps for the statistics
PeerMeter :: struct {
    opened: u64,                    // packets of this peer that opened (not forged, not replayed)
    probe_next: u32,
    probe_ms: i64,                  // when the last probe went out
    probes: [PROBE_RING]Probe,
    snapshots: [SNAPSHOT_RING]Snapshot,
    snapshot_count: int,
    snapshot_head: int,
}

// Numbers for a display. -1 means not known (yet).
PeerStats :: struct {
    probing: bool,
    rtt_ms: f32,                    // mean of the answered probes in the window
    jitter_ms: f32,                 // largest minus smallest
    loss_round: f32,                // 0..1, probes unanswered
    loss_out: f32,                  // 0..1, our packets lost on the way to the peer
    loss_in: f32,                   // 0..1, the peer's packets lost on the way to us
    probes: int,                    // probes the figures are made from
    reliable_rtt_ms: f32,           // smoothed round trip of the reliable channel (0 = not measured)
    resent: u64,                    // reliable messages sent again
    in_flight: int,                 // reliable messages waiting for an acknowledgement (of WINDOW)
    tx_packets, rx_packets: u64,
    via_relay: bool,
}

// Switches the probes on (every `interval_ms`, PROBE_DEFAULT_MS is a good value) or off (0). Every peer is probed; the other side answers whether it probes itself or not.
LinkProbeSet :: proc(link: ^Link, interval_ms: int) {
    link.probe_interval_ms = max(interval_ms, 0)
}

@(private)
PeerMeterUpdate :: proc(link: ^Link, peer: ^Peer, now_ms: i64) {
    meter: ^PeerMeter = &peer.meter
    last_ms: i64 = meter.snapshots[(meter.snapshot_head + SNAPSHOT_RING - 1) % SNAPSHOT_RING].ms
    if meter.snapshot_count == 0 || now_ms - last_ms >= SNAPSHOT_MS {
        meter.snapshots[meter.snapshot_head] = {ms = now_ms, top = peer.recv_top, opened = meter.opened}
        meter.snapshot_head = (meter.snapshot_head + 1) % SNAPSHOT_RING
        meter.snapshot_count = min(meter.snapshot_count + 1, SNAPSHOT_RING)
    }
    if link.probe_interval_ms > 0 && now_ms - meter.probe_ms >= i64(link.probe_interval_ms) {
        meter.probe_ms = now_ms
        meter.probe_next += 1
        slot: ^Probe = &meter.probes[int(meter.probe_next) % PROBE_RING]
        slot^ = {used = true, seq = meter.probe_next, sent_ms = now_ms, counter = peer.send_counter}
        body: [4]byte
        PutU32BE(body[:], meter.probe_next)
        LinkSendPacket(link, peer, peer.endpoint, .PROBE, nil, body[:], peer.via_relay)
        peer.tx_packets += 1
    }
}

// A probe arrived: answer with its number and how many packets we have opened from the sender, this one included
@(private)
PeerProbeReceived :: proc(link: ^Link, peer: ^Peer, body: []byte) {
    if len(body) < 4 { return }
    answer: [8]byte
    copy(answer[0:4], body[0:4])
    PutU32BE(answer[4:], u32(peer.meter.opened))
    LinkSendPacket(link, peer, peer.endpoint, .PROBE_ACK, nil, answer[:], peer.via_relay)
    peer.tx_packets += 1
}

@(private)
PeerProbeAnswered :: proc(peer: ^Peer, body: []byte, now_ms: i64) {
    if len(body) < 8 { return }
    seq: u32 = GetU32BE(body[0:])
    slot: ^Probe = &peer.meter.probes[seq % PROBE_RING]       // unsigned: int is 32 bits in a page
    if !slot.used || slot.seq != seq || slot.answered { return }
    slot.answered = true
    slot.rtt_ms = f32(now_ms - slot.sent_ms)
    slot.opened = GetU32BE(body[4:])
}

LinkPeerStats :: proc(link: ^Link, peer_index: int, now_ms: i64) -> (stats: PeerStats) {
    stats = {rtt_ms = -1, jitter_ms = -1, loss_round = -1, loss_out = -1, loss_in = -1}
    if peer_index < 0 || peer_index >= MAX_PEERS { return }
    peer: ^Peer = &link.peers[peer_index]
    meter: ^PeerMeter = &peer.meter
    stats.probing = link.probe_interval_ms > 0
    stats.reliable_rtt_ms, stats.resent, stats.in_flight = peer.rtt_ms, peer.resent, peer.send_count
    stats.tx_packets, stats.rx_packets, stats.via_relay = peer.tx_packets, peer.rx_packets, peer.via_relay

    // inbound loss: the oldest snapshot inside the window against now
    for age in 0 ..< meter.snapshot_count {
        shot: Snapshot = meter.snapshots[(meter.snapshot_head + SNAPSHOT_RING - 1 - age) % SNAPSHOT_RING]
        if now_ms - shot.ms > PROBE_WINDOW_MS + SNAPSHOT_MS { break }
        counted: u64 = peer.recv_top - shot.top
        if counted >= 10 && peer.recv_top >= shot.top {
            seen: u64 = meter.opened - shot.opened
            stats.loss_in = clamp(1 - f32(seen) / f32(counted), 0, 1)
        }
    }

    // probes: sent inside the window, old enough for the answer to be back
    from_ms: i64 = now_ms - PROBE_WINDOW_MS - PROBE_GRACE_MS
    to_ms: i64 = now_ms - PROBE_GRACE_MS
    answered, total: int
    sum, low, high: f32
    low = 1e9
    first, last: ^Probe
    for &probe in meter.probes {
        if !probe.used || probe.sent_ms < from_ms || probe.sent_ms > to_ms { continue }
        total += 1
        if !probe.answered { continue }
        answered += 1
        sum += probe.rtt_ms
        low, high = min(low, probe.rtt_ms), max(high, probe.rtt_ms)
        if first == nil || probe.seq < first.seq { first = &probe }
        if last == nil || probe.seq > last.seq { last = &probe }
    }
    stats.probes = total
    if total > 0 { stats.loss_round = 1 - f32(answered) / f32(total) }
    if answered > 0 { stats.rtt_ms, stats.jitter_ms = sum / f32(answered), high - low }
    if first != nil && last != nil && last.counter - first.counter >= 10 {
        sent: u64 = last.counter - first.counter
        arrived: u64 = u64(last.opened - first.opened)
        stats.loss_out = clamp(1 - f32(arrived) / f32(sent), 0, 1)
    }
    return
}

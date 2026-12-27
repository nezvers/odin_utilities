// Late join over a `p2p.Link` (the wire part of `SyncJoin`, see sim_sync.odin and SIMULATION_SYNC.md). A joiner asks one member (the donor) for its newest checkpoint and some
// other members (the referees) only for the chain head; the donor's world comes by `block_sync` (the joiner starts from zeros), is accepted only when the chain mixed from it
// is the head every referee reports, then the donor's confirmed inputs after the checkpoint are played and the joiner takes the live packets of `SyncLinkPump`.
// All messages go over the reliable path of the Link: byte 0 JOIN_MAGIC, byte 1 kind (ASK, HEADQ, HEAD tick+head, OFFER tick+prev+head+length, SYNC block_sync message,
// INPUTS first+count+rows, DONE last tick, REFUSE, CANCEL). One join at a time per peer: a donor serves one joiner, a joiner is nobody's donor.
// Limits: the joiner plays no players (a spectator, or a player that is made active later by the game: `Sync.active`); while joining it drops the live packets; a donor that
// disappears leaves the joiner in `ASKING`/`RECEIVING` (the caller times it out and calls `JoinStart` with another donor); the head is 64 bits and unsigned (see sim_sync.odin).
package sim_sync_link

import "core:encoding/endian"
import "core:mem"
import p2p ".."
import bs "../block_sync"
import sim "../sim_sync"

JOIN_MAGIC    :: 0xA9
JOIN_BLOCK    :: 512
JOIN_RETRY_MS :: 500

@(private) KIND_ASK    :: 1
@(private) KIND_HEADQ  :: 2
@(private) KIND_HEAD   :: 3
@(private) KIND_OFFER  :: 4
@(private) KIND_SYNC   :: 5
@(private) KIND_INPUTS :: 6
@(private) KIND_DONE   :: 7
@(private) KIND_REFUSE :: 8
@(private) KIND_CANCEL :: 9

JoinState :: enum {
    IDLE,           // nothing going on (a donor that is free, a joiner that has not started)
    ASKING,         // joiner: waiting for the offer
    RECEIVING,      // joiner: the world is coming; donor: sending it
    CATCHING,       // joiner: the world is accepted, the inputs are coming
    DONE,           // joiner: in step, live packets are taken again
    FAILED,         // joiner: see `fault`
}

JoinFault :: enum {
    NONE,
    REFUSED,        // the donor has no checkpoint yet
    WORLD,          // the world did not arrive whole
    DISAGREE,       // the referees' head is not the donor's (a lying donor, or referees that differ)
    MOVED,          // a referee is at another checkpoint: try again a little later
    ORDER,          // inputs out of order, or a message could not be queued
}

Join :: struct {
    state:        JoinState,
    fault:        JoinFault,
    serving:      bool,                         // donor side: a joiner is being served (`peer`)
    peer:         int,                          // the donor (joiner) or the joiner (donor)
    referees:     u32,                          // bit per link peer
    heads_in:     u32,
    head_tick:    [p2p.MAX_PEERS]int,
    head:         [p2p.MAX_PEERS]u64,
    info:         sim.SyncJoinInfo,
    offered:      bool,
    closing:      bool,                         // donor: the last chunk of inputs is out, DONE is next
    inputs_after: int,                          // the last tick sent (donor) or played (joiner)
    world:        []byte,
    scratch:      []byte,
    sender:       bs.ResyncSender,
    receiver:     bs.ResyncReceiver,
    outbox:       [p2p.MAX_PAYLOAD]byte,
    outbox_len:   int,
    outbox_peer:  int,
    next_ms:      i64,
    attempt:      u8,                           // joiner: counts its starts; every ask carries it
    served:       u8,                           // donor: the attempt of the joiner it serves
}

// `world` is a buffer of the simulation's world type (the donor's copy of its checkpoint, the joiner's destination); `scratch` one byte per `JOIN_BLOCK` bytes of it.
JoinInit :: proc(join: ^Join, world: ^$W, scratch: []byte) {
    bytes := mem.ptr_to_bytes(world)
    assert(len(scratch) >= bs.ResyncBlocks(len(bytes), JOIN_BLOCK))
    join^ = {world = bytes, scratch = scratch}
}

// The joiner starts: `donor` and the `referees` (bit per link peer, not the donor) are link peer indexes.
JoinStart :: proc(join: ^Join, donor: int, referees: u32) {
    for &b in join.world { b = 0 }
    join.state, join.fault, join.serving = .ASKING, .NONE, false
    join.peer, join.referees, join.heads_in, join.offered, join.outbox_len = donor, referees, 0, false, 0
    join.next_ms = 0
    join.attempt += 1
}

// True while live packets must not be read
JoinBusy :: proc(join: ^Join) -> bool {
    return join.state == .ASKING || join.state == .RECEIVING || join.state == .CATCHING
}

@(private)
JoinSendSmall :: proc(link: ^p2p.Link, peer: int, kind: u8, body: []byte, now_ms: i64) {
    message: [p2p.MAX_PAYLOAD]byte
    message[0], message[1] = JOIN_MAGIC, kind
    copy(message[2:], body)
    p2p.LinkSend(link, peer, message[:2 + len(body)], true, now_ms)
}

@(private)
JoinFlush :: proc(join: ^Join, link: ^p2p.Link, now_ms: i64) -> bool {
    if join.outbox_len == 0 { return true }
    if p2p.LinkSend(link, join.outbox_peer, join.outbox[:join.outbox_len], true, now_ms) { join.outbox_len = 0 }
    return join.outbox_len == 0
}

// The kind is written, the body is already in outbox[2:]
@(private)
JoinQueue :: proc(join: ^Join, link: ^p2p.Link, peer: int, kind: u8, body_length: int, now_ms: i64) {
    join.outbox[0], join.outbox[1] = JOIN_MAGIC, kind
    join.outbox_len, join.outbox_peer = 2 + body_length, peer
    JoinFlush(join, link, now_ms)
}

@(private)
JoinFail :: proc(join: ^Join, link: ^p2p.Link, fault: JoinFault, now_ms: i64) {
    JoinSendSmall(link, join.peer, KIND_CANCEL, nil, now_ms)
    join.state, join.fault, join.outbox_len = .FAILED, fault, 0
}

// A message with byte 0 JOIN_MAGIC from link peer `peer`
JoinHandle :: proc(join: ^Join, sync: ^$S/sim.Sync($World, $Input, $Players, $Ring), nets: []sim.SyncNet, link: ^p2p.Link, peer: int, message: []byte, now_ms: i64) {
    if len(message) < 2 { return }
    body := message[2:]
    switch message[1] {
    case KIND_ASK:
        // the donor: one joiner at a time; a repeated ask of the same one is answered by the update that sends the offer
        // an ask with another attempt number from the joiner being served: it started again and left our stream behind (a watcher that followed a handoff), so the old one ends. The same number is a repeat of the ask
        attempt: u8 = body[0] if len(body) > 0 else 0
        if join.serving && peer == join.peer && attempt != join.served { join.serving, join.outbox_len = false, 0 }
        if join.serving || JoinBusy(join) { return }
        world := (^World)(raw_data(join.world))
        info, ok := sim.SyncJoinOffer(sync, world)
        if !ok {
            JoinSendSmall(link, peer, KIND_REFUSE, nil, now_ms)
            return
        }
        join.info, join.peer, join.serving, join.offered, join.closing, join.inputs_after = info, peer, true, false, false, info.tick
        join.served = attempt
        bs.ResyncSendInit(&join.sender, join.world, JOIN_BLOCK, join.scratch)
    case KIND_HEADQ:
        tick, head, ok := sim.SyncChainHead(sync)
        reply: [12]byte
        endian.unchecked_put_u32le(reply[0:], u32(i32(ok ? tick : -1)))
        endian.unchecked_put_u64le(reply[4:], head)
        JoinSendSmall(link, peer, KIND_HEAD, reply[:], now_ms)
    case KIND_HEAD:
        if !JoinBusy(join) || len(body) != 12 || peer >= p2p.MAX_PEERS || join.referees & (1 << uint(peer)) == 0 { return }
        join.head_tick[peer] = int(i32(endian.unchecked_get_u32le(body[0:])))
        join.head[peer] = endian.unchecked_get_u64le(body[4:])
        join.heads_in |= 1 << uint(peer)
    case KIND_OFFER:
        if join.state != .ASKING || peer != join.peer || len(body) != 24 { return }
        join.info = {tick = int(i32(endian.unchecked_get_u32le(body[0:]))), prev = endian.unchecked_get_u64le(body[4:]), head = endian.unchecked_get_u64le(body[12:])}
        if int(endian.unchecked_get_u32le(body[20:])) != len(join.world) {
            JoinFail(join, link, .WORLD, now_ms)
            return
        }
        bs.ResyncRecvInit(&join.receiver, join.world, JOIN_BLOCK, join.scratch)
        join.state = .RECEIVING
    case KIND_SYNC:
        if peer != join.peer { return }
        if join.serving {
            bs.ResyncSendRead(&join.sender, body)
        } else if join.state == .RECEIVING {
            if !JoinFlush(join, link, now_ms) { JoinFail(join, link, .ORDER, now_ms); return }
            length, ok := bs.ResyncRecvRead(&join.receiver, body, join.outbox[2:])
            if !ok { JoinFail(join, link, .WORLD, now_ms); return }
            if length > 0 { JoinQueue(join, link, peer, KIND_SYNC, length, now_ms) }
        }
    case KIND_INPUTS:
        JoinTryAccept(join, sync, link, now_ms)
        ROW :: size_of([Players]Input)
        ROWS :: (p2p.MAX_PAYLOAD - 8) / ROW
        #assert(ROWS > 0, "one row of inputs must fit a message")
        if join.state != .CATCHING || peer != join.peer || len(body) < 5 { return }
        first := int(i32(endian.unchecked_get_u32le(body[0:])))
        count := int(body[4])
        if count > ROWS || len(body) != 5 + count * ROW || first != join.inputs_after + 1 {
            JoinFail(join, link, .ORDER, now_ms)
            return
        }
        rows: [ROWS][Players]Input
        mem.copy(&rows[0], &body[5], count * ROW)
        sim.SyncJoinCatchUp(sync, first - 1, rows[:count])
        join.inputs_after = first - 1 + count
    case KIND_DONE:
        JoinTryAccept(join, sync, link, now_ms)
        if join.state != .CATCHING || peer != join.peer || len(body) != 4 { return }
        if int(i32(endian.unchecked_get_u32le(body))) != join.inputs_after {
            JoinFail(join, link, .ORDER, now_ms)
            return
        }
        for &net in nets { sim.SyncNetJoined(&net, join.inputs_after) }
        join.state = .DONE
    case KIND_REFUSE:
        if join.state == .ASKING && peer == join.peer { join.state, join.fault = .FAILED, .REFUSED }
    case KIND_CANCEL:
        if join.serving && peer == join.peer { join.serving, join.outbox_len = false, 0 }
    }
}

// The joiner: the world is whole and the referees agree, so the inputs after it may be taken. Also called before an INPUTS or DONE message is read: the last block of the world and the first inputs can arrive in one frame, before the update ran, and a message read while still RECEIVING was dropped for good (found under load by the watcher test of relay_link)
@(private)
JoinTryAccept :: proc(join: ^Join, sync: ^$S/sim.Sync($World, $Input, $Players, $Ring), link: ^p2p.Link, now_ms: i64) {
    if join.state != .RECEIVING { return }
    done, good := bs.ResyncRecvDone(&join.receiver)
    if !done { return }
    if !good { JoinFail(join, link, .WORLD, now_ms); return }
    if join.heads_in & join.referees != join.referees { return }
    agreed: u64 = join.info.head          // no referee reachable (a star): the donor is trusted, only its own chain is checked
    first := true
    for peer in 0 ..< p2p.MAX_PEERS {
        if join.referees & (u32(1) << uint(peer)) == 0 { continue }
        if join.head_tick[peer] != join.info.tick { JoinFail(join, link, .MOVED, now_ms); return }
        if first { agreed, first = join.head[peer], false } else if join.head[peer] != agreed { JoinFail(join, link, .DISAGREE, now_ms); return }
    }
    if !sim.SyncJoin(sync, join.info, (^World)(raw_data(join.world)), agreed) { JoinFail(join, link, .DISAGREE, now_ms); return }
    join.inputs_after = join.info.tick
    join.state = .CATCHING
}

// Once per frame (`SyncLinkPump` calls it): the joiner's asks and the check of the world, the donor's stream
JoinUpdate :: proc(join: ^Join, sync: ^$S/sim.Sync($World, $Input, $Players, $Ring), link: ^p2p.Link, now_ms: i64) {
    if !JoinFlush(join, link, now_ms) { return }
    if join.serving {
        if !join.offered {
            offer: [24]byte
            endian.unchecked_put_u32le(offer[0:], u32(i32(join.info.tick)))
            endian.unchecked_put_u64le(offer[4:], join.info.prev)
            endian.unchecked_put_u64le(offer[12:], join.info.head)
            endian.unchecked_put_u32le(offer[20:], u32(len(join.world)))
            copy(join.outbox[2:], offer[:])
            JoinQueue(join, link, join.peer, KIND_OFFER, len(offer), now_ms)
            join.offered = join.outbox_len == 0
            return
        }
        length := bs.ResyncSendNext(&join.sender, join.outbox[2:])
        if length > 0 {
            JoinQueue(join, link, join.peer, KIND_SYNC, length, now_ms)
        } else if bs.ResyncSendDone(&join.sender) {
            ROW :: size_of([Players]Input)
            ROWS :: (p2p.MAX_PAYLOAD - 8) / ROW
            rows: [ROWS][Players]Input
            count := 0
            if !join.closing { count = sim.SyncJoinInputs(sync, join.inputs_after, rows[:]) }
            if count > 0 {
                endian.unchecked_put_u32le(join.outbox[2:], u32(i32(join.inputs_after + 1)))
                join.outbox[6] = u8(count)
                mem.copy(&join.outbox[7], &rows[0], count * ROW)
                join.inputs_after += count
                join.closing = count < ROWS          // the donor goes on while it logs ticks: stop when a chunk is not full, the live packets carry the rest
                JoinQueue(join, link, join.peer, KIND_INPUTS, 5 + count * ROW, now_ms)
            } else {
                endian.unchecked_put_u32le(join.outbox[2:], u32(i32(join.inputs_after)))
                JoinQueue(join, link, join.peer, KIND_DONE, 4, now_ms)
                if join.outbox_len == 0 { join.serving = false }
            }
        }
        return
    }
    #partial switch join.state {
    case .ASKING, .RECEIVING:
        if now_ms >= join.next_ms {
            join.next_ms = now_ms + JOIN_RETRY_MS
            if join.state == .ASKING { JoinSendSmall(link, join.peer, KIND_ASK, {join.attempt}, now_ms) }
            for peer in 0 ..< p2p.MAX_PEERS {
                bit := u32(1) << uint(peer)
                if join.referees & bit != 0 && join.heads_in & bit == 0 { JoinSendSmall(link, peer, KIND_HEADQ, nil, now_ms) }
            }
        }
        JoinTryAccept(join, sync, link, now_ms)
    }
}

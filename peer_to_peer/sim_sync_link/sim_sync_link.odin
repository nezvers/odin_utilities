// `sim_sync` on a `p2p.Link`: one packet per tick to every connected peer over the unreliable path (a lost one is repaired by the next, see sim_sync_net.odin), and every
// message the link received goes to the `SyncNet` of its sender. The Link is for the simulation: a message that is not a sim_sync packet counts in `ignored` and is dropped.
// Mesh: every peer connects to every other and owns its own players; a star host that forwards the inputs of the others is not done.
// `nets` is indexed by the link's peer index; a peer whose net has no players (`their_mask` 0) is ignored.
package sim_sync_link

import p2p ".."
import sim "../sim_sync"

Pump :: struct {
    sent:    int,
    got:     int,
    ignored: int,
}

// What the game wants to know of the messages that are neither sim_sync packets nor join messages (its own reliable messages on the same Link): called while the pump reads
Other :: #type proc(user: rawptr, peer: int, message: []byte)

// Call once a tick after `SyncAdvance` (and after `LinkUpdate` of the frame): sends our packet to each peer, then reads what arrived. Run `SyncNetCheck` through the nets afterwards
// only if you want the desync answer in the same frame (`SyncNetRead` does it already for what arrived).
// `join` (optional, join.odin) also carries the late join messages; a joiner sends and reads no live packets until it is in step. A peer with no players of its own is a
// spectator: it gets our packets and sends only acknowledgements and hashes.
SyncLinkPump :: proc(sync: ^$S/sim.Sync($World, $Input, $Players, $Ring), link: ^p2p.Link, nets: []sim.SyncNet, now_ms: i64, join: ^Join = nil, other: Other = nil, user: rawptr = nil) -> (pump: Pump) {
    buffer: [p2p.MAX_PAYLOAD]byte
    joining := join != nil && JoinBusy(join)
    for &net, peer in nets {
        if joining || (net.their_mask == 0 && net.our_mask == 0) { continue }
        length := sim.SyncNetWrite(sync, &net, buffer[:])
        if length > 0 && p2p.LinkSend(link, peer, buffer[:length], false, now_ms) { pump.sent += 1 }
    }
    for {
        peer, length, ok := p2p.LinkReceive(link, buffer[:])
        if !ok { break }
        if peer < 0 || peer >= len(nets) || length == 0 {
            pump.ignored += 1
            continue
        }
        if buffer[0] == JOIN_MAGIC && join != nil {
            JoinHandle(join, sync, nets, link, peer, buffer[:length], now_ms)
            joining = JoinBusy(join)
            continue
        }
        if buffer[0] != sim.PACKET_MAGIC && buffer[0] != JOIN_MAGIC && other != nil {
            other(user, peer, buffer[:length])
            continue
        }
        if joining || (nets[peer].their_mask == 0 && nets[peer].our_mask == 0) || buffer[0] != sim.PACKET_MAGIC {
            pump.ignored += 1
            continue
        }
        if sim.SyncNetRead(sync, &nets[peer], buffer[:length]) { pump.got += 1 }
    }
    if join != nil { JoinUpdate(join, sync, link, now_ms) }
    return
}

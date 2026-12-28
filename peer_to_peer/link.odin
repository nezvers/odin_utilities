// A Link is one UDP socket that finds its public address with STUN, punches through NATs towards the peers whose codes it was
// given, and then carries messages: unreliable (fire and forget) or reliable (ordered, resent until acknowledged).
//
//   host:  LinkInit, LinkGatherBegin, (LinkUpdate until LinkGathered), LinkHost, LinkMakeInvite -> show the code,
//          LinkAcceptReply(pasted reply code) per guest
//   guest: LinkInit, LinkGatherBegin, (LinkUpdate until LinkGathered), LinkJoin(pasted invite), LinkMakeInvite -> show the reply
//   both:  every frame LinkUpdate, then LinkPollEvent / LinkReceive, LinkSend
//
// Memory: a Link is plain data with fixed capacities (peers, window, inbox, events). The caller places it (a global, a field,
// the heap once). Nothing is allocated per frame; failures are reported (send returns false when the window is full) instead of
// growing. Time is passed in (`now_ms`, see LinkNow) so tests can run a fake clock.
//
// Every packet after the header is sealed (XSalsa20-Poly1305, see nacl.odin) with a key made from the secret that only the invite
// carries, so the route (a free relay, a TURN server, the open internet) sees sizes and timing but nothing else, cannot forge a
// packet and cannot replay one. The key is per pair of ids and the packet counter in the nonce is checked against a window.
//
// Not covered, on purpose and stated in the README: the invite itself must reach the other person privately (a code in a public
// place gives the channel away), IPv4 only, and two peers behind symmetric NATs (or CGNAT on both sides) need a relay: DERP or TURN. (A random-port symmetric NAT against a port restricted one is punched by the birthday method of birthday.odin.)
// The Link tells (`link.nat`) so the program can say why a connection failed.
package p2p

import "core:crypto"
import "core:crypto/sha2"
import "core:mem"
import "core:net"
import "core:time"
import "repair"

MAX_PEERS :: 8
// Repair packets (repair/): a random linear combination of the newest unacknowledged reliable messages, sent in proportion to the loss measured towards the peer, so a lost message
// comes back with the next repair and not after a resend timer. Needs both ends to switch `LinkConfig.repairs` on (the PUNCH says so) and costs a decoder (about 0.45 MB) in each peer:
// `-define:P2P_REPAIRS=false` takes it out of the build.
REPAIRS :: #config(P2P_REPAIRS, true)
REPAIR_COVER :: repair.COVER_MAX     // messages one repair covers (also what keeps the import in a build without repairs)
PUNCH_REPAIRS :: u8(1)              // the first byte of the body of a PUNCH and PUNCH_ACK: this end decodes repairs
REPAIR_SHARE :: f32(0.1)            // repair bytes allowed per byte of reliable data sent ...
REPAIR_ALLOWANCE_PER_MS :: f32(12) // ... plus this many bytes a millisecond (12 kB/s: a game's small messages), banked up to REPAIR_ALLOWANCE_BYTES
REPAIR_ALLOWANCE_BYTES :: f32(8 * 1024)
REPAIR_SMALL_BYTES :: 300           // messages that average more than this are bulk data: no repairs
REPAIR_HOLD_MS :: 1500              // repairs rest this long after the round trip showed a queue filling (a full line)
REPAIR_LOSS_MS :: 500               // how often the loss towards a peer is looked at for the repair rate
MAX_PAYLOAD :: 1000                 // bytes of one message, keeps a datagram under the usual 1200 byte safe size
WINDOW :: #config(P2P_WINDOW, 256)                       // reliable messages in flight per peer, a power of two (sequence numbers wrap on it). Each costs a MAX_PAYLOAD buffer per peer in both directions (`-define:P2P_WINDOW=512` for lines above 2 MB/s with loss: the rate of a lossy line is bound by this window, 512 doubles it and doubles the memory of a Link)
MASK_BYTES_MAX :: (WINDOW + 6) / 8  // a bit for each message of the window beyond the next one expected
ACK_MAX :: 2 + 1 + MASK_BYTES_MAX   // next sequence expected, how many mask bytes follow (none when nothing is missing before something that arrived), the mask
PACKET_EXTRA :: 2 + ACK_MAX + 2     // the most a kind puts before its message: sequence, acknowledgement, `after`
ENTRY_HEADER :: 2 + 2 + 2           // before each message of DATA_REPEATED: sequence, `after`, length
LANES :: 4                          // reliable messages stay in order within a lane only: a loss in one does not hold back the others
FIRST_LANE_SLOTS :: 16              // of the window, kept free for lane 0 (the game), so bulk data on another lane cannot take it all ...
FIRST_LANE_BYTES :: 4 * 1024        // ... and this much above the limit of unacknowledged bytes
AFTER_MASK :: u16(0x3FFF)           // `after`: how many sequences back the previous message of the same lane is, 0 = nothing to wait for
REPEAT_MESSAGES :: 2                // a new reliable message also carries up to this many older ones that are not acknowledged yet ...
REPEAT_BYTES :: 300                 // ... when all of them together stay this small: a lost packet is then covered by the next one, with no resend to wait for
FLIGHT_START :: 16 * 1024           // reliable bytes that may be unacknowledged at first: bulk data must not pile up in the buffer of a slow line ...
FLIGHT_MIN :: 4 * 1024              // ... it shrinks down to this while the round trip is well above the best one seen (a queue is building) ...
FLIGHT_MAX :: WINDOW * MAX_PAYLOAD  // ... and grows up to this while it is used and the round trip stays low. Random loss does not shrink it, and a game's small messages stay far below.
FLIGHT_RELAY_MAX :: min(64 * 1024, FLIGHT_MAX)  // through a relay: free servers with short queues, not for bulk data
INBOX :: WINDOW                     // received messages waiting for LinkReceive: a program that reads once a frame must not become the limit
REPLAY_BITS :: 4096                 // packet counters remembered behind the newest: a whole window may arrive shuffled, and what is older is refused
SOCKET_BUFFER :: 2 * 1024 * 1024    // asked of the system for the UDP sockets, as room for a window arriving while the program is busy (a precaution: on loopback 64 KB lost nothing)
// at most 512: the acknowledgement mask goes in front of a full message, and both must fit in a WebRTC datagram
#assert(WINDOW >= 64 && WINDOW <= 512 && WINDOW & (WINDOW - 1) == 0)
EVENTS :: 32
PACKET_MAGIC :: u8(0xD7)            // STUN messages start with 0x00..0x3F, so the two never get mixed up
PACKET_HEADER :: 10                 // magic, kind, session tag (u32), id of the sender (u32)
PACKET_CRYPTO :: 8 + 1 + BOX_AUTH_SIZE     // counter (u64), kind inside the seal, authenticator: what sealing adds after the header
PUNCH_INTERVAL_MS :: 200
PUNCH_TIMEOUT_MS :: 20000
RESEND_FIRST_MS :: 250              // resend timeout until a round trip was measured
RESEND_MIN_MS :: 40
RESEND_MAX_MS :: 1000
STALL_MS :: 6000                    // reliable messages waiting this long without any acknowledgement: the peer is lost
KEEPALIVE_MS :: 1000                // also keeps the NAT mapping open
SILENCE_MS :: 8000
GATHER_RETRY_MS :: 500
GATHER_TIMEOUT_MS :: 2500
DATAGRAMS_PER_UPDATE :: 256
STUN_MAX_SERVERS :: len(STUN_SERVERS)
FILTER_STEP_MS :: 250
FILTER_PHASE_MS :: 1000
SPRAY_PORTS :: 32                   // ports guessed per punch round towards a peer behind a symmetric NAT

PacketKind :: enum u8 {
    PUNCH = 1,                      // "I am here"
    PUNCH_ACK,                      // answer to a PUNCH
    DATA,                           // unreliable message
    DATA_RELIABLE,                  // seq u16, acknowledgement (see ACK_MAX), after u16, message
    ACK,                            // acknowledgement (also the keepalive)
    CLOSE,
    SIGNAL,                         // an invite sent through the DERP relay (see derp_link.odin)
    WHO,                            // "is there a host of this channel?" to the channel key at the relay (no session yet, no tag)
    HERE,                           // the host's answer: its short invite
    PROBE,                          // seq u32: a ping for the statistics (netstats.odin)
    PROBE_ACK,                      // seq u32, packets opened u32
    DATA_REPEATED,                  // acknowledgement, then reliable messages, each: seq u16, after u16, length u16, bytes
    DATA_PACKED,                    // unreliable messages, each: length u16, bytes
    RTC,                            // a piece of a direct channel's description, through the relay (rtc.odin); ignored without a driver
    REPAIR,                         // a repair of reliable messages (repair/): ignored by a peer that does not know it
}

// How the NAT chooses the public port of a socket (RFC 4787 mapping behavior), measured by asking several STUN servers.
NatMapping :: enum u8 {
    UNKNOWN,                        // fewer than two servers answered
    INDEPENDENT,                    // same public port towards every server: the address in the code is what the peer hits
    DEPENDENT,                      // a new public port per destination (symmetric NAT): the peer has to guess it
}

// Who may send to the public port (filtering behavior), measured with a STUN server that can answer from another address.
NatFiltering :: enum u8 {
    UNKNOWN,
    OPEN,                           // anybody (full cone)
    ADDRESS,                        // only addresses we sent to
    PORT,                           // only the exact address and port we sent to
}

FilterState :: enum {
    IDLE,
    BOTH,                           // asking for an answer from another address and port
    PORT_ONLY,                      // asking for an answer from another port
    DONE,
}

GatherState :: enum {
    IDLE,
    RUNNING,
    DONE,
}

PeerState :: enum {
    EMPTY,
    PUNCHING,
    CONNECTED,
    FAILED,                         // never answered (see link.nat for the likely reason)
    LOST,                           // was connected, went silent or closed
}

LinkRole :: enum {
    NONE,
    HOST,
    GUEST,
}

LinkEventKind :: enum {
    GATHERED,
    PEER_CONNECTED,
    PEER_FAILED,
    PEER_LOST,
    NAT_MEASURED,                   // the filtering test finished (it runs after GATHERED)
    RELAY_READY,                    // the TURN server gave a relayed address (now a candidate)
    RELAY_FAILED,                   // wrong credentials, no answer, quota: link.turn.failure says why
    DERP_READY,                     // the DERP relay connection is up (codes made from now on carry it)
    DERP_FAILED,                    // link.derp.failure says why (and link.derp.failure_kind, DerpAdvice(kind) what to do)
    DERP_SWITCHED,                  // the relay stayed down and the link moved to another one (link.derp.server): codes made before name the old one
    DERP_LOST,                      // a working relay connection ended: it is reconnected by itself (DERP_READY comes again)
    DERP_HOST_FOUND,                // LinkDerpFind got an answer: link.derp.found is the host's invite, LinkJoin it
    BIG_RECEIVED,                   // a large message is complete, see big.odin
    BIG_SENT,                       // the large message given to LinkBigSend has arrived
    BIG_REFUSED,                    // one arrived that did not fit the buffer of LinkBigReceiveInto
}

LinkEvent :: struct {
    kind: LinkEventKind,
    peer: int,
    goodbye: bool,                  // PEER_LOST: the peer said it is leaving (LinkClose, LinkDisconnect), not a silence or a stalled line: it will not be back by itself
}

LinkConfig :: struct {
    port: u16,                      // local UDP port, 0 = any
    include_loopback: bool,         // also offer 127.0.0.1 (two programs on one computer, tests)
    // Bind only 127.0.0.1 and offer only that address: no IPv6 socket, no address of a network card. For tests and two programs on one computer.
    // A socket on all interfaces makes Windows ask the person whether the program may use the private and public network (once per exe path,
    // and a test program has a new path every run); one on the loopback address never does.
    loopback_only: bool,
    // Put only the mailbox address in the code (when a mailbox is set, mailbox_link.odin): every datagram goes through the notes of the room, no
    // other address of this computer is offered. For tests of that path, and for a member that wants no direct contact.
    mailbox_only: bool,
    // Offer exactly these local addresses instead of the ones found on the network cards (a program that knows better, a
    // simulated network). Zero count = look at the network cards.
    local_addresses: [MAX_CANDIDATES]net.IP4_Address,
    local_address_count: int,
    // Put only the TURN relayed address in the code (once the relay is ready): the peer never learns this computer's own
    // addresses, and the whole conversation goes through the relay. For privacy, and for testing a relay end to end.
    relay_only: bool,
    no_webrtc: bool,                // no direct channel with web pages: they stay on the relay and never learn our address
    no_ipv6: bool,                  // do not open the IPv6 socket
    // An IPv6 address to offer instead of the one found on the network cards (simulated network, tests).
    local_v6: net.IP6_Address,
    local_v6_set: bool,
    // DERP relay identity: random unless set (a fixed key makes a fixed address there, which is what a rendezvous by name needs).
    derp_private: BoxKey,
    derp_private_set: bool,
    // A second secret that is NOT in the code (zero = none): packets open only for who has the code AND this. The code is carried around
    // by people and programs, so a program that must keep out whoever got hold of it puts a password's key here.
    key: [32]byte,
    // The host of a named channel (DerpChannelKey): it hands its code, secret and all, to whoever asks for it at the relay. Never set
    // it for a host whose code is passed around by people: the relay itself could ask.
    discoverable: bool,
    // Offer only the DERP relay (no addresses): everything goes through it. For privacy and for testing the relay end to end.
    derp_only: bool,
    pack: bool,                     // LinkSend only collects; LinkFlush (call it after the sends of a frame) puts them into as few datagrams as fit. LinkUpdate flushes too, a frame later.
    repair_limit: int,              // bytes a second all peers together may be sent in repair packets, 0 = no limit beyond each peer's own share (a host with many peers: eight peers at their own allowance are 96 kB/s)
    repairs: bool,                  // send and decode repair packets when the peer does too (see REPAIRS); switches the probes on, the loss they measure sets the rate
    no_repeat: bool,                // do not send copies of unacknowledged reliable messages along with new ones (see REPEAT_MESSAGES): less traffic, a loss costs a round trip
    derp_no_failover: bool,         // stay on the relay that was chosen however long it is down (a relay in the list is otherwise replaced after DERP_FAILOVER_MS)
}

// Where datagrams go in and out. The default is the UDP socket; a program (or a test with a simulated network) can put its own
// underneath: `send` fires and forgets, `receive` returns false when nothing is waiting.
Transport :: struct {
    user: rawptr,
    send: proc(user: rawptr, to: net.Endpoint, data: []byte),
    receive: proc(user: rawptr, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool),
    // Optional, for birthday punching (birthday.odin): more sockets of the same host, each with its own public mapping. Without them the
    // transport takes no part in it.
    extra_open: proc(user: rawptr, index: int) -> bool,
    extra_close: proc(user: rawptr, index: int),
    extra_send: proc(user: rawptr, index: int, to: net.Endpoint, data: []byte),
    extra_receive: proc(user: rawptr, index: int, buffer: []byte) -> (length: int, from: net.Endpoint, ok: bool),
}

Message :: struct {
    peer: u8,
    length: u16,
    data: [MAX_PAYLOAD]byte,
}

when REPAIRS {
    PeerRepair :: struct {
        decoder: repair.Decoder,
        scratch: [repair.COVER_MAX][2 + MAX_PAYLOAD]byte,       // the symbols of the messages a repair covers
    }
} else {
    PeerRepair :: struct {}
}

Peer :: struct {
    state: PeerState,
    id: u32,                        // from its invite
    name: [NAME_MAX]byte,
    name_len: int,
    candidates: [MAX_CANDIDATES]net.Endpoint,
    candidate_count: int,
    endpoint: net.Endpoint,         // where it really answered from, set when connected
    via_relay: bool,                // the packets from it arrive through a relay (our TURN allocation or DERP), so they are answered through it
    has_derp: bool,                 // it told us its key at the DERP relay we are connected to
    derp_key: BoxKey,
    signal_ms: i64,                 // last time a guest sent its reply through the relay
    upgrade_ms: i64,                // last time a connection through a relay tried the direct path
    mailbox_ms: i64,                // last punch sent to its mailbox address (they are slow and few, see MAILBOX_PUNCH_MS)
    nat_mapping: NatMapping,        // from its code: how to reach it
    nat_filtering: NatFiltering,
    port_delta: int,                // public port step of its NAT between destinations (0 = unknown)
    last_port: int,                 // the last public port its NAT handed out while it gathered
    punch_start_ms: i64,
    punch_last_ms: i64,
    rx_ms: i64,
    tx_ms: i64,

    // reliable channel (selective repeat): both windows are indexed by sequence % WINDOW
    send_next: u16,                 // sequence of the next new message
    send_base: u16,                 // oldest message not yet acknowledged
    send_count: int,                // messages in flight (base .. base + count)
    send_progress_ms: i64,          // last time an acknowledgement told something new
    send_length: [WINDOW]u16,
    send_data: [WINDOW][MAX_PAYLOAD]byte,
    send_after: [WINDOW]u16,        // see AFTER_MASK, PIECE
    send_unsent: int,               // the newest messages of the window that have not gone out yet (LinkConfig.pack)
    pack_data: [MAX_PAYLOAD]byte,   // unreliable messages waiting to go out together: length u16, bytes, ...
    pack_length: int,
    big: BigState,
    lane_last: [LANES]u32,          // 1 + the sequence of the newest message of each lane, 0 = none yet
    send_acked: [WINDOW]bool,       // the peer has this one already but an older one is still missing
    send_last_ms: [WINDOW]i64,      // last (re)send
    send_attempts: [WINDOW]u8,      // resends so far; 0 means the round trip of its acknowledgement is a clean sample
    send_order: [WINDOW]u64,        // the packet counter of the last (re)send: which of two went out first
    acked_order: u64,               // the highest of those that was acknowledged: anything sent before it and still missing is probably lost
    rtt_ms: f32,                    // smoothed round trip, 0 = not measured
    rtt_var_ms: f32,                // and how much it varies
    rtt_best_ms: f32,               // the lowest seen on this path
    rtt_fresh: bool,                // measured again since the flight limit was last adjusted
    resend_backoff: u8,             // times the resend timer doubled since the last measurement (see PeerTimedOut)
    resend_backoff_ms: i64,
    flight_bytes: int,              // reliable bytes sent and not acknowledged
    flight_limit: int,              // see FLIGHT_START
    flight_full: bool,              // the limit refused a message since it was last looked at
    flight_checked_ms: i64,
    recv_next: u16,                 // sequence expected from the peer: everything before it was delivered
    recv_have: [WINDOW]bool,        // arrived at or ahead of recv_next
    recv_done: [WINDOW]bool,        // and already handed over, because nothing of its lane was missing before it
    recv_after: [WINDOW]u16,
    recv_length: [WINDOW]u16,
    recv_data: [WINDOW][MAX_PAYLOAD]byte,
    ack_due: bool,

    rx_packets: u64,
    tx_packets: u64,
    resent: u64,

    key: BoxKey,                    // seals the packets with this peer, see PeerKeyMake
    send_counter: u64,              // next nonce counter, starts at a random value so a restarted peer never repeats a nonce
    recv_top: u64,                  // the highest counter that opened
    recv_seen: [REPLAY_BITS / 64]u64,       // bit counter % REPLAY_BITS: opened already (replay window, behind recv_top)
    recv_any: bool,
    rejected: u64,                  // packets that did not open: forged, damaged or sealed for another session
    meter: PeerMeter,               // ping and loss figures, see netstats.odin
    repair_ok: bool,                // both ends decode repairs: they are sent and used
    repair_credit: f32,             // repairs owed for the messages sent
    repair_rate: f32,               // repairs per message, from the loss
    repair_rate_ms: i64,
    repair_seed: u16,
    repair_interval_ms: f32,        // average time between reliable messages
    repair_bytes: int,              // and their bytes
    repair_count: int,              // reliable messages sent since the rate was last looked at
    repair_bucket: f32,             // bytes the repairs may cost now (see PeerRepairSend)
    repair_bucket_ms: i64,
    repair_hold_ms: i64,            // no repairs before this time (the line is full)
    repairs_sent: u64,
    repairs_used: u64,              // messages that came back through a repair
    repair: PeerRepair,
}

Link :: struct {
    socket: net.UDP_Socket,
    socket6: net.UDP_Socket,        // IPv6, when the computer has it: with a global address on both sides there is no NAT at all
    has_v6: bool,
    local_port6: int,
    transport: Transport,           // nil procs: the socket is used
    open: bool,
    config: LinkConfig,
    role: LinkRole,
    id: u32,                        // identifies this link in punch packets
    session: u64,
    secret: [SECRET_SIZE]byte,      // the host makes it, the invite hands it on
    tag: u32,                       // session as sent in every packet
    name: [NAME_MAX]byte,
    name_len: int,
    local_port: int,

    // candidates this link can be reached at, what goes into its code
    candidates: [MAX_CANDIDATES]net.Endpoint,
    candidate_count: int,

    gather: GatherState,
    gather_start_ms: i64,
    gather_sent_ms: i64,
    stun_servers: [STUN_MAX_SERVERS]net.Endpoint,
    stun_txid: [STUN_MAX_SERVERS]StunTxId,
    stun_mapped: [STUN_MAX_SERVERS]net.Endpoint,    // what each server saw
    stun_answered: [STUN_MAX_SERVERS]bool,
    stun_other: [STUN_MAX_SERVERS]net.Endpoint,     // its second address, when it has one
    stun_has_other: [STUN_MAX_SERVERS]bool,
    stun_count: int,
    nat_mapping: NatMapping,
    nat_filtering: NatFiltering,
    nat_port_delta: int,            // how much the public port grows per new destination, 0 = no pattern seen
    nat_last_port: int,             // the last port allocated while gathering, the next one is probably last + delta
    portmap: ^PortMapState,         // set by LinkPortMap, given back by LinkClose
    turn: TurnClient,               // see LinkTurnBegin
    derp: DerpPath,                 // see LinkDerpBegin
    rtc: Rtc,                       // direct channels beside the relay, rtc.odin
    mailbox: LinkMailbox,           // a path through notes of a rendezvous room, see mailbox_link.odin
    birthday: Birthday,             // see birthday.odin
    rx_socket: int,                 // while a datagram of an extra socket is handled: its index + 1
    extra_sockets: [BIRTHDAY_SOCKETS]net.UDP_Socket,
    filter_state: FilterState,
    filter_server: int,
    filter_txid: StunTxId,
    filter_sent_ms: i64,
    filter_phase_ms: i64,

    peers: [MAX_PEERS]Peer,
    big_into: [MAX_PEERS][]byte,    // see LinkBigReceiveInto
    inbox: [INBOX]Message,
    inbox_head: int,
    inbox_count: int,
    events: [EVENTS]LinkEvent,
    event_head: int,
    event_count: int,

    // test hook: drop this percent of the received datagrams (pseudo random, so a pattern cannot line up with the resends)
    drop_percent: int,
    drop_state: u32,
    // test hook: damage this percent of the received datagrams (a flipped byte, a flipped bit in the header, a cut, or delivered twice); `corrupted` counts them
    corrupt_percent: int,
    corrupt_state: u32,
    corrupted: u64,
    repair_bucket: f32,             // what is left of config.repair_limit
    repair_bucket_ms: i64,
    probe_interval_ms: int,         // 0: no probes are sent, see LinkProbeSet
    datagram: [max(PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + MAX_PAYLOAD + TURN_OVERHEAD + 16, 1500)]byte,
}

// Milliseconds on a monotonic clock, what LinkUpdate wants.
LinkNow :: proc() -> i64 {
    return i64(time.duration_milliseconds(time.tick_since(LINK_EPOCH)))
}

@(private)
LINK_EPOCH: time.Tick = time.tick_now()

// ============================================================ setup

// A link over your own transport instead of a socket. `local_port` is the port the transport delivers for.
LinkInitTransport :: proc(link: ^Link, transport: Transport, local_port: int, config: LinkConfig = {}) -> bool {
    assert(transport.send != nil && transport.receive != nil)
    LinkClear(link)
    link.config, link.transport, link.open = config, transport, true
    link.local_port, link.local_port6, link.has_v6 = local_port, local_port, config.local_v6_set
    for link.id == 0 {
        crypto.rand_bytes((cast([^]byte)&link.id)[:size_of(link.id)])
    }
    return true
}

// Zeroed in place: `link^ = {...}` would first build the whole struct (about a megabyte) on the stack.
@(private)
LinkClear :: proc(link: ^Link) {
    mem.zero_item(link)
}

LinkClose :: proc(link: ^Link) {
    // the goodbyes first: closing the relay or a channel takes the way they travel with it
    if link.open {
        for &peer, slot in link.peers {
            if peer.state != .CONNECTED {
                continue
            }
            LinkSendPacket(link, &peer, peer.endpoint, .CLOSE, nil, nil, peer.via_relay)
            // the channel drops what it has not sent when it closes, so it is said through the relay too
            if peer.has_derp && peer.endpoint == RtcEndpoint(slot) {
                LinkSendPacket(link, &peer, DerpEndpoint(slot), .CLOSE, nil, nil, true)
            }
        }
    }
    LinkRtcClose(link)
    LinkDerpClose(link)
    LinkBirthdayClose(link)
    if !link.open {
        return
    }
    LinkPlatformClose(link)
    link.open = false
}

@(private)
LinkSendRaw :: proc(link: ^Link, to: net.Endpoint, data: []byte) {
    if IsMailboxEndpoint(to) {
        LinkMailboxSend(link, to, data)
        return
    }
    if link.birthday.open_count > 0 {
        if socket, routed := BirthdayRouteFind(&link.birthday, to); routed {
            LinkExtraSend(link, socket, to, data)
            return
        }
    }
    if slot, is_derp := DerpEndpointSlot(to); is_derp {
        LinkDerpSend(link, slot, data)
        return
    }
    if slot, is_rtc := RtcEndpointSlot(to); is_rtc {
        LinkRtcSend(link, slot, data)
        return
    }
    if link.transport.send != nil {
        link.transport.send(link.transport.user, to, data)
        return
    }
    LinkSocketSend(link, to, data)
}

// 0 = nothing waiting, otherwise the length; a receive error that is not "would block" reads as an empty datagram of length -1
// so the caller keeps reading (Windows reports an ICMP port unreachable from an earlier send as a receive error).
@(private)
LinkReadRaw :: proc(link: ^Link) -> (length: int, from: net.Endpoint) {
    if link.transport.receive != nil {
        ok: bool
        length, from, ok = link.transport.receive(link.transport.user, link.datagram[:])
        return length if ok else 0, from
    }
    return LinkSocketRead(link)
}

// Adds an address this link can be reached at. Gathering calls it for what it finds; call it yourself to add one by hand
// (a forwarded port, a test). Duplicates are ignored.
LinkAddCandidate :: proc(link: ^Link, endpoint: net.Endpoint) -> bool {
    if _, is_v6 := endpoint.address.(net.IP6_Address); is_v6 {
        // codes stay short: one IPv6 address is enough, it is global (no NAT) so any one reaches
        for i in 0 ..< link.candidate_count {
            if _, other_v6 := link.candidates[i].address.(net.IP6_Address); other_v6 {
                return false
            }
        }
    }
    for i in 0 ..< link.candidate_count {
        if link.candidates[i] == endpoint {
            return false
        }
    }
    if link.candidate_count >= LinkCandidateRoom(link, endpoint) {
        return false
    }
    link.candidates[link.candidate_count] = endpoint
    link.candidate_count += 1
    return true
}

// Starts finding the addresses: the public one from every STUN server (all asked from the game socket) and the local network
// ones. With no servers only the local ones are found, which is enough on one LAN. LinkUpdate finishes it (GATHERED event).
// The interface list is read through the temp allocator once, here.
LinkGatherBegin :: proc(link: ^Link, servers: []net.Endpoint, now_ms: i64) {
    assert(link.open)
    link.candidate_count = 0
    link.stun_count = min(len(servers), STUN_MAX_SERVERS)
    for i in 0 ..< link.stun_count {
        link.stun_servers[i] = servers[i]
        link.stun_answered[i] = false
        link.stun_has_other[i] = false
        crypto.rand_bytes(link.stun_txid[i][:])
    }
    link.nat_mapping = .UNKNOWN
    link.nat_filtering = .UNKNOWN
    link.filter_state = .IDLE
    link.gather = .RUNNING
    link.gather_start_ms = now_ms
    link.gather_sent_ms = now_ms - GATHER_RETRY_MS
    LinkGatherLocal(link)
    LinkGatherSend(link, now_ms)
    if link.stun_count == 0 {
        LinkGatherFinish(link, now_ms)
    }
}

LinkGathered :: proc(link: ^Link) -> bool {
    return link.gather == .DONE && link.turn.phase != .ALLOCATING && !(link.derp.state == .CONNECTING && !link.derp.reconnecting)
}

@(private)
LinkGatherLocal :: proc(link: ^Link) {
    if link.config.local_address_count > 0 {
        for i in 0 ..< link.config.local_address_count {
            LinkAddCandidate(link, {address = link.config.local_addresses[i], port = link.local_port})
        }
        if link.config.local_v6_set {
            LinkAddCandidate(link, {address = link.config.local_v6, port = link.local_port6})
        }
        return
    }
    if link.config.loopback_only {
        LinkAddCandidate(link, {address = net.IP4_Loopback, port = link.local_port})
        return
    }
    LinkGatherInterfaces(link)
    if link.config.include_loopback {
        LinkAddCandidate(link, {address = net.IP4_Loopback, port = link.local_port})
        if link.has_v6 {
            LinkAddCandidate(link, {address = net.IP6_Loopback, port = link.local_port6})
        }
    }
}

@(private)
LinkGatherSend :: proc(link: ^Link, now_ms: i64) {
    request: [STUN_HEADER_SIZE + 8]byte
    for i in 0 ..< link.stun_count {
        if !link.stun_answered[i] {
            length: int = StunBuildRequest(request[:], link.stun_txid[i])
            LinkSendRaw(link, link.stun_servers[i], request[:length])
        }
    }
    link.gather_sent_ms = now_ms
}

// An answer from a STUN server: to the gathering, or to the filtering test.
@(private)
LinkStunAnswer :: proc(link: ^Link, from: net.Endpoint, data: []byte, now_ms: i64) {
    if link.filter_state == .BOTH || link.filter_state == .PORT_ONLY {
        if _, ok := StunParseResult(data, link.filter_txid); ok {
            // an answer that came from another address than the one we asked got through the NAT: it let a stranger in
            if from != link.stun_servers[link.filter_server] {
                link.nat_filtering = .OPEN if link.filter_state == .BOTH else .ADDRESS
                LinkFilterFinish(link)
            }
            return
        }
    }
    for i in 0 ..< link.stun_count {
        if from != link.stun_servers[i] || link.stun_answered[i] {
            continue
        }
        result, ok := StunParseResult(data, link.stun_txid[i])
        if !ok {
            return
        }
        link.stun_answered[i] = true
        link.stun_mapped[i] = result.mapped
        link.stun_has_other[i] = result.has_other
        link.stun_other[i] = result.other
        LinkAddCandidateFirst(link, result.mapped)
        answered: int
        for k in 0 ..< link.stun_count {
            answered += int(link.stun_answered[k])
        }
        if answered == link.stun_count {
            LinkGatherFinish(link, now_ms)
        }
        return
    }
}

// The public address goes first: it is the one that works from another network. A full list drops its last entry.
@(private)
LinkAddCandidateFirst :: proc(link: ^Link, endpoint: net.Endpoint) {
    end: int = link.candidate_count
    for i in 0 ..< link.candidate_count {
        if link.candidates[i] == endpoint {
            end = i
            break
        }
    }
    if end == link.candidate_count {
        room: int = LinkCandidateRoom(link, endpoint)
        if link.candidate_count < room {
            link.candidate_count += 1
        } else {
            end = room - 1
        }
    }
    for j := end; j > 0; j -= 1 {
        link.candidates[j] = link.candidates[j - 1]
    }
    link.candidates[0] = endpoint
}

// A routable address: not private, not loopback, not link local, not 0.0.0.0. A STUN server that announces anything else as
// its second address is misconfigured and its CHANGE-REQUEST answers can never arrive.
IsPublicAddress :: proc(address: net.Address) -> bool {
    if address6, is_v6 := address.(net.IP6_Address); is_v6 {
        // global unicast, 2000::/3
        return u16(address6[0]) & 0xE000 == 0x2000
    }
    ip, is_ip4 := address.(net.IP4_Address)
    if !is_ip4 {
        return false
    }
    switch {
    case ip[0] == 0, ip[0] == 10, ip[0] == 127, ip[0] >= 224:
        return false
    case ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31, ip[0] == 192 && ip[1] == 168, ip[0] == 169 && ip[1] == 254:
        return false
    case ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127:     // carrier grade NAT range
        return false
    }
    return true
}

@(private)
LinkGatherFinish :: proc(link: ^Link, now_ms: i64) {
    if link.gather == .DONE {
        return
    }
    link.gather = .DONE
    LinkMailboxCandidate(link)
    LinkMeasureMapping(link)
    LinkPushEvent(link, {kind = .GATHERED})
    LinkFilterBegin(link, now_ms)
}

// Mapping behavior from the servers that agree on our public address (one that saw another address, a misconfigured server
// behind a NAT of its own, tells nothing about ours). Same port everywhere = independent. Different ports = dependent, and if
// the step between them is constant the next port can be predicted, which is what the peer uses to guess it.
@(private)
LinkMeasureMapping :: proc(link: ^Link) {
    link.nat_mapping = .UNKNOWN
    link.nat_port_delta = 0
    link.nat_last_port = 0
    // the address most servers saw
    majority: net.Address
    best: int
    for i in 0 ..< link.stun_count {
        count: int
        for j in 0 ..< link.stun_count {
            count += int(link.stun_answered[i] && link.stun_answered[j] && link.stun_mapped[i].address == link.stun_mapped[j].address)
        }
        if count > best {
            best = count
            majority = link.stun_mapped[i].address
        }
    }
    ports: [STUN_MAX_SERVERS]int
    count: int
    for i in 0 ..< link.stun_count {
        if link.stun_answered[i] && link.stun_mapped[i].address == majority {
            ports[count] = link.stun_mapped[i].port
            count += 1
        }
    }
    if count < 2 {
        return
    }
    link.nat_last_port = ports[count - 1]
    link.nat_mapping = .INDEPENDENT
    delta: int = ports[1] - ports[0]
    constant: bool = true
    for i in 1 ..< count {
        if ports[i] != ports[0] {
            link.nat_mapping = .DEPENDENT
        }
        constant &&= ports[i] - ports[i - 1] == delta
    }
    if link.nat_mapping == .DEPENDENT {
        // the requests left in server order, so the ports are in allocation order
        link.nat_port_delta = delta if constant && delta != 0 && abs(delta) <= SPRAY_PORTS else 0
        LinkKeepOnePublicCandidate(link, majority)
    }
}

// With a symmetric NAT every server saw another port: only the last one is next to the port the peer will get, the others
// would just waste candidate slots and punch packets.
@(private)
LinkKeepOnePublicCandidate :: proc(link: ^Link, address: net.Address) {
    kept: int
    for i in 0 ..< link.candidate_count {
        endpoint: net.Endpoint = link.candidates[i]
        is_stun_port: bool
        for k in 0 ..< link.stun_count {
            is_stun_port ||= link.stun_answered[k] && link.stun_mapped[k] == endpoint
        }
        if is_stun_port && endpoint != (net.Endpoint{address = address, port = link.nat_last_port}) {
            continue
        }
        link.candidates[kept] = endpoint
        kept += 1
    }
    link.candidate_count = kept
}

// The filtering test needs a server with a second public address (RFC 5780). It asks for an answer from another IP and port,
// then from another port: what gets through says how open the NAT is.
@(private)
LinkFilterBegin :: proc(link: ^Link, now_ms: i64) {
    link.filter_state = .DONE
    for i in 0 ..< link.stun_count {
        if link.stun_answered[i] && link.stun_has_other[i] && IsPublicAddress(link.stun_other[i].address) {
            link.filter_server = i
            link.filter_state = .BOTH
            link.filter_phase_ms = now_ms
            link.filter_sent_ms = now_ms - FILTER_STEP_MS
            crypto.rand_bytes(link.filter_txid[:])
            return
        }
    }
}

@(private)
LinkFilterFinish :: proc(link: ^Link) {
    link.filter_state = .DONE
    LinkPushEvent(link, {kind = .NAT_MEASURED})
}

@(private)
LinkFilterUpdate :: proc(link: ^Link, now_ms: i64) {
    if link.filter_state != .BOTH && link.filter_state != .PORT_ONLY {
        return
    }
    if now_ms - link.filter_phase_ms >= FILTER_PHASE_MS {
        if link.filter_state == .BOTH {
            link.filter_state = .PORT_ONLY
            link.filter_phase_ms = now_ms
            link.filter_sent_ms = now_ms - FILTER_STEP_MS
            crypto.rand_bytes(link.filter_txid[:])
        } else {
            // nothing came from another address or port: only the exact address we sent to may answer
            link.nat_filtering = .PORT
            LinkFilterFinish(link)
        }
        return
    }
    if now_ms - link.filter_sent_ms >= FILTER_STEP_MS {
        link.filter_sent_ms = now_ms
        request: [STUN_HEADER_SIZE + 8]byte
        change: u32 = STUN_CHANGE_IP | STUN_CHANGE_PORT if link.filter_state == .BOTH else STUN_CHANGE_PORT
        length: int = StunBuildRequest(request[:], link.filter_txid, change)
        LinkSendRaw(link, link.stun_servers[link.filter_server], request[:length])
    }
}

// ============================================================ session

// This link makes the session: a random id that every packet carries, and the invites it hands out.
LinkHost :: proc(link: ^Link, name: string) {
    assert(link.open && link.role == .NONE)
    link.role = .HOST
    crypto.rand_bytes(link.secret[:])
    crypto.rand_bytes((cast([^]byte)&link.session)[:size_of(link.session)])
    link.tag = SessionTag(link.session)
    link.name_len = min(len(name), NAME_MAX)
    copy(link.name[:link.name_len], name)
}

// Joins the session of a pasted INVITE and starts punching towards the host (peer 0) at once: the host's NAT opens when the
// host answers to the reply, and both sides keep sending until one packet gets through.
LinkJoin :: proc(link: ^Link, invite: Invite, name: string, now_ms: i64) -> bool {
    assert(link.open && link.role == .NONE)
    if invite.kind != .INVITE {
        return false
    }
    link.role = .GUEST
    link.secret = invite.secret
    link.session = invite.session
    link.tag = SessionTag(link.session)
    link.name_len = min(len(name), NAME_MAX)
    copy(link.name[:link.name_len], name)
    PeerStart(link, 0, invite, now_ms)
    return true
}

// A guest whose punching timed out starts again (a person carries the reply code to the host by hand and that takes longer than PUNCH_TIMEOUT_MS: the guest keeps its
// candidates and keeps the NAT holes it opened fresh until the host has the reply). False when the peer is not a failed one.
LinkPeerRetry :: proc(link: ^Link, peer: int, now_ms: i64) -> bool {
    if peer < 0 || peer >= MAX_PEERS || link.peers[peer].state != .FAILED { return false }
    link.peers[peer].state = .PUNCHING
    link.peers[peer].punch_start_ms = now_ms
    link.peers[peer].punch_last_ms = now_ms - PUNCH_INTERVAL_MS
    return true
}

// The host adds the guest of a pasted REPLY. Returns its peer index. The same reply pasted twice gives the same peer.
LinkAcceptReply :: proc(link: ^Link, reply: Invite, now_ms: i64) -> (peer: int, ok: bool) {
    if link.role != .HOST || reply.kind != .REPLY || reply.session != link.session {
        return
    }
    free_slot: int = -1
    for i in 0 ..< MAX_PEERS {
        if link.peers[i].state != .EMPTY && link.peers[i].id == reply.id {
            return i, true
        }
        if free_slot < 0 && (link.peers[i].state == .EMPTY || link.peers[i].state == .FAILED || link.peers[i].state == .LOST) {
            free_slot = i
        }
    }
    if free_slot < 0 {
        return
    }
    mem.zero_item(&link.peers[free_slot])
    PeerStart(link, free_slot, reply, now_ms)
    return free_slot, true
}

// The code of this link: an INVITE for the host, a REPLY for a guest. Call it after the gathering is done.
LinkMakeInvite :: proc(link: ^Link, short: bool = false) -> (invite: Invite) {
    assert(link.role != .NONE)
    assert(!short || link.derp.state == .READY)
    invite.kind = .INVITE if link.role == .HOST else .REPLY
    invite.session = link.session
    invite.id = link.id
    if link.role == .HOST {
        invite.secret = link.secret
    }
    invite.name = link.name
    invite.name_len = link.name_len
    invite.nat_mapping = link.nat_mapping
    invite.nat_filtering = link.nat_filtering
    invite.port_delta = link.nat_port_delta
    invite.last_port = link.nat_last_port
    if link.derp.state == .READY {
        invite.derp_server = u8(link.derp.server)
        invite.derp_key = link.derp.public
        if link.derp.server == DERP_CUSTOM {
            invite.derp_host_length = link.derp.host_length
            copy(invite.derp_host[:], link.derp.host[:link.derp.host_length])
        }
    }
    for i in 0 ..< link.candidate_count {
        if short || link.config.derp_only && link.derp.state == .READY {
            break
        }
        if link.config.relay_only && link.turn.phase == .READY && link.candidates[i] != link.turn.relayed {
            continue
        }
        if link.config.mailbox_only && link.mailbox.send != nil && !IsMailboxEndpoint(link.candidates[i]) {
            continue
        }
        InviteAddCandidate(&invite, link.candidates[i])
    }
    return
}

@(private)
SessionTag :: proc(session: u64) -> u32 {
    return u32(session) ~ u32(session >> 32)
}

@(private)
PeerStart :: proc(link: ^Link, slot: int, invite: Invite, now_ms: i64) {
    peer: ^Peer = &link.peers[slot]
    mem.zero_item(peer)         // not `peer^ = {...}`: that would build the whole peer on the stack first
    peer.state, peer.id, peer.name, peer.name_len, peer.flight_limit = .PUNCHING, invite.id, invite.name, invite.name_len, FLIGHT_START
    peer.candidates = invite.candidates
    peer.candidate_count = invite.candidate_count
    peer.nat_mapping = invite.nat_mapping
    peer.nat_filtering = invite.nat_filtering
    peer.port_delta = invite.port_delta
    peer.last_port = invite.last_port
    peer.punch_start_ms = now_ms
    peer.punch_last_ms = now_ms - PUNCH_INTERVAL_MS
    PeerKeyMake(link, peer)
    // the same relay on both sides: its key is one more candidate, and the way to signal
    if link.derp.state == .READY && DerpSameRelay(&link.derp, invite) {
        peer.has_derp = true
        peer.derp_key = invite.derp_key
        PeerAddDerpCandidate(peer, slot)
    }
}

// What goes in the body of a PUNCH: whether this end decodes repairs
@(private)
PunchBody :: proc(link: ^Link) -> []byte {
    @(static) plain: [1]byte = {0}
    @(static) with_repairs: [1]byte = {PUNCH_REPAIRS}
    return with_repairs[:] if link.config.repairs && REPAIRS else plain[:]
}

// How the packets of a connected peer travel right now.
PeerPath :: enum {
    NONE,                           // not connected
    LAN,                            // direct, to a private / link local / loopback address: the same network (or a VPN that looks like one)
    DIRECT,                         // direct, to a public address: over the internet, through the NAT holes
    RELAY,                          // through a relay (DERP or TURN): no direct path (yet, it keeps trying)
    MAILBOX,                        // through notes left in a rendezvous room (mailbox.odin): seconds of delay, a few kB, for text only
}

// An address that only a neighbour can reach: RFC 1918, link local, loopback, IPv6 unique local and link local. The carrier grade NAT range
// (100.64/10, Tailscale and the like) is not one: it can be anywhere.
IsLanAddress :: proc(address: net.Address) -> bool {
    if address6, is_v6 := address.(net.IP6_Address); is_v6 {
        first: u16 = u16(address6[0])
        return first & 0xFE00 == 0xFC00 || first & 0xFFC0 == 0xFE80 || address6 == net.IP6_Loopback
    }
    ip, is_ip4 := address.(net.IP4_Address)
    if !is_ip4 {
        return false
    }
    return ip[0] == 10 || ip[0] == 127 || ip[0] == 172 && ip[1] >= 16 && ip[1] <= 31 || ip[0] == 192 && ip[1] == 168 || ip[0] == 169 && ip[1] == 254
}

// The path is the address that really answered (`endpoint`), so it is a measured fact, not a guess from the subnets in the invites: two homes
// that both use 192.168.1.x are only called LAN when a packet from that address got through.
LinkPeerPath :: proc(link: ^Link, peer: int) -> PeerPath {
    if peer < 0 || peer >= MAX_PEERS || link.peers[peer].state != .CONNECTED {
        return .NONE
    }
    if link.peers[peer].via_relay {
        return .MAILBOX if IsMailboxEndpoint(link.peers[peer].endpoint) else .RELAY
    }
    if _, is_rtc := RtcEndpointSlot(link.peers[peer].endpoint); is_rtc {
        return .DIRECT      // its addresses are the browser's business
    }
    return .LAN if IsLanAddress(link.peers[peer].endpoint.address) else .DIRECT
}

LinkPeerName :: proc(link: ^Link, peer: int) -> string {
    return string(link.peers[peer].name[:link.peers[peer].name_len])
}

// Messages sent to the peer and not yet acknowledged. Zero means everything arrived: safe moment to close the link.
LinkPending :: proc(link: ^Link, peer: int) -> int {
    assert(peer >= 0 && peer < MAX_PEERS)
    return link.peers[peer].send_count
}

// Starts the 20 s countdown of peers that are still being reached over from `now_ms`. For when the invite was handled early but the
// path only opens later (a tunnel that needs the person to click "allow" first).
LinkRestartPunch :: proc(link: ^Link, now_ms: i64) {
    for &peer in link.peers {
        if peer.state == .PUNCHING {
            peer.punch_start_ms = now_ms
            peer.punch_last_ms = now_ms - PUNCH_INTERVAL_MS
        }
    }
}

LinkPeerCount :: proc(link: ^Link) -> (count: int) {
    for &peer in link.peers {
        if peer.state == .CONNECTED {
            count += 1
        }
    }
    return
}

// ============================================================ events and messages

@(private)
LinkPushEvent :: proc(link: ^Link, event: LinkEvent) {
    // a peer can cause as many of these as it likes: half the room stays for what else there is to tell
    if link.event_count >= EVENTS || event.kind == .BIG_REFUSED && link.event_count >= EVENTS / 2 {
        return
    }
    link.events[(link.event_head + link.event_count) % EVENTS] = event
    link.event_count += 1
}

LinkPollEvent :: proc(link: ^Link) -> (event: LinkEvent, ok: bool) {
    if link.event_count == 0 {
        return
    }
    event = link.events[link.event_head]
    link.event_head = (link.event_head + 1) % EVENTS
    link.event_count -= 1
    return event, true
}

// Copies the oldest received message into `buffer` (MAX_PAYLOAD is always enough). `ok` is false when there is none.
LinkReceive :: proc(link: ^Link, buffer: []byte) -> (peer: int, length: int, ok: bool) {
    if link.inbox_count == 0 {
        return
    }
    message: ^Message = &link.inbox[link.inbox_head]
    length = int(message.length)
    assert(len(buffer) >= length)
    copy(buffer[:length], message.data[:length])
    peer = int(message.peer)
    link.inbox_head = (link.inbox_head + 1) % INBOX
    link.inbox_count -= 1
    return peer, length, true
}

// Queues a message for a connected peer. Reliable ones arrive once, in the order they were sent on their `lane` (0 .. LANES - 1),
// even over a lossy link; put bulk data on another lane than the game's lane 0. False means the
// window is full (the peer is too slow or gone), try again later. Unreliable ones are sent once and may never arrive.
LinkSend :: proc(link: ^Link, peer_index: int, data: []byte, reliable: bool, now_ms: i64, lane: int = 0) -> bool {
    if peer_index < 0 || peer_index >= MAX_PEERS || len(data) > MAX_PAYLOAD || lane < 0 || lane >= LANES {
        return false
    }
    peer: ^Peer = &link.peers[peer_index]
    if peer.state != .CONNECTED {
        return false
    }
    peer.tx_ms = now_ms
    if reliable {
        return PeerQueueReliable(link, peer, nil, data, 0, lane, now_ms)
    }
    if !link.config.pack || 2 + len(data) > len(peer.pack_data) {
        PeerFlushUnreliable(link, peer)         // keeps the order of sending
        LinkSendPacket(link, peer, peer.endpoint, .DATA, data, nil, peer.via_relay)
        peer.tx_packets += 1
        return true
    }
    if peer.pack_length + 2 + len(data) > len(peer.pack_data) {
        PeerFlushUnreliable(link, peer)
    }
    PutU16BE(peer.pack_data[peer.pack_length:], u16(len(data)))
    peer.pack_length += 2
    peer.pack_length += copy(peer.pack_data[peer.pack_length:], data)
    return true
}

// Puts a message (`head` then `data`) into the window and, unless the link packs, sends it. False: no room now.
@(private)
PeerQueueReliable :: proc(link: ^Link, peer: ^Peer, head: []byte, data: []byte, flags: u16, lane: int, now_ms: i64) -> bool {
    length: int = len(head) + len(data)
    if peer.send_count >= (WINDOW if lane == 0 else WINDOW - FIRST_LANE_SLOTS) {
        return false
    }
    if peer.send_count > 0 && peer.flight_bytes + length > PeerFlightLimit(peer) + (FIRST_LANE_BYTES if lane == 0 else 0) {
        peer.flight_full = true
        return false
    }
    peer.flight_bytes += length
    slot: int = int(peer.send_next) % WINDOW
    peer.send_length[slot] = u16(length)
    copy(peer.send_data[slot][:], head)
    copy(peer.send_data[slot][len(head):], data)
    peer.send_after[slot] = flags
    if peer.lane_last[lane] != 0 {
        previous: u16 = u16(peer.lane_last[lane] - 1)
        if int(previous - peer.send_base) < peer.send_count {
            peer.send_after[slot] |= u16(peer.send_next - previous)
        }
    }
    peer.lane_last[lane] = u32(peer.send_next) + 1
    peer.send_acked[slot] = false
    peer.send_last_ms[slot] = now_ms
    peer.send_attempts[slot] = 0
    if peer.send_count == 0 {
        peer.send_progress_ms = now_ms
    }
    peer.send_next += 1
    peer.send_count += 1
    peer.send_unsent += 1
    peer.tx_ms = now_ms
    if !link.config.pack {
        PeerFlushReliable(link, peer, now_ms)
    }
    return true
}

// Sends what LinkSend collected (LinkConfig.pack). Call it once after the sends of a frame.
LinkFlush :: proc(link: ^Link, now_ms: i64) {
    for &peer in link.peers {
        if peer.state == .CONNECTED {
            PeerFlush(link, &peer, now_ms)
        }
    }
}

@(private)
PeerFlush :: proc(link: ^Link, peer: ^Peer, now_ms: i64) {
    PeerFlushUnreliable(link, peer)
    PeerFlushReliable(link, peer, now_ms)
}

@(private)
PeerFlushUnreliable :: proc(link: ^Link, peer: ^Peer) {
    if peer.pack_length == 0 {
        return
    }
    LinkSendPacket(link, peer, peer.endpoint, .DATA_PACKED, peer.pack_data[:peer.pack_length], nil, peer.via_relay)
    peer.pack_length = 0
    peer.tx_packets += 1
}

// Sends the message to every connected peer (a host relaying chat). Returns how many accepted it.
LinkBroadcast :: proc(link: ^Link, data: []byte, reliable: bool, now_ms: i64, except: int = -1, lane: int = 0) -> (count: int) {
    for i in 0 ..< MAX_PEERS {
        if i != except && LinkSend(link, i, data, reliable, now_ms, lane) {
            count += 1
        }
    }
    return
}

LinkDisconnect :: proc(link: ^Link, peer_index: int) {
    peer: ^Peer = &link.peers[peer_index]
    if peer.state == .CONNECTED {
        PeerFlush(link, peer, LinkNow())
        LinkSendPacket(link, peer, peer.endpoint, .CLOSE, nil, nil, peer.via_relay)
    }
    peer.state = .EMPTY
}

// ============================================================ packets

// The key of one pair of peers: it depends on the session secret and on both ids, so every pair (and the reply code of a guest, which
// has no secret of its own) gets a different key and the nonce counters of two senders never meet.
@(private)
PeerKeyMake :: proc(link: ^Link, peer: ^Peer) {
    low: u32 = min(link.id, peer.id)
    high: u32 = max(link.id, peer.id)
    context_256: sha2.Context_256
    sha2.init_256(&context_256)
    sha2.update(&context_256, transmute([]byte)string("p2p-link-v1:"))
    sha2.update(&context_256, link.secret[:])
    if link.config.key != {} {
        sha2.update(&context_256, link.config.key[:])        // without one the keys are what they always were
    }
    ids: [8]byte
    PutU32BE(ids[0:], low)
    PutU32BE(ids[4:], high)
    sha2.update(&context_256, ids[:])
    sha2.final(&context_256, peer.key[:])
    crypto.rand_bytes((cast([^]byte)&peer.send_counter)[:size_of(peer.send_counter)])
    peer.send_counter &= 0x7FFF_FFFF_FFFF_FFFF
}

// counter (8 bytes) and direction: the two ends of a pair never use the same nonce
@(private)
PacketNonce :: proc(counter: u64, from_higher_id: bool) -> (nonce: [BOX_NONCE_SIZE]byte) {
    PutU32BE(nonce[0:], u32(counter >> 32))
    PutU32BE(nonce[4:], u32(counter))
    nonce[8] = 1 if from_higher_id else 0
    return
}

// Opens a received datagram: returns the length of [kind][body] written into `plain`, 0 when it is not from this peer's key, is
// damaged, or was seen before.
@(private)
PeerOpen :: proc(link: ^Link, peer: ^Peer, data: []byte, plain: []byte) -> int {
    if len(data) < PACKET_HEADER + PACKET_CRYPTO || len(data) - PACKET_HEADER - 8 - BOX_AUTH_SIZE > len(plain) {
        return 0
    }
    counter: u64 = u64(GetU32BE(data[PACKET_HEADER:])) << 32 | u64(GetU32BE(data[PACKET_HEADER + 4:]))
    if peer.recv_any && counter <= peer.recv_top && (peer.recv_top - counter >= REPLAY_BITS || peer.recv_seen[counter % REPLAY_BITS / 64] >> (counter % 64) & 1 != 0) {
        return 0                          // too old, or already seen
    }
    sealed: []byte = data[PACKET_HEADER + 8:]
    if !BoxOpen(plain, sealed, PacketNonce(counter, peer.id > link.id), peer.key) {
        return 0
    }
    peer.meter.opened += 1
    if !peer.recv_any {
        peer.recv_seen = {}
        peer.recv_top = counter
        peer.recv_any = true
    } else if counter > peer.recv_top {
        if counter - peer.recv_top >= REPLAY_BITS {
            peer.recv_seen = {}
        } else {
            // the places of the counters passed over belonged to ones that have left the window
            for passed := peer.recv_top + 1; passed < counter; passed += 1 {
                peer.recv_seen[passed % REPLAY_BITS / 64] &= ~(u64(1) << (passed % 64))
            }
        }
        peer.recv_top = counter
    }
    peer.recv_seen[counter % REPLAY_BITS / 64] |= u64(1) << (counter % 64)
    return len(sealed) - BOX_AUTH_SIZE
}

@(private)
LinkSendPacket :: proc(link: ^Link, peer: ^Peer, to: net.Endpoint, kind: PacketKind, payload: []byte, extra: []byte = nil, relay: bool = false) {
    buffer: [PACKET_HEADER + PACKET_CRYPTO + PACKET_EXTRA + MAX_PAYLOAD]byte
    length: int = PeerSeal(link, peer, kind, payload, extra, buffer[:])
    if relay {
        LinkSendRelayed(link, to, buffer[:length])
        return
    }
    LinkSendRaw(link, to, buffer[:length])
}

// The datagram for `peer`: header, counter, [kind][extra][payload] sealed. Returns its length.
@(private)
PeerSeal :: proc(link: ^Link, peer: ^Peer, kind: PacketKind, payload: []byte, extra: []byte, buffer: []byte) -> int {
    buffer[0] = PACKET_MAGIC
    buffer[1] = u8(kind)
    PutU32BE(buffer[2:], link.tag)
    PutU32BE(buffer[6:], link.id)
    // the kind is inside the seal too: the header is not covered by the authenticator, so a changed header kind must not pass
    plain: [1 + PACKET_EXTRA + MAX_PAYLOAD]byte
    plain[0] = u8(kind)
    plain_length: int = 1
    copy(plain[plain_length:], extra)
    plain_length += len(extra)
    copy(plain[plain_length:], payload)
    plain_length += len(payload)
    counter: u64 = peer.send_counter
    peer.send_counter += 1
    PutU32BE(buffer[PACKET_HEADER:], u32(counter >> 32))
    PutU32BE(buffer[PACKET_HEADER + 4:], u32(counter))
    BoxSeal(buffer[PACKET_HEADER + 8:], plain[:plain_length], PacketNonce(counter, link.id > peer.id), peer.key)
    return PACKET_HEADER + 8 + plain_length + BOX_AUTH_SIZE
}

// Every reliable message and every ACK carries the acknowledgement: the next sequence expected (everything before it arrived)
// and a bit mask of the ones that arrived ahead of it, so the sender resends only the holes.
// Writes the acknowledgement into `buffer` (ACK_MAX bytes) and returns its length. Bit k of the mask says that sequence recv_next + 1 + k arrived.
@(private)
PutAck :: proc(buffer: []byte, peer: ^Peer) -> int {
    PutU16BE(buffer[0:], peer.recv_next)
    mask: []byte = buffer[3:3 + MASK_BYTES_MAX]
    mem.zero_slice(mask)
    count: int
    for k in 0 ..< WINDOW - 1 {
        if peer.recv_have[int(peer.recv_next + u16(k + 1)) % WINDOW] {
            mask[k / 8] |= 1 << u8(k % 8)
            count = k / 8 + 1
        }
    }
    buffer[2] = u8(count)
    return 3 + int(buffer[2])
}

// The acknowledgement at the start of `data`: the next sequence expected, the mask and the bytes they took
@(private)
GetAck :: proc(data: []byte) -> (next: u16, mask: []byte, size: int, ok: bool) {
    if len(data) < 3 || len(data) < 3 + int(data[2]) {
        return
    }
    size = 3 + int(data[2])
    return GetU16BE(data), data[3:size], size, true
}

@(private)
LinkSendReliable :: proc(link: ^Link, peer: ^Peer, sequence: u16, slot: int) {
    extra: [PACKET_EXTRA]byte
    PutU16BE(extra[0:], sequence)
    length: int = 2 + PutAck(extra[2:], peer)
    PutU16BE(extra[length:], peer.send_after[slot])
    peer.send_order[slot] = peer.send_counter
    LinkSendPacket(link, peer, peer.endpoint, .DATA_RELIABLE, peer.send_data[slot][:peer.send_length[slot]], extra[:length + 2], peer.via_relay)
    peer.tx_packets += 1
    peer.ack_due = false
}

// The first sending of the messages not sent yet: as many per datagram as fit. When the last datagram stays small, copies of the newest older messages that are still unacknowledged
// ride along. Copies do not count as resends: their timers and their order stay those of their own sending.
@(private)
PeerFlushReliable :: proc(link: ^Link, peer: ^Peer, now_ms: i64) {
    if peer.send_unsent == 0 {
        return
    }
    entries: [MAX_PAYLOAD + PACKET_EXTRA - ACK_MAX]byte
    length, count: int
    fresh: int = peer.send_unsent
    first: u16 = peer.send_next - u16(peer.send_unsent)
    only: u16                   // the message, when there is just one
    for k in 0 ..< peer.send_unsent {
        sequence: u16 = first + u16(k)
        slot: int = int(sequence) % WINDOW
        peer.send_last_ms[slot] = now_ms
        size: int = ENTRY_HEADER + int(peer.send_length[slot])
        if count > 0 && length + size > len(entries) {
            PeerSendEntries(link, peer, entries[:length], count, only)
            length, count = 0, 0
        }
        if size > len(entries) {
            LinkSendReliable(link, peer, sequence, slot)
            continue
        }
        peer.send_order[slot] = peer.send_counter
        length += PeerPutEntry(peer, sequence, entries[length:])
        count += 1
        only = sequence
    }
    if count > 0 {
        copies: int
        for k in 1 ..= int(first - peer.send_base) {
            if link.config.no_repeat || copies == REPEAT_MESSAGES {
                break
            }
            sequence: u16 = first - u16(k)
            slot: int = int(sequence) % WINDOW
            if peer.send_acked[slot] {
                continue
            }
            if length + ENTRY_HEADER + int(peer.send_length[slot]) > REPEAT_BYTES {
                break
            }
            length += PeerPutEntry(peer, sequence, entries[length:])
            copies += 1
        }
        PeerSendEntries(link, peer, entries[:length], count + copies, only)
    }
    peer.send_unsent = 0
    PeerRepairSend(link, peer, now_ms, fresh)
}

@(private)
PeerSendEntries :: proc(link: ^Link, peer: ^Peer, entries: []byte, count: int, only: u16) {
    if count == 1 {
        LinkSendReliable(link, peer, only, int(only) % WINDOW)
        return
    }
    extra: [ACK_MAX]byte
    length: int = PutAck(extra[:], peer)
    LinkSendPacket(link, peer, peer.endpoint, .DATA_REPEATED, entries, extra[:length], peer.via_relay)
    peer.tx_packets += 1
    peer.ack_due = false
}

@(private)
PeerPutEntry :: proc(peer: ^Peer, sequence: u16, buffer: []byte) -> int {
    at: int = int(sequence) % WINDOW
    PutU16BE(buffer[0:], sequence)
    PutU16BE(buffer[2:], peer.send_after[at])
    PutU16BE(buffer[4:], peer.send_length[at])
    return ENTRY_HEADER + copy(buffer[ENTRY_HEADER:], peer.send_data[at][:peer.send_length[at]])
}

@(private)
LinkSendAck :: proc(link: ^Link, peer: ^Peer, now_ms: i64) {
    extra: [ACK_MAX]byte
    length: int = PutAck(extra[:], peer)
    LinkSendPacket(link, peer, peer.endpoint, .ACK, nil, extra[:length], peer.via_relay)
    peer.ack_due = false
    peer.tx_ms = now_ms
}

@(private)
LinkHandleDatagram :: proc(link: ^Link, from: net.Endpoint, data: []byte, now_ms: i64, relay: bool = false) {
    if len(data) < PACKET_HEADER || data[0] != PACKET_MAGIC || GetU32BE(data[2:]) != link.tag || link.role == .NONE {
        return
    }
    kind: PacketKind = PacketKind(data[1])
    sender: u32 = GetU32BE(data[6:])

    // The peer is found by the id in the packet, not by the address it came from: a computer with several network cards
    // answers from whichever address its routing picks, and a NAT can change the public port in the middle of a session.
    peer_index: int = -1
    for i in 0 ..< MAX_PEERS {
        if link.peers[i].state != .EMPTY && link.peers[i].id == sender {
            peer_index = i
            break
        }
    }
    if peer_index < 0 {
        return
    }
    peer: ^Peer = &link.peers[peer_index]

    plain: [1 + PACKET_EXTRA + MAX_PAYLOAD]byte
    plain_length: int = PeerOpen(link, peer, data, plain[:])
    if plain_length < 1 || plain[0] != u8(kind) {
        peer.rejected += 1
        return
    }
    body: []byte = plain[1:plain_length]

    if kind == .PUNCH || kind == .PUNCH_ACK {
        if peer.state == .PUNCHING {
            // from now on the peer is whatever address this packet came from: that is the hole the NAT opened
            peer.state = .CONNECTED
            peer.endpoint = from
            peer.via_relay = relay
            peer.rx_ms = now_ms
            peer.tx_ms = now_ms
            LinkPushEvent(link, {kind = .PEER_CONNECTED, peer = peer_index})
        }
        if link.rx_socket > 0 && peer.state == .CONNECTED {
            LinkBirthdayAdopt(link, peer_index, from)         // the answer below goes out through the same socket
        }
        if link.config.repairs && !peer.repair_ok && len(body) >= 1 && body[0] & PUNCH_REPAIRS != 0 {
            PeerRepairStart(peer)
        }
        if kind == .PUNCH {
            // always answer, the peer may still be punching because our earlier answer was lost
            LinkSendPacket(link, peer, from, .PUNCH_ACK, PunchBody(link), nil, relay)
        } else if peer.state == .CONNECTED && peer.via_relay && !relay {
            // our direct punch was answered: the direct path works both ways, leave the relay
            peer.endpoint = from
            peer.via_relay = false
        }
        if peer.state == .CONNECTED {
            peer.rx_ms = now_ms
        }
        return
    }

    if peer.state != .CONNECTED {
        return
    }
    // The relay is a way in, not a home: when a packet comes straight, the connection moves to the direct path. A packet
    // through the relay while a direct path is in use is still taken, but does not move anything back.
    if relay == peer.via_relay || !relay && peer.via_relay {
        if relay != peer.via_relay {
            peer.rtt_best_ms = 0        // another path: what was fast before says nothing about it
        }
        peer.endpoint = from
        peer.via_relay = relay
    }
    peer.rx_ms = now_ms
    peer.rx_packets += 1

    #partial switch kind {
    case .DATA:
        LinkInboxPush(link, peer_index, body)
    case .DATA_PACKED:
        packed: []byte = body
        for len(packed) >= 2 {
            length: int = int(GetU16BE(packed))
            if length > len(packed) - 2 {
                break
            }
            LinkInboxPush(link, peer_index, packed[2:2 + length])
            packed = packed[2 + length:]
        }
    case .DATA_RELIABLE:
        if len(body) < 2 {
            return
        }
        next, mask, size, ok := GetAck(body[2:])
        if !ok || len(body) < 2 + size + 2 {
            return
        }
        LinkHandleAck(peer, next, mask, now_ms)
        LinkReceiveReliable(link, peer_index, peer, GetU16BE(body[0:]), GetU16BE(body[2 + size:]), body[2 + size + 2:])
    case .DATA_REPEATED:
        next, mask, size, ok := GetAck(body)
        if !ok {
            return
        }
        LinkHandleAck(peer, next, mask, now_ms)
        rest: []byte = body[size:]
        for len(rest) >= ENTRY_HEADER {
            length: int = int(GetU16BE(rest[4:]))
            if length > len(rest) - ENTRY_HEADER {
                break
            }
            LinkReceiveReliable(link, peer_index, peer, GetU16BE(rest[0:]), GetU16BE(rest[2:]), rest[ENTRY_HEADER:ENTRY_HEADER + length])
            rest = rest[ENTRY_HEADER + length:]
        }
    case .ACK:
        if next, mask, _, ok := GetAck(body); ok {
            LinkHandleAck(peer, next, mask, now_ms)
        }
    case .REPAIR:
        PeerRepairReceive(link, peer_index, peer, body)
    case .RTC:
        // descriptions travel by the relay; one from the channel itself could close that channel while it is being read
        if _, through_channel := RtcEndpointSlot(from); !through_channel {
            LinkRtcSignal(link, peer_index, body, now_ms)
        }
    case .PROBE:
        PeerProbeReceived(link, peer, body)
    case .PROBE_ACK:
        PeerProbeAnswered(peer, body, now_ms)
    case .CLOSE:
        peer.state = .LOST
        LinkPushEvent(link, {kind = .PEER_LOST, peer = peer_index, goodbye = true})
    }
}

@(private)
LinkInboxPush :: proc(link: ^Link, peer_index: int, data: []byte) {
    if link.inbox_count >= INBOX || len(data) > MAX_PAYLOAD {
        return
    }
    message: ^Message = &link.inbox[(link.inbox_head + link.inbox_count) % INBOX]
    message.peer = u8(peer_index)
    message.length = u16(len(data))
    copy(message.data[:len(data)], data)
    link.inbox_count += 1
}

// A reliable message: kept until its turn, then delivered in order. Anything outside the window is a duplicate of something
// delivered long ago (or garbage) and only gets the acknowledgement again, which tells the sender where we are.
@(private)
LinkReceiveReliable :: proc(link: ^Link, peer_index: int, peer: ^Peer, sequence: u16, after: u16, message: []byte) {
    peer.ack_due = true
    if int(sequence - peer.recv_next) >= WINDOW || len(message) > MAX_PAYLOAD {
        return
    }
    slot: int = int(sequence) % WINDOW
    if !peer.recv_have[slot] {
        peer.recv_have[slot] = true
        peer.recv_done[slot] = false
        peer.recv_after[slot] = after
        peer.recv_length[slot] = u16(len(message))
        copy(peer.recv_data[slot][:len(message)], message)
        PeerRepairNote(peer, sequence, after, message)
    }
    PeerDeliver(link, peer_index, peer)
    PeerRepairFloor(peer)
}

// Hands over the buffered messages whose turn has come: those whose predecessor on the same lane was handed over. A full inbox leaves
// the rest buffered (and acknowledged); LinkUpdate calls this again, so they follow as soon as the program has read.
@(private)
PeerDeliver :: proc(link: ^Link, peer_index: int, peer: ^Peer) {
    // in sequence order, so a chain of one lane resolves in one pass
    for k in 0 ..< WINDOW {
        sequence: u16 = peer.recv_next + u16(k)
        slot: int = int(sequence) % WINDOW
        if !peer.recv_have[slot] || peer.recv_done[slot] {
            continue
        }
        after: u16 = peer.recv_after[slot] & AFTER_MASK
        if after != 0 {
            previous: u16 = sequence - after
            // before recv_next it was handed over long ago
            if int(previous - peer.recv_next) < WINDOW && !peer.recv_done[int(previous) % WINDOW] {
                continue
            }
        }
        if peer.recv_after[slot] & PIECE != 0 {
            PeerBigPiece(link, peer_index, peer, peer.recv_after[slot], peer.recv_data[slot][:peer.recv_length[slot]])
        } else if link.inbox_count >= INBOX {
            continue            // pieces behind it need no room in the inbox
        } else {
            LinkInboxPush(link, peer_index, peer.recv_data[slot][:peer.recv_length[slot]])
        }
        peer.recv_done[slot] = true
    }
    for {
        next: int = int(peer.recv_next) % WINDOW
        if !peer.recv_have[next] || !peer.recv_done[next] {
            break
        }
        peer.recv_have[next] = false
        peer.recv_done[next] = false
        peer.recv_next += 1
        peer.ack_due = true
    }
}

// `ack` is the next sequence the peer expects (everything before it arrived), bit k of `mask` says that sequence ack + 1 + k
// arrived too. Round trips are sampled only from messages that were never resent, otherwise it is unknown which copy answered.
@(private)
LinkHandleAck :: proc(peer: ^Peer, ack: u16, mask: []byte, now_ms: i64) {
    advance: int = int(ack - peer.send_base)        // u16 wrap around
    if advance > peer.send_count {
        return
    }
    progress: bool
    sample :: proc(peer: ^Peer, slot: int, now_ms: i64) {
        // a message that was resent says nothing: which copy answered is unknown
        if peer.send_attempts[slot] != 0 {
            return
        }
        peer.acked_order = max(peer.acked_order, peer.send_order[slot])
        peer.rtt_fresh = true
        peer.resend_backoff = 0
        round_trip: f32 = f32(now_ms - peer.send_last_ms[slot])
        peer.rtt_best_ms = round_trip if peer.rtt_best_ms == 0 else min(peer.rtt_best_ms, round_trip)
        if peer.rtt_ms == 0 {
            peer.rtt_ms, peer.rtt_var_ms = round_trip, round_trip / 2
            return
        }
        peer.rtt_var_ms = peer.rtt_var_ms * 0.75 + abs(round_trip - peer.rtt_ms) * 0.25
        peer.rtt_ms = peer.rtt_ms * 0.875 + round_trip * 0.125
    }
    if advance > 0 {
        // every message this one newly covers is acknowledged; the newest of them is the one whose round trip it measures
        for k in 0 ..< advance - 1 {
            slot: int = int(peer.send_base + u16(k)) % WINDOW
            if !peer.send_acked[slot] {
                peer.flight_bytes -= int(peer.send_length[slot])
            }
            if !peer.send_acked[slot] && peer.send_attempts[slot] == 0 {
                peer.acked_order = max(peer.acked_order, peer.send_order[slot])
            }
        }
        last: int = int(ack - 1) % WINDOW
        if !peer.send_acked[last] {
            peer.flight_bytes -= int(peer.send_length[last])
            sample(peer, last, now_ms)
        }
        peer.send_base = ack
        peer.send_count -= advance
        progress = true
    }
    for k in 0 ..< min(len(mask) * 8, WINDOW - 1) {
        if mask[k / 8] & (1 << u8(k % 8)) == 0 {
            continue
        }
        offset: int = int(u16(ack + 1 + u16(k)) - peer.send_base)
        slot: int = int(peer.send_base + u16(offset)) % WINDOW
        if offset < peer.send_count && !peer.send_acked[slot] {
            sample(peer, slot, now_ms)
            peer.flight_bytes -= int(peer.send_length[slot])
            peer.send_acked[slot] = true
            progress = true
        }
    }
    if progress {
        peer.send_progress_ms = now_ms
        PeerFlightAdjust(peer, now_ms)
    }
}

// The bytes that may be unacknowledged: a mailbox path holds only a flush or two of notes whatever the round trip says.
@(private)
PeerFlightLimit :: proc(peer: ^Peer) -> int {
    if peer.via_relay && IsMailboxEndpoint(peer.endpoint) {
        return min(peer.flight_limit, FLIGHT_MAILBOX_MAX)
    }
    return peer.flight_limit
}

// Once a round trip: less in flight while a queue is building, more while the limit is what holds the sender back.
@(private)
PeerFlightAdjust :: proc(peer: ^Peer, now_ms: i64) {
    if peer.rtt_ms == 0 || now_ms - peer.flight_checked_ms < i64(max(peer.rtt_ms, 20)) {
        return
    }
    peer.flight_checked_ms = now_ms
    top: int = FLIGHT_MAX
    if peer.via_relay {
        top = FLIGHT_MAILBOX_MAX if IsMailboxEndpoint(peer.endpoint) else FLIGHT_RELAY_MAX
    }
    peer.flight_limit = min(peer.flight_limit, top)      // the path may have moved to a relay
    if peer.rtt_ms > peer.rtt_best_ms + max(peer.rtt_best_ms * 0.5, 40) {
        peer.flight_limit = max(peer.flight_limit * 3 / 4, FLIGHT_MIN)
        peer.flight_limit = min(peer.flight_limit, top)
    } else if peer.flight_full && peer.rtt_fresh {      // never on an old round trip: after a burst of losses it still looks healthy
        peer.flight_limit = min(peer.flight_limit + peer.flight_limit / 4, top)
    }
    peer.flight_full = false
    peer.rtt_fresh = false
}

// A message that was sent before one that has been acknowledged, and is older than a round trip (with a little room for packets that overtake each other), is taken as lost: it is resent without
// waiting for the timer.
@(private)
PeerSeemsLost :: proc(peer: ^Peer, slot: int, now_ms: i64) -> bool {
    return peer.rtt_ms > 0 && peer.send_order[slot] < peer.acked_order && now_ms - peer.send_last_ms[slot] >= i64(peer.rtt_ms + max(peer.rtt_var_ms * 2, 4))
}

// How long to wait for an acknowledgement of a message sent `attempts` times when nothing sent later tells more (the last messages of a burst): the round trip plus four times its variation,
// the same once more after the first resend, then doubling.
@(private)
PeerResendMs :: proc(peer: ^Peer, attempts: u8) -> i64 {
    base: i64 = RESEND_FIRST_MS
    if peer.rtt_ms > 0 {
        base = clamp(i64(peer.rtt_ms + max(peer.rtt_var_ms * 4, 20)), RESEND_MIN_MS, RESEND_MAX_MS)
    }
    return min(base << u32(clamp(int(attempts) - 1, 0, 4) + int(peer.resend_backoff)), RESEND_MAX_MS)
}

// A timer ran out. The message may be lost, or the round trip may have grown past the timer (a queue on a slow line): then every message is resent
// before its acknowledgement, no acknowledgement can be measured and the timer would stay wrong. So it stays longer until one is (Karn's rule).
// Once a round trip: the messages of one burst time out together.
@(private)
PeerTimedOut :: proc(peer: ^Peer, now_ms: i64) {
    if peer.rtt_ms > 0 && now_ms - peer.resend_backoff_ms >= i64(max(peer.rtt_ms, 20)) {
        peer.resend_backoff = min(peer.resend_backoff + 1, 2)
        peer.resend_backoff_ms = now_ms
    }
}

// ============================================================ update

// The test hook of drop_percent: true when this received datagram is to be thrown away.
@(private)
LinkDropped :: proc(link: ^Link) -> bool {
    if link.drop_percent <= 0 {
        return false
    }
    link.drop_state = link.drop_state * 1664525 + 1013904223
    return int(link.drop_state >> 16) % 100 < link.drop_percent
}

// The test hook of corrupt_percent: damages `data` in place (or says to deliver it twice) and returns what is left of it. Everything sealed must be refused or
// ignored by the checks of the packet (the tag, the replay window), never reach the program as a message.
@(private)
LinkCorrupt :: proc(link: ^Link, data: []byte) -> (out: []byte, twice: bool) {
    if link.corrupt_percent <= 0 || len(data) < 2 {
        return data, false
    }
    link.corrupt_state = link.corrupt_state * 1664525 + 1013904223
    if int(link.corrupt_state >> 16) % 100 >= link.corrupt_percent {
        return data, false
    }
    link.corrupted += 1
    link.corrupt_state = link.corrupt_state * 1664525 + 1013904223
    pick: u32 = link.corrupt_state >> 16
    switch pick % 4 {
    case 0: data[int(pick >> 2) % len(data)] ~= byte(pick >> 8) | 1       // one byte anywhere
    case 1: data[int(pick >> 2) % min(len(data), 12)] ~= 1 << (pick >> 8) % 8   // a bit of the header
    case 2: return data[:1 + int(pick >> 2) % (len(data) - 1)], false       // cut short
    case 3: return data, true                                               // a copy of a good packet again: the replay window
    }
    return data, false
}

// Call every frame (or at least every 50 ms): reads the socket, finishes the gathering, punches, resends, keeps alive.
LinkUpdate :: proc(link: ^Link, now_ms: i64) {
    assert(link.open)
    if link.config.repairs && link.probe_interval_ms == 0 { link.probe_interval_ms = PROBE_DEFAULT_MS }      // the loss they measure sets the repair rate
    LinkMailboxDrain(link, now_ms)
    LinkBirthdayUpdate(link, now_ms)
    for _ in 0 ..< DATAGRAMS_PER_UPDATE {
        length, from := LinkReadRaw(link)
        if length < 0 {
            continue
        }
        if length == 0 {
            break
        }
        data: []byte = link.datagram[:length]
        if LinkRtcRaw(link, from, data) {
            continue                // a WebRTC connection with a page (rtc_native.odin)
        }
        if link.turn.phase != .OFF && from == link.turn.server {
            inner, peer_from, is_data := TurnReceive(link, data, now_ms)
            if is_data && !LinkDropped(link) {
                LinkHandleDatagram(link, peer_from, inner, now_ms, true)
            }
            continue
        }
        if StunLooksLikeStun(data) {
            LinkStunAnswer(link, from, data, now_ms)
            continue
        }
        if LinkDropped(link) {
            continue
        }
        damaged, twice := LinkCorrupt(link, data)
        LinkHandleDatagram(link, from, damaged, now_ms)
        if twice {
            LinkHandleDatagram(link, from, damaged, now_ms)
        }
    }

    LinkFilterUpdate(link, now_ms)
    TurnUpdate(link, now_ms)
    LinkDerpUpdate(link, now_ms)
    LinkRtcUpdate(link, now_ms)
    if link.gather == .RUNNING {
        if now_ms - link.gather_start_ms >= GATHER_TIMEOUT_MS {
            LinkGatherFinish(link, now_ms)
        } else if now_ms - link.gather_sent_ms >= GATHER_RETRY_MS {
            LinkGatherSend(link, now_ms)
        }
    }

    for i in 0 ..< MAX_PEERS {
        peer: ^Peer = &link.peers[i]
        switch peer.state {
        case .EMPTY, .FAILED, .LOST:
        case .PUNCHING:
            if now_ms - peer.punch_start_ms >= PUNCH_TIMEOUT_MS {
                peer.state = .FAILED
                LinkPushEvent(link, {kind = .PEER_FAILED, peer = i})
            } else {
                LinkBirthdayRound(link, i, peer, now_ms)
            }
            if peer.state == .PUNCHING && now_ms - peer.punch_last_ms >= PUNCH_INTERVAL_MS {
                peer.punch_last_ms = now_ms
                // every candidate at once: whichever route the NATs allow is the one that answers
                // guesses first, and not the advertised port itself: every send to a new destination uses up one port of a
                // symmetric NAT, so what is sent first decides which port the peer has to guess. Starting the guesses at the
                // next port on both sides makes the two sequences pair up exactly.
                LinkDerpSignalGuest(link, peer, now_ms)
                spray_base: net.Endpoint = LinkSpray(link, peer)
                mailbox_due: bool = now_ms - peer.mailbox_ms >= MAILBOX_PUNCH_MS
                for c in 0 ..< peer.candidate_count {
                    if IsMailboxEndpoint(peer.candidates[c]) {
                        // notes are slow and few: one punch a second is plenty, and a mailbox only we lack is not used at all
                        if mailbox_due && link.mailbox.send != nil {
                            peer.mailbox_ms = now_ms
                            LinkSendPacket(link, peer, peer.candidates[c], .PUNCH, PunchBody(link))
                        }
                    } else if peer.candidates[c] != spray_base {
                        LinkSendPacket(link, peer, peer.candidates[c], .PUNCH, PunchBody(link))
                    }
                }
            }
        case .CONNECTED:
            LinkUpdatePeer(link, i, peer, now_ms)
        }
    }
}

// A peer behind a symmetric NAT gets a new public port for us, which nobody knows. If its NAT counts up, the port is the next
// ones after the last it handed out: a window of guesses is sent at once, and the one that lands opens the way (the peer
// sprays at us the same way, which also opens our own filtering for its packets).
@(private)
LinkSpray :: proc(link: ^Link, peer: ^Peer) -> (base: net.Endpoint) {
    if peer.nat_mapping != .DEPENDENT || peer.port_delta == 0 || peer.last_port == 0 {
        return
    }
    address: net.Address
    for c in 0 ..< peer.candidate_count {
        if peer.candidates[c].port == peer.last_port && IsPublicAddress(peer.candidates[c].address) {
            address = peer.candidates[c].address
        }
    }
    if address == nil {
        return
    }
    base = {address = address, port = peer.last_port}
    for k in 1 ..= SPRAY_PORTS {
        port: int = peer.last_port + peer.port_delta * k
        if port > 0 && port < 65536 {
            LinkSendPacket(link, peer, {address = address, port = port}, .PUNCH, PunchBody(link))
        }
    }
    return
}

@(private)
LinkUpdatePeer :: proc(link: ^Link, index: int, peer: ^Peer, now_ms: i64) {
    // a peer that can only be reached through the relay is not given up while the relay is being replaced: it comes back on the new one
    grace: bool = peer.via_relay && peer.has_derp && link.derp.state != .READY && link.derp.state != .OFF
    silence: i64 = DERP_OUTAGE_GRACE_MS if grace else SILENCE_MS
    stall: i64 = DERP_OUTAGE_GRACE_MS if grace else STALL_MS
    by_mailbox: bool = peer.via_relay && IsMailboxEndpoint(peer.endpoint)
    if by_mailbox {
        silence, stall = MAILBOX_SILENCE_MS, MAILBOX_SILENCE_MS      // a round trip takes seconds, the wait before a peer is given up grows with it
    }
    if now_ms - peer.rx_ms >= silence || peer.send_count > 0 && now_ms - peer.send_progress_ms >= stall {
        peer.state = .LOST
        LinkPushEvent(link, {kind = .PEER_LOST, peer = index})
        return
    }
    PeerDeliver(link, index, peer)
    PeerBigPump(link, index, peer, now_ms)
    PeerFlush(link, peer, now_ms)
    // only the messages that are still missing, each on its own timer: one loss does not cost the others a resend
    for k in 0 ..< peer.send_count {
        slot: int = int(peer.send_base + u16(k)) % WINDOW
        if peer.send_acked[slot] {
            continue
        }
        if !PeerSeemsLost(peer, slot, now_ms) {
            if now_ms - peer.send_last_ms[slot] < PeerResendMs(peer, peer.send_attempts[slot]) {
                continue
            }
            PeerTimedOut(peer, now_ms)
        }
        peer.send_attempts[slot] = min(peer.send_attempts[slot] + 1, 255)
        peer.send_last_ms[slot] = now_ms
        LinkSendReliable(link, peer, peer.send_base + u16(k), slot)
        peer.resent += 1
        peer.tx_ms = now_ms
    }
    if peer.ack_due || now_ms - peer.tx_ms >= (MAILBOX_KEEPALIVE_MS if by_mailbox else KEEPALIVE_MS) {
        LinkSendAck(link, peer, now_ms)
    }
    PeerMeterUpdate(link, peer, now_ms)
    if peer.via_relay {
        LinkBirthdayRound(link, index, peer, now_ms)       // the relay is a way in, not a home
    }
    // through a relay: keep trying the direct path, the first punch that is answered moves the connection (LinkHandleDatagram)
    if peer.via_relay && now_ms - peer.upgrade_ms >= DERP_UPGRADE_MS {
        peer.upgrade_ms = now_ms
        for c in 0 ..< peer.candidate_count {
            if _, is_derp := DerpEndpointSlot(peer.candidates[c]); !is_derp && !IsMailboxEndpoint(peer.candidates[c]) {
                LinkSendPacket(link, peer, peer.candidates[c], .PUNCH, PunchBody(link))
            }
        }
    }
}

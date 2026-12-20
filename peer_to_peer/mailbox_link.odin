package p2p

import "core:net"

// The Link side of the mailbox (the notes themselves are in mailbox.odin): a made up address that stands for "this peer, through the
// notes of a rendezvous room", as DerpEndpoint and RtcEndpoint do for the relay and the channel.
//
// Why an address and not a new kind of path: the Link finds a peer by the id in the packet, never by the address it came from, and tries
// every candidate of an invite at once. So a mailbox address in an invite is punched like any other, a packet that arrives through it
// connects the peer with `via_relay` set (a direct path that answers later takes over, DERP_UPGRADE_MS), and the reliable channel,
// resends and statistics need no change. Only four things know about it: LinkSendRaw / LinkSendRelayed (they hand the datagram to the
// hook), LinkUpdate (it injects what the mailbox received), the timers of LinkUpdatePeer (a round trip takes seconds) and the flight limit.

MAILBOX_PUNCH_MS :: 1500            // a punch to the mailbox address this often: one note flush carries it, more only fills the notes
MAILBOX_SILENCE_MS :: 40000         // a peer through the mailbox is given up after this much silence or unacknowledged data
MAILBOX_KEEPALIVE_MS :: 5000        // a keepalive costs room in a note: through the mailbox it is rare
FLIGHT_MAILBOX_MAX :: 2048          // unacknowledged bytes through the mailbox: about one flush of notes (see MAILBOX_NOTES_PER_FLUSH)
MAILBOX_QUEUE :: 16                 // datagrams received through the mailbox and not yet read by LinkUpdate
MAILBOX_DATAGRAM_MAX :: 1200

MailboxDatagram :: struct {
    from: net.Endpoint,
    length: int,
    data: [MAILBOX_DATAGRAM_MAX]byte,
}

LinkMailbox :: struct {
    user: rawptr,
    // Takes a datagram for `to` (a MailboxEndpoint). May drop it: the Link resends what matters.
    send: proc(user: rawptr, to: net.Endpoint, data: []byte),
    queue: [MAILBOX_QUEUE]MailboxDatagram,
    head: int,
    count: int,
}

// The address of the member whose link id is `id`: 198.18.0.0/15 is reserved for benchmarks (RFC 2544), so no real candidate lives there
// and nothing routes it. 17 bits of the address plus the 16 of the port hold the 32 bit id; the port is never 0 (a flag bit stands for
// an id whose low half is 0).
MailboxEndpoint :: proc(id: u32) -> net.Endpoint {
    low: u32 = id & 0xFFFF
    high17: u32 = id >> 16
    port: int = int(low)
    if low == 0 {
        high17 |= 0x10000
        port = 1
    }
    return {address = net.IP4_Address{198, 18 | u8(high17 >> 16), u8(high17 >> 8), u8(high17)}, port = port}
}

IsMailboxEndpoint :: proc(endpoint: net.Endpoint) -> bool {
    ip, is_ip4 := endpoint.address.(net.IP4_Address)
    return is_ip4 && ip[0] == 198 && ip[1] & 0xFE == 18 && endpoint.port > 0 && endpoint.port < 65536
}

// The link id behind a mailbox address.
MailboxEndpointId :: proc(endpoint: net.Endpoint) -> (id: u32, ok: bool) {
    if !IsMailboxEndpoint(endpoint) {
        return
    }
    ip: net.IP4_Address = endpoint.address.(net.IP4_Address)
    high17: u32 = u32(ip[1] & 1) << 16 | u32(ip[2]) << 8 | u32(ip[3])
    low: u32 = u32(endpoint.port)
    if high17 & 0x10000 != 0 {
        if endpoint.port != 1 {
            return
        }
        low = 0
    }
    return (high17 & 0xFFFF) << 16 | low, true
}

// Hands every datagram to a mailbox from now on: `send` is called for what goes to a MailboxEndpoint, and this link's own mailbox address
// becomes a candidate (so the invites made after this carry it; call it before the invite is made).
LinkMailboxSet :: proc(link: ^Link, user: rawptr, send: proc(user: rawptr, to: net.Endpoint, data: []byte)) {
    link.mailbox.user = user
    link.mailbox.send = send
    link.mailbox.head = 0
    link.mailbox.count = 0
    if link.gather == .DONE {
        LinkMailboxCandidate(link)
    }
}

// A datagram that came through the mailbox from `from` (its MailboxEndpoint): LinkUpdate reads it like one from the socket. Dropped when the
// queue is full.
LinkMailboxReceive :: proc(link: ^Link, from: net.Endpoint, data: []byte) -> bool {
    mailbox: ^LinkMailbox = &link.mailbox
    if mailbox.count >= MAILBOX_QUEUE || len(data) > MAILBOX_DATAGRAM_MAX {
        return false
    }
    entry: ^MailboxDatagram = &mailbox.queue[(mailbox.head + mailbox.count) % MAILBOX_QUEUE]
    entry.from = from
    entry.length = len(data)
    copy(entry.data[:len(data)], data)
    mailbox.count += 1
    return true
}

@(private)
LinkMailboxSend :: proc(link: ^Link, to: net.Endpoint, data: []byte) {
    if link.mailbox.send != nil {
        link.mailbox.send(link.mailbox.user, to, data)
    }
}

@(private)
LinkMailboxDrain :: proc(link: ^Link, now_ms: i64) {
    mailbox: ^LinkMailbox = &link.mailbox
    for mailbox.count > 0 {
        entry: ^MailboxDatagram = &mailbox.queue[mailbox.head]
        mailbox.head = (mailbox.head + 1) % MAILBOX_QUEUE
        mailbox.count -= 1
        if !LinkDropped(link) {
            // relay = true: slow, small, and a direct path that answers later takes the connection over
            LinkHandleDatagram(link, entry.from, entry.data[:entry.length], now_ms, true)
        }
    }
}

@(private)
LinkMailboxCandidate :: proc(link: ^Link) {
    if link.mailbox.send != nil {
        LinkAddCandidate(link, MailboxEndpoint(link.id))
    }
}

// How many candidates fit: one place is kept for the mailbox address, which is added last (after the gathering) and must not be crowded out.
@(private)
LinkCandidateRoom :: proc(link: ^Link, endpoint: net.Endpoint) -> int {
    if link.mailbox.send != nil && endpoint != MailboxEndpoint(link.id) {
        return MAX_CANDIDATES - 1
    }
    return MAX_CANDIDATES
}

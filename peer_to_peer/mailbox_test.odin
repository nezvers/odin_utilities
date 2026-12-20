#+build !js
package p2p

import "core:net"
import "core:testing"

// A board whose notes become readable `delay_ms` after they were written, as a Freenet room does (a write goes through the network, a read
// is the copy the poll got last).
DelayedBoard :: struct {
    board: RendezvousBoard,
    now_ms: i64,
    delay_ms: i64,
    head: int,
    count: int,
    posts: [128]DelayedPost,
}

DelayedPost :: struct {
    due_ms: i64,
    room: [RENDEZVOUS_ROOM_MAX]byte,
    room_length: int,
    key: u32,
    length: int,
    data: [RENDEZVOUS_NOTE_MAX]byte,
}

DelayedProvider :: proc(delayed: ^DelayedBoard) -> Rendezvous {
    return {user = delayed, post = delayedPost, fetch = delayedFetch}
}

delayedPost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    delayed: ^DelayedBoard = cast(^DelayedBoard)user
    if delayed.count >= len(delayed.posts) {
        return false
    }
    post: ^DelayedPost = &delayed.posts[(delayed.head + delayed.count) % len(delayed.posts)]
    post.due_ms = delayed.now_ms + delayed.delay_ms
    post.room_length = len(room)
    copy(post.room[:], room)
    post.key = key
    post.length = len(data)
    copy(post.data[:], data)
    delayed.count += 1
    return true
}

delayedFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    delayed: ^DelayedBoard = cast(^DelayedBoard)user
    return RendezvousBoardFetch(&delayed.board, room, index, out)
}

DelayedAdvance :: proc(delayed: ^DelayedBoard, now_ms: i64) {
    delayed.now_ms = now_ms
    for delayed.count > 0 && delayed.posts[delayed.head].due_ms <= now_ms {
        post: ^DelayedPost = &delayed.posts[delayed.head]
        RendezvousBoardPost(&delayed.board, string(post.room[:post.room_length]), post.key, post.data[:post.length])
        delayed.head = (delayed.head + 1) % len(delayed.posts)
        delayed.count -= 1
    }
}

MailboxNotes :: proc(board: ^RendezvousBoard) -> (count: int) {
    for &note in board.notes {
        count += int(note.used)
    }
    return
}

@(test)
MailboxEndpointTest :: proc(t: ^testing.T) {
    ids: [6]u32 = {1, 0xFFFF, 0x10000, 0xDEAD_BEEF, 0xFFFF_FFFF, 0x1234_0000}
    for id in ids {
        endpoint: net.Endpoint = MailboxEndpoint(id)
        testing.expect(t, IsMailboxEndpoint(endpoint))
        testing.expect(t, IsPublicAddress(endpoint.address))        // an invite keeps it as any other candidate
        back, ok := MailboxEndpointId(endpoint)
        testing.expect(t, ok)
        testing.expect_value(t, back, id)
    }
    testing.expect(t, !IsMailboxEndpoint({address = net.IP4_Address{8, 8, 8, 8}, port = 1000}))
    testing.expect(t, !IsMailboxEndpoint(DerpEndpoint(0)))
    testing.expect(t, !IsMailboxEndpoint(RtcEndpoint(0)))

    // it survives the text of an invite
    link: ^Link = new(Link)
    defer free(link)
    LinkClear(link)
    link.id = 77
    invite: Invite = {kind = .INVITE, id = 77}
    InviteAddCandidate(&invite, MailboxEndpoint(77))
    binary: [CODE_BINARY_MAX]byte
    length: int = InviteToBinary(invite, binary[:])
    decoded, ok := InviteFromBinary(binary[:length])
    testing.expect(t, ok)
    testing.expect(t, decoded.candidate_count == 1 && decoded.candidates[0] == MailboxEndpoint(77))
}

@(test)
MailboxKeyKindsTest :: proc(t: ^testing.T) {
    link: ^Link = new(Link)
    defer free(link)
    LinkClear(link)
    for id in 1 ..< u32(5000) {
        link.id = id * 2654435761
        if link.id == 0 {
            continue
        }
        testing.expect_value(t, RendezvousHostKey(link) >> 31, u32(1))
        testing.expect_value(t, RendezvousReplyKey(link) >> 30, u32(0))
        testing.expect_value(t, MailboxKey(link.id, id, int(id) % 4) >> 30, u32(1))
    }
    testing.expect(t, MailboxKey(1, 2, 0) != MailboxKey(2, 1, 0))
    testing.expect(t, MailboxKey(1, 2, 0) != MailboxKey(1, 2, 1))
}

// Two mailboxes and links that only receive: what A sends to B arrives whole, in order, once.
MailboxPair :: struct {
    delayed: DelayedBoard,
    a, b: Mailbox,
    link_a, link_b: ^Link,
}

MailboxPairInit :: proc(pair: ^MailboxPair) {
    pair.link_a = new(Link)
    pair.link_b = new(Link)
    LinkClear(pair.link_a)
    LinkClear(pair.link_b)
    pair.link_a.id, pair.link_b.id = 1001, 2002
    provider: Rendezvous = DelayedProvider(&pair.delayed)
    MailboxBegin(&pair.a, provider, "room", pair.link_a)
    MailboxBegin(&pair.b, provider, "room", pair.link_b)
}

MailboxPairFree :: proc(pair: ^MailboxPair) {
    free(pair.link_a)
    free(pair.link_b)
}

MailboxPairRun :: proc(pair: ^MailboxPair, from_ms: i64, to_ms: i64) {
    for now: i64 = from_ms; now <= to_ms; now += 50 {
        DelayedAdvance(&pair.delayed, now)
        MailboxUpdate(&pair.a, pair.link_a, now)
        MailboxUpdate(&pair.b, pair.link_b, now)
    }
}

@(test)
MailboxFragmentsTest :: proc(t: ^testing.T) {
    pair: ^MailboxPair = new(MailboxPair)
    defer free(pair)
    MailboxPairInit(pair)
    defer MailboxPairFree(pair)

    big: [1100]byte
    for i in 0 ..< len(big) {
        big[i] = byte(i * 7)
    }
    big[0], big[1] = PACKET_MAGIC, u8(PacketKind.DATA_RELIABLE)
    small: [20]byte
    small[0], small[1], small[2] = PACKET_MAGIC, u8(PacketKind.DATA), 5
    to_b: net.Endpoint = MailboxEndpoint(2002)
    MailboxSend(&pair.a, to_b, small[:])
    MailboxSend(&pair.a, to_b, big[:])
    MailboxSend(&pair.a, to_b, small[:])
    MailboxPairRun(pair, 0, 3000)
    testing.expect_value(t, pair.link_b.mailbox.count, 3)
    first: ^MailboxDatagram = &pair.link_b.mailbox.queue[0]
    second: ^MailboxDatagram = &pair.link_b.mailbox.queue[1]
    testing.expect_value(t, first.length, len(small))
    testing.expect_value(t, first.from, MailboxEndpoint(1001))
    testing.expect_value(t, second.length, len(big))
    testing.expect(t, string(second.data[:second.length]) == string(big[:]))
    notes: int = MailboxNotes(&pair.delayed.board)
    testing.expect(t, notes >= 1 && notes <= MAILBOX_SLOTS_MAX)

    // the notes stay in the room for the next polls: nothing is delivered twice
    MailboxPairRun(pair, 3050, 8000)
    testing.expect_value(t, pair.link_b.mailbox.count, 3)

    // a later batch is new again
    MailboxSend(&pair.a, to_b, small[:])
    MailboxPairRun(pair, 8050, 11000)
    testing.expect_value(t, pair.link_b.mailbox.count, 4)
    testing.expect_value(t, pair.link_a.mailbox.count, 0)       // a note is for its receiver only
}

@(test)
MailboxFullRingKeepsNewestTest :: proc(t: ^testing.T) {
    pair: ^MailboxPair = new(MailboxPair)
    defer free(pair)
    MailboxPairInit(pair)
    defer MailboxPairFree(pair)

    to_b: net.Endpoint = MailboxEndpoint(2002)
    datagram: [900]byte
    datagram[0], datagram[1] = PACKET_MAGIC, u8(PacketKind.DATA)
    for i in 0 ..< 12 {
        datagram[2] = byte(i)
        MailboxSend(&pair.a, to_b, datagram[:])
    }
    MailboxPairRun(pair, 0, 3000)
    count: int = pair.link_b.mailbox.count
    testing.expect(t, count >= 1 && count <= 2)                     // 4 notes hold two 900 byte datagrams
    last: ^MailboxDatagram = &pair.link_b.mailbox.queue[count - 1]
    testing.expect_value(t, last.data[2], u8(11))
    testing.expect(t, pair.link_b.mailbox.queue[0].data[2] >= 10)

    // a control datagram replaces the one of its kind that waits
    ack: [30]byte
    ack[0], ack[1] = PACKET_MAGIC, u8(PacketKind.ACK)
    for i in 0 ..< 5 {
        ack[2] = byte(i)
        MailboxSend(&pair.a, to_b, ack[:])
    }
    testing.expect_value(t, pair.a.out[0].length, 2 + len(ack))
}

// Four members that all talk to each other: the notes of the mailbox stay inside their budget, so the invites still have room in the 32 of the room.
@(test)
MailboxBudgetTest :: proc(t: ^testing.T) {
    delayed: ^DelayedBoard = new(DelayedBoard)
    defer free(delayed)
    provider: Rendezvous = DelayedProvider(delayed)
    mailboxes: [4]Mailbox
    links: [4]^Link
    for i in 0 ..< 4 {
        links[i] = new(Link)
        LinkClear(links[i])
        links[i].id = u32(100 + i)
        MailboxBegin(&mailboxes[i], provider, "room", links[i])
    }
    defer for link in links {
        free(link)
    }
    datagram: [200]byte
    datagram[0], datagram[1] = PACKET_MAGIC, u8(PacketKind.DATA)
    for i in 0 ..< 4 {
        for j in 0 ..< 4 {
            if i != j {
                for _ in 0 ..< 4 {
                    MailboxSend(&mailboxes[i], MailboxEndpoint(u32(100 + j)), datagram[:])
                }
            }
        }
    }
    for now: i64 = 0; now < 5000; now += 50 {
        DelayedAdvance(delayed, now)
        for i in 0 ..< 4 {
            MailboxUpdate(&mailboxes[i], links[i], now)
        }
    }
    testing.expect(t, MailboxNotes(&delayed.board) <= MAILBOX_NOTE_BUDGET)
    for i in 0 ..< 4 {
        testing.expect(t, links[i].mailbox.count >= 3)              // every member heard the three others
    }
}

// ---------------------------------------------------------------------------------------------------------------- over the simulated internet

// A host and a guest that meet through a slow room only (no relay): the mailbox address of the invites is the way. Returns the milliseconds
// until both see each other, or -1.
SimConnectMailbox :: proc(sim: ^Sim, host: ^Link, guest: ^Link, now: ^i64, delayed: ^DelayedBoard, host_box: ^Mailbox, guest_box: ^Mailbox, limit_ms: i64 = 40000) -> i64 {
    servers: [2]net.Endpoint = {sim.stuns[0].endpoint, sim.stuns[1].endpoint}
    provider: Rendezvous = DelayedProvider(delayed)
    MailboxBegin(host_box, provider, "room-mail", host)
    MailboxBegin(guest_box, provider, "room-mail", guest)
    LinkGatherBegin(host, servers[:], now^)
    LinkGatherBegin(guest, servers[:], now^)
    host_state, guest_state: RendezvousState
    RendezvousBegin(&host_state, "room-mail")
    RendezvousBegin(&guest_state, "room-mail")
    LinkHost(host, "host")
    started: i64 = now^
    for now^ - started < limit_ms {
        now^ += 10
        sim.now_ms = now^
        DelayedAdvance(delayed, now^)
        LinkUpdate(host, now^)
        LinkUpdate(guest, now^)
        LinkRendezvousUpdate(host, provider, &host_state, "host", now^)
        LinkRendezvousUpdate(guest, provider, &guest_state, "guest", now^)
        MailboxUpdate(host_box, host, now^)
        MailboxUpdate(guest_box, guest, now^)
        if LinkPeerCount(host) == 1 && LinkPeerCount(guest) == 1 {
            return now^ - started
        }
    }
    return -1
}

MailboxStep :: proc(sim: ^Sim, delayed: ^DelayedBoard, a, b: ^Link, box_a, box_b: ^Mailbox, now: ^i64) {
    now^ += 10
    sim.now_ms = now^
    DelayedAdvance(delayed, now^)
    LinkUpdate(a, now^)
    LinkUpdate(b, now^)
    MailboxUpdate(box_a, a, now^)
    MailboxUpdate(box_b, b, now^)
}

// Two symmetric NATs with random ports: no punching can work (SimExpected says so), the notes of a room that needs a second to show a write
// are the only way, and a reliable message still gets through both ways.
@(test)
SimMailboxSymmetricTest :: proc(t: ^testing.T) {
    sim: ^Sim = new(Sim)
    defer free(sim)
    SimInit(sim)
    host_link: ^Link = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.SYMMETRIC_RANDOM))))
    guest_link: ^Link = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.SYMMETRIC_RANDOM))))
    defer free(host_link)
    defer free(guest_link)
    delayed: ^DelayedBoard = new(DelayedBoard)
    defer free(delayed)
    delayed.delay_ms = 1000
    host_box, guest_box: ^Mailbox = new(Mailbox), new(Mailbox)
    defer free(host_box)
    defer free(guest_box)

    now: i64
    took: i64 = SimConnectMailbox(sim, host_link, guest_link, &now, delayed, host_box, guest_box)
    testing.expectf(t, took >= 0, "not connected through the mailbox")
    if took < 0 {
        return
    }
    testing.expect_value(t, LinkPeerPath(host_link, 0), PeerPath.MAILBOX)
    testing.expect_value(t, LinkPeerPath(guest_link, 0), PeerPath.MAILBOX)

    message: [5]byte = {'h', 'e', 'l', 'l', 'o'}
    sent_at: i64 = now
    testing.expect(t, LinkSend(guest_link, 0, message[:], true, now))
    buffer: [MAX_PAYLOAD]byte
    got_host: bool
    for now - sent_at < 20000 && !got_host {
        MailboxStep(sim, delayed, host_link, guest_link, host_box, guest_box, &now)
        _, length, ok := LinkReceive(host_link, buffer[:])
        got_host = ok && string(buffer[:length]) == "hello"
    }
    testing.expect(t, got_host)
    to_host: i64 = now - sent_at
    reply: [5]byte = {'w', 'o', 'r', 'l', 'd'}
    sent_at = now
    testing.expect(t, LinkSend(host_link, 0, reply[:], true, now))
    got_guest: bool
    for now - sent_at < 20000 && !got_guest {
        MailboxStep(sim, delayed, host_link, guest_link, host_box, guest_box, &now)
        _, length, ok := LinkReceive(guest_link, buffer[:])
        got_guest = ok && string(buffer[:length]) == "world"
    }
    testing.expect(t, got_guest)
    // still the mailbox, still connected, nobody gave up during the wait
    testing.expect_value(t, LinkPeerPath(guest_link, 0), PeerPath.MAILBOX)
    testing.expect_value(t, LinkPeerCount(host_link), 1)
    testing.expect_value(t, LinkPeerCount(guest_link), 1)
    testing.expectf(t, to_host < 8000 && now - sent_at < 8000, "slow: connect %v ms, message %v ms, reply %v ms", took, to_host, now - sent_at)
}

// Where a direct path exists it wins: two members behind friendly NATs use the mailbox only as long as the punching needs, then the
// connection moves to the direct address.
@(test)
SimMailboxDirectWinsTest :: proc(t: ^testing.T) {
    sim: ^Sim = new(Sim)
    defer free(sim)
    SimInit(sim)
    host_link: ^Link = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.PORT_RESTRICTED))))
    guest_link: ^Link = SimLink(SimAddHost(sim, SimAddNat(sim, SimConfigOf(.ADDRESS_RESTRICTED))))
    defer free(host_link)
    defer free(guest_link)
    delayed: ^DelayedBoard = new(DelayedBoard)
    defer free(delayed)
    delayed.delay_ms = 1000
    host_box, guest_box: ^Mailbox = new(Mailbox), new(Mailbox)
    defer free(host_box)
    defer free(guest_box)

    now: i64
    testing.expect(t, SimConnectMailbox(sim, host_link, guest_link, &now, delayed, host_box, guest_box) >= 0)
    for _ in 0 ..< 1500 {
        MailboxStep(sim, delayed, host_link, guest_link, host_box, guest_box, &now)
    }
    testing.expect_value(t, LinkPeerPath(host_link, 0), PeerPath.DIRECT)
    testing.expect_value(t, LinkPeerPath(guest_link, 0), PeerPath.DIRECT)
}

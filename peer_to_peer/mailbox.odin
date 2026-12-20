package p2p

import "core:net"
import "core:hash"
import "core:mem"

// The mailbox: a last resort for two members that no direct path and no relay connects (two symmetric NATs, or no relay allowed). The
// datagrams of the Link travel as notes of the rendezvous room (a Freenet room, or a RendezvousBoard in a test), so the same room that
// brought the two together carries their messages, slowly: a round trip is a few seconds, a few kB fit, which is enough for text.
//
//     mailbox := new(Mailbox)                                    // about 30 kB: heap or global
//     MailboxBegin(mailbox, rendezvous, "room name", link)       // before the gathering ends, so the invite carries the address
//     // every frame, after LinkUpdate:
//     MailboxUpdate(mailbox, link, now_ms)
//
// Link side (mailbox_link.odin): the invites carry MailboxEndpoint(link id) as one more candidate; a datagram sent to such an address
// lands in `MailboxSend`, a datagram read from a note goes back with LinkMailboxReceive. Everything else (punching, order, resends,
// the direct path taking over when it opens) is the Link's own.
//
// A room has 32 notes in total (freenet ROOM_NOTES_MAX). The mailbox should have a room of its own, not the one of the invites (FreenetMailbox in rendezvous_freenet.odin does that: the room named by a hash of the invite room, opened only when a path needs it). Each direction between two members owns a small ring
// of note keys that is written over, never grown: MAILBOX_NOTE_BUDGET notes for all directions together, shared out by the members in
// use (one other member: 4 notes each way, more: 3). Notes are written only by directions that send, so a star of a host and 4 busy guests (4 x (3 + 4) = 28 notes) or a full mesh of 3 fits the 32; beyond that the room replaces its oldest notes (a loss for the Link to resend, never a refusal). A flush that holds more bytes than the ring keeps the newest datagrams;
// the Link resends what matters and a loss is only a delay.
//
// Note: tag byte, sender id, receiver id, batch number, chunk index, chunk count, then the chunk of the batch (datagrams, each u16 length
// first). A batch is delivered when all its chunks are in the room and a newer one than the last delivered; an older or partial one is
// skipped. The key of a note is tagged with 01 in the top two bits (invite 1x, reply 00, see RendezvousReplyKey), and is the hash of
// sender, receiver and ring place, so a rewrite replaces the chunk of the batch before.

MAILBOX_NOTE_MAX :: 512             // the note size of the room contract (freenet ROOM_NOTE_MAX)
MAILBOX_HEADER :: 1 + 4 + 4 + 4 + 1 + 1
MAILBOX_CHUNK :: MAILBOX_NOTE_MAX - MAILBOX_HEADER
MAILBOX_MAGIC :: 0xB7
MAILBOX_PEERS :: MAX_PEERS
MAILBOX_SLOTS_MAX :: 4              // notes of one direction when it is alone
MAILBOX_NOTES_PER_FLUSH :: MAILBOX_SLOTS_MAX
MAILBOX_NOTE_BUDGET :: 32           // notes of all mailbox directions together when every one is busy: the room of the mailbox is its own (rendezvous_freenet.odin), all 32 notes
MAILBOX_SLOTS_MIN :: 3              // a datagram of the Link is up to ~1050 bytes: three chunks, or it could never pass
MAILBOX_IDLE_MS :: 120000           // a direction that sent nothing this long no longer counts for the share of notes (its batch number is kept: the receiver only takes newer ones)
MAILBOX_OUT_MAX :: MAILBOX_SLOTS_MAX * MAILBOX_CHUNK
MAILBOX_SCAN :: 3 * MAILBOX_SLOTS_MAX * 2
MAILBOX_FLUSH_MS :: 700             // notes of one direction are written this often at most
MAILBOX_POLL_MS :: 600
MAILBOX_ACTIVE_MS :: 30000          // "in use" for the program (poll faster) this long after the last datagram

MailboxOut :: struct {
    used: bool,
    id: u32,                        // the receiver
    length: int,                    // bytes of frames [u16 length][datagram]
    data: [MAILBOX_OUT_MAX]byte,
    next_batch: u32,
    slot_next: int,
    sent_ms: i64,                   // last datagram queued
}

MailboxSource :: struct {
    used: bool,
    id: u32,
    last_batch: u32,                // newest batch delivered; a new sender starts at 0, so "none" is the one before
}

MailboxChunk :: struct {
    used: bool,
    source: u32,
    batch: u32,
    index: u8,
    count: u8,
    length: int,
    data: [MAILBOX_CHUNK]byte,
}

Mailbox :: struct {
    rendezvous: Rendezvous,
    room: [RENDEZVOUS_ROOM_MAX]byte,
    room_length: int,
    me: u32,
    flush_ms: i64,                  // settings, set after MailboxBegin if the defaults do not fit
    poll_ms: i64,
    flushed_ms: i64,
    polled_ms: i64,
    now_ms: i64,
    active_ms: i64,
    sent_datagrams: int,
    received_datagrams: int,
    writers: int,                   // members whose notes the last poll saw in the room, ourselves not counted (a guest sees only its own direction, the room shows the crowd)
    out: [MAILBOX_PEERS]MailboxOut,
    sources: [MAILBOX_PEERS]MailboxSource,
    scan: [MAILBOX_SCAN]MailboxChunk,
}

// Starts the mailbox of `link` in the room `room` (the same room the rendezvous uses). `mailbox` must not move afterwards: the link
// keeps its address. Call it before the gathering of the link is done, or the invites have no mailbox address (a candidate added
// later reaches only the invites made after).
MailboxBegin :: proc(mailbox: ^Mailbox, rendezvous: Rendezvous, room: string, link: ^Link) {
    assert(len(room) > 0 && len(room) <= RENDEZVOUS_ROOM_MAX)
    mem.zero_item(mailbox)
    mailbox.rendezvous = rendezvous
    mailbox.room_length = len(room)
    copy(mailbox.room[:], room)
    mailbox.me = link.id
    mailbox.flush_ms = MAILBOX_FLUSH_MS
    mailbox.poll_ms = MAILBOX_POLL_MS
    mailbox.flushed_ms = LONG_AGO
    mailbox.polled_ms = LONG_AGO
    mailbox.active_ms = LONG_AGO
    LinkMailboxSet(link, mailbox, MailboxSend)
}

// True while datagrams went through the mailbox lately: the program may poll its room faster meanwhile (LightSetPollMs).
MailboxActive :: proc(mailbox: ^Mailbox, now_ms: i64) -> bool {
    return now_ms - mailbox.active_ms < MAILBOX_ACTIVE_MS
}

// The key of the note in ring place `slot` for the direction `source` to `target`: 01 in the top bits, never the key of an invite or reply.
MailboxKey :: proc(source: u32, target: u32, slot: int) -> u32 {
    bytes: [12]byte
    PutU32BE(bytes[0:], source)
    PutU32BE(bytes[4:], target)
    PutU32BE(bytes[8:], u32(slot))
    return 0x4000_0000 | hash.crc32(bytes[:]) & 0x3FFF_FFFF
}

// The datagram `data` for the member at `to` (a MailboxEndpoint): kept for the next flush. A control datagram replaces the one of its kind
// that still waits (the newest acknowledgement says it all); when the ring is full the oldest datagrams go.
MailboxSend :: proc(user: rawptr, to: net.Endpoint, data: []byte) {
    mailbox: ^Mailbox = cast(^Mailbox)user
    id, ok := MailboxEndpointId(to)
    if !ok || id == mailbox.me || len(data) < 2 || len(data) + 2 > MAILBOX_OUT_MAX {
        return
    }
    out: ^MailboxOut = mailboxOutFor(mailbox, id)
    if out == nil {
        return
    }
    kind: PacketKind = PacketKind(data[1])
    #partial switch kind {
    case .PUNCH, .PUNCH_ACK, .ACK, .PROBE, .PROBE_ACK:
        at: int
        for at < out.length {
            size: int = 2 + int(GetU16BE(out.data[at:]))
            if out.data[at + 2 + 1] == u8(kind) {
                mailboxOutRemove(out, at, size)
                continue
            }
            at += size
        }
    }
    for out.length + 2 + len(data) > MAILBOX_OUT_MAX {
        mailboxOutRemove(out, 0, 2 + int(GetU16BE(out.data[:])))
    }
    PutU16BE(out.data[out.length:], u16(len(data)))
    copy(out.data[out.length + 2:], data)
    out.length += 2 + len(data)
    out.sent_ms = mailbox.now_ms
    mailbox.sent_datagrams += 1
    mailbox.active_ms = mailbox.now_ms
}

@(private = "file")
mailboxOutFor :: proc(mailbox: ^Mailbox, id: u32) -> ^MailboxOut {
    free: ^MailboxOut
    for &out in mailbox.out {
        if out.used && out.id == id {
            return &out
        }
        if !out.used && free == nil {
            free = &out
        }
    }
    if free != nil {
        free.used = true
        free.id = id
        free.length = 0
        free.next_batch = 0
        free.slot_next = 0
        free.sent_ms = mailbox.now_ms
    }
    return free
}

@(private = "file")
mailboxOutRemove :: proc(out: ^MailboxOut, at: int, size: int) {
    copy(out.data[at:], out.data[at + size:out.length])
    out.length -= size
}

// Writes the notes that are due and reads the room: call it every frame after LinkUpdate (it delivers into the link, which handles it at its next update).
MailboxUpdate :: proc(mailbox: ^Mailbox, link: ^Link, now_ms: i64) {
    mailbox.now_ms = now_ms
    if now_ms - mailbox.flushed_ms >= mailbox.flush_ms {
        waiting: bool
        for &out in mailbox.out {
            if out.used && out.length > 0 {
                waiting = true
                mailboxFlush(mailbox, &out)
            }
        }
        if waiting {
            mailbox.flushed_ms = now_ms
        }
    }
    if now_ms - mailbox.polled_ms >= mailbox.poll_ms {
        mailbox.polled_ms = now_ms
        mailboxPoll(mailbox, link)
    }
}

// Notes of one direction of a member that talks to `others` members: all of them in a mesh write others * (others + 1) directions, the budget
// is shared out, at least the three notes of a whole datagram, at most the ring. Only busy directions write and count.
MailboxSlots :: proc(others: int) -> int {
    return clamp(MAILBOX_NOTE_BUDGET / max(others * (others + 1), 1), MAILBOX_SLOTS_MIN, MAILBOX_SLOTS_MAX)
}

@(private = "file")
mailboxFlush :: proc(mailbox: ^Mailbox, out: ^MailboxOut) {
    used: int
    for &other in mailbox.out {
        used += int(other.used && mailbox.now_ms - other.sent_ms < MAILBOX_IDLE_MS)
    }
    // the room shows how many others write: a guest talks to one member but shares the 32 notes with all of them
    slots: int = MailboxSlots(max(used, mailbox.writers))
    room: string = string(mailbox.room[:mailbox.room_length])
    // what does not fit the ring goes: the newest datagrams are the ones that still matter
    for out.length > slots * MAILBOX_CHUNK {
        mailboxOutRemove(out, 0, 2 + int(GetU16BE(out.data[:])))
    }
    count: int = (out.length + MAILBOX_CHUNK - 1) / MAILBOX_CHUNK
    batch: u32 = out.next_batch
    out.next_batch += 1                 // also after a failure: chunks of a half written batch must never complete a later one
    note: [MAILBOX_NOTE_MAX]byte
    for i in 0 ..< count {
        note[0] = MAILBOX_MAGIC
        PutU32BE(note[1:], mailbox.me)
        PutU32BE(note[5:], out.id)
        PutU32BE(note[9:], batch)
        note[13] = u8(i)
        note[14] = u8(count)
        length: int = min(MAILBOX_CHUNK, out.length - i * MAILBOX_CHUNK)
        copy(note[MAILBOX_HEADER:], out.data[i * MAILBOX_CHUNK:i * MAILBOX_CHUNK + length])
        key: u32 = MailboxKey(mailbox.me, out.id, (out.slot_next + i) % slots)
        if !mailbox.rendezvous.post(mailbox.rendezvous.user, room, key, note[:MAILBOX_HEADER + length]) {
            return                      // the data stays for the next flush
        }
    }
    out.slot_next = (out.slot_next + count) % slots
    out.length = 0
}

@(private = "file")
mailboxPoll :: proc(mailbox: ^Mailbox, link: ^Link) {
    room: string = string(mailbox.room[:mailbox.room_length])
    for &chunk in mailbox.scan {
        chunk.used = false
    }
    note: [MAILBOX_NOTE_MAX]byte
    seen: [MAILBOX_PEERS]u32
    seen_count: int
    for index in 0 ..< 64 {
        length, ok := mailbox.rendezvous.fetch(mailbox.rendezvous.user, room, index, note[:])
        if !ok {
            break
        }
        if length < MAILBOX_HEADER || note[0] != MAILBOX_MAGIC {
            continue
        }
        source: u32 = GetU32BE(note[1:])
        if source != mailbox.me {
            known: bool
            for i in 0 ..< seen_count {
                known ||= seen[i] == source
            }
            if !known && seen_count < len(seen) {
                seen[seen_count] = source
                seen_count += 1
            }
        }
        if GetU32BE(note[5:]) != mailbox.me {
            continue
        }
        batch: u32 = GetU32BE(note[9:])
        position: u8 = note[13]
        count: u8 = note[14]
        if source == mailbox.me || count == 0 || count > MAILBOX_SLOTS_MAX || position >= count {
            continue
        }
        state: ^MailboxSource = mailboxSourceFor(mailbox, source)
        if state == nil || i32(batch - state.last_batch) <= 0 {
            continue                    // delivered already, or old
        }
        for &chunk in mailbox.scan {
            if !chunk.used {
                chunk = {used = true, source = source, batch = batch, index = position, count = count, length = length - MAILBOX_HEADER}
                copy(chunk.data[:], note[MAILBOX_HEADER:length])
                break
            }
        }
    }
    mailbox.writers = seen_count
    for &state in mailbox.sources {
        if state.used {
            mailboxDeliver(mailbox, link, &state)
        }
    }
}

@(private = "file")
mailboxSourceFor :: proc(mailbox: ^Mailbox, id: u32) -> ^MailboxSource {
    free: ^MailboxSource
    for &state in mailbox.sources {
        if state.used && state.id == id {
            return &state
        }
        if !state.used && free == nil {
            free = &state
        }
    }
    if free != nil {
        free^ = {used = true, id = id, last_batch = 0xFFFF_FFFF}
    }
    return free
}

// The complete batches of one sender, oldest first; a partial one stays for the next poll unless a newer one is complete.
@(private = "file")
mailboxDeliver :: proc(mailbox: ^Mailbox, link: ^Link, state: ^MailboxSource) {
    for {
        oldest: ^MailboxChunk
        for &chunk in mailbox.scan {
            if chunk.used && chunk.source == state.id && i32(chunk.batch - state.last_batch) > 0 {
                if oldest == nil || i32(chunk.batch - oldest.batch) < 0 {
                    oldest = &chunk
                }
            }
        }
        if oldest == nil {
            return
        }
        batch: u32 = oldest.batch
        count: int = int(oldest.count)
        have: [MAILBOX_SLOTS_MAX]^MailboxChunk
        for &chunk in mailbox.scan {
            if chunk.used && chunk.source == state.id && chunk.batch == batch && int(chunk.count) == count {
                have[chunk.index] = &chunk
            }
        }
        complete: bool = true
        for i in 0 ..< count {
            complete &&= have[i] != nil
        }
        if !complete {
            // not (yet) all there: step over it, a newer complete batch makes it obsolete, otherwise it is waited for
            for &chunk in mailbox.scan {
                if chunk.used && chunk.source == state.id && chunk.batch == batch {
                    chunk.used = false
                }
            }
            continue
        }
        bytes: [MAILBOX_OUT_MAX]byte
        length: int
        for i in 0 ..< count {
            copy(bytes[length:], have[i].data[:have[i].length])
            length += have[i].length
            have[i].used = false
        }
        state.last_batch = batch
        mailbox.active_ms = mailbox.now_ms
        at: int
        for at + 2 <= length {
            size: int = int(GetU16BE(bytes[at:]))
            if size > length - at - 2 {
                break
            }
            if LinkMailboxReceive(link, MailboxEndpoint(state.id), bytes[at + 2:at + 2 + size]) {
                mailbox.received_datagrams += 1
            }
            at += 2 + size
        }
    }
}

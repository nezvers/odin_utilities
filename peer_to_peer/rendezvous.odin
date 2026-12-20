package p2p

// Rendezvous: how two programs that know only a room name find each other, with the place that keeps the notes left open. The Link
// needs nothing but two things from such a place: "leave this note in the room" and "read the notes of the room". The DERP relay
// does it with packets (derp_link.odin, `LinkDerpFind`), a pasted code does it by hand; this is the third shape: a board with
// notes, which fits anything that stores small values by key (a Freenet contract, a database row, a web server, a shared file).
//
// A note is an invite in binary form (`InviteToBinary`). The host's note has the key of its link id with the top bit set, a guest's reply
// the key of its link id with the top two bits clear (the mailbox notes of mailbox.odin have 01 there), so a member that posts again replaces its own note and two hosts leave two notes (the hosts see each
// other: `RendezvousState.rival`). A provider keeps what it was given and hands it out in any order.
//
// The room name is the secret of the room (the host's note holds the session secret, as every invite does): a provider that makes
// notes readable to everybody who knows the name must derive its address from a hash of it, as `DerpChannelKey` does.

RENDEZVOUS_ROOM_MAX :: 64
RENDEZVOUS_POST_MS :: 1000                  // a note is left again this often (the previous one may have been lost or aged out)
RENDEZVOUS_POLL_MS :: 500
RENDEZVOUS_NOTE_MAX :: 512                  // a room holds notes up to this (mailbox notes are full ones: a smaller buffer would end the scan)
@(private)
LONG_AGO :: i64(-1) << 40                   // not min(i64): now - min overflows

Rendezvous :: struct {
    user: rawptr,
    // Leaves the note `key` of `room`, replacing the earlier one with that key. False when it could not be left now (try again later).
    post: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool,
    // Note number `index` (0 and up, any order, stable while nothing is posted) of `room`. Not ok past the last one.
    fetch: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool),
    // Optional: whether the writer of note `index` (numbered as in `fetch`) was seen renewing it, so it is there now and not a note that a writer that left
    // keeps until the board forgets it. Without it a host cannot tell a second host from an old note (see `RendezvousState.rival`).
    live: proc(user: rawptr, room: string, index: int) -> bool,
}

RendezvousState :: struct {
    room: [RENDEZVOUS_ROOM_MAX]byte,
    room_length: int,
    post_ms: i64,
    poll_ms: i64,
    // Host: the id of another host's invite (0 = none seen). With `Rendezvous.live` it must have been seen renewed; without it invites that were there at the
    // first poll are not counted: a host that stopped leaves its note until the board forgets it, and the guest search before hosting would have joined a live one.
    rival: u32,
    first_ms: i64,                  // guest: when it first looked in the room
    polled: bool,
    stale: [RENDEZVOUS_STALE_MAX]u32,
    stale_count: int,
}

RENDEZVOUS_STALE_MAX :: 8
RENDEZVOUS_LIVE_WAIT_MS :: 8000            // a guest waits this long for a renewed invite before it tries an old one

RendezvousBegin :: proc(state: ^RendezvousState, room: string) {
    assert(len(room) > 0 && len(room) <= RENDEZVOUS_ROOM_MAX)
    state^ = {}
    state.room_length = len(room)
    copy(state.room[:], room)
    state.post_ms = LONG_AGO
    state.poll_ms = LONG_AGO
}

// The key of a guest's note: its link id with the top two bits clear (never 0).
RendezvousReplyKey :: proc(link: ^Link) -> u32 {
    key: u32 = link.id & 0x3fff_ffff
    return key if key != 0 else 1
}

// The key of a host's note: its link id with the top bit set.
RendezvousHostKey :: proc(link: ^Link) -> u32 {
    return link.id | 0x8000_0000
}

// Call it every frame after LinkUpdate, once the gathering is done. A link without a role looks for the host's note and joins it; a
// guest leaves its reply until the host connected; a host leaves its invite and accepts the replies it finds. Which of the three it
// is follows from the link: LinkHost before the first call makes it the host.
LinkRendezvousUpdate :: proc(link: ^Link, rendezvous: Rendezvous, state: ^RendezvousState, name: string, now_ms: i64) {
    if !LinkGathered(link) || rendezvous.post == nil || rendezvous.fetch == nil {
        return
    }
    room: string = string(state.room[:state.room_length])
    note: [RENDEZVOUS_NOTE_MAX]byte
    switch link.role {
    case .NONE:
        if now_ms - state.poll_ms < RENDEZVOUS_POLL_MS {
            return
        }
        state.poll_ms = now_ms
        if state.first_ms == 0 {
            state.first_ms = now_ms
        }
        // a note that was never seen renewed may be left by a host that stopped (the room keeps it up to 30 s, and a member that opens again meets its
        // own old one): such a note is taken only when no renewed one showed up for RENDEZVOUS_LIVE_WAIT_MS
        accept_unrenewed: bool = rendezvous.live == nil || now_ms - state.first_ms >= RENDEZVOUS_LIVE_WAIT_MS
        for index in 0 ..< 64 {
            length, ok := rendezvous.fetch(rendezvous.user, room, index, note[:])
            if !ok {
                break
            }
            invite, valid := InviteFromBinary(note[:length])
            if valid && invite.kind == .INVITE && !accept_unrenewed && !rendezvous.live(rendezvous.user, room, index) {
                continue
            }
            if valid && invite.kind == .INVITE && LinkJoin(link, invite, name, now_ms) {
                state.post_ms = LONG_AGO
                return
            }
        }
    case .GUEST:
        peer: ^Peer = &link.peers[0]
        if peer.state == .FAILED {
            LinkPeerRetry(link, 0, now_ms)
        }
        if peer.state == .CONNECTED || now_ms - state.post_ms < RENDEZVOUS_POST_MS {
            return
        }
        state.post_ms = now_ms
        count: int = InviteToBinary(LinkMakeInvite(link), note[:])
        if count > 0 {
            rendezvous.post(rendezvous.user, room, RendezvousReplyKey(link), note[:count])
        }
    case .HOST:
        if now_ms - state.post_ms >= RENDEZVOUS_POST_MS {
            state.post_ms = now_ms
            count: int = InviteToBinary(LinkMakeInvite(link), note[:])
            if count > 0 {
                rendezvous.post(rendezvous.user, room, RendezvousHostKey(link), note[:count])
            }
        }
        if now_ms - state.poll_ms < RENDEZVOUS_POLL_MS {
            return
        }
        state.poll_ms = now_ms
        for index in 0 ..< 64 {
            length, ok := rendezvous.fetch(rendezvous.user, room, index, note[:])
            if !ok {
                break
            }
            reply, valid := InviteFromBinary(note[:length])
            if valid && reply.kind == .REPLY {
                LinkAcceptReply(link, reply, now_ms)
            }
            if valid && reply.kind == .INVITE && reply.id != link.id {
                if rendezvous.live != nil {
                    if rendezvous.live(rendezvous.user, room, index) {
                        state.rival = reply.id                  // renewed in front of us: a host that is running, however long ago it started
                    }
                } else {
                    rendezvousRival(state, reply.id)
                }
            }
        }
        state.polled = true
    }
}

@(private)
rendezvousRival :: proc(state: ^RendezvousState, id: u32) {
    for i in 0 ..< state.stale_count {
        if state.stale[i] == id {
            return
        }
    }
    if !state.polled {
        if state.stale_count < RENDEZVOUS_STALE_MAX {
            state.stale[state.stale_count] = id
            state.stale_count += 1
        }
        return
    }
    state.rival = id
}

// ---------------------------------------------------------------------------------------------------------------- board in memory

BOARD_NOTES :: 32

BoardNote :: struct {
    used: bool,
    room: [RENDEZVOUS_ROOM_MAX]byte,
    room_length: int,
    key: u32,
    length: int,
    data: [RENDEZVOUS_NOTE_MAX]byte,
}

// A board that lives in the program: the provider for tests and for several links in one process. Fixed capacity, `post` fails when full.
RendezvousBoard :: struct {
    notes: [BOARD_NOTES]BoardNote,
}

RendezvousBoardProvider :: proc(board: ^RendezvousBoard) -> Rendezvous {
    return {user = board, post = RendezvousBoardPost, fetch = RendezvousBoardFetch}
}

RendezvousBoardPost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    board: ^RendezvousBoard = cast(^RendezvousBoard)user
    if len(data) > RENDEZVOUS_NOTE_MAX || len(room) > RENDEZVOUS_ROOM_MAX {
        return false
    }
    free_slot: int = -1
    for i in 0 ..< BOARD_NOTES {
        note: ^BoardNote = &board.notes[i]
        if !note.used {
            if free_slot < 0 {
                free_slot = i
            }
            continue
        }
        if note.key == key && string(note.room[:note.room_length]) == room {
            free_slot = i
            break
        }
    }
    if free_slot < 0 {
        return false
    }
    note: ^BoardNote = &board.notes[free_slot]
    note.used = true
    note.room_length = len(room)
    copy(note.room[:], room)
    note.key = key
    note.length = len(data)
    copy(note.data[:], data)
    return true
}

RendezvousBoardFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    board: ^RendezvousBoard = cast(^RendezvousBoard)user
    seen: int
    for i in 0 ..< BOARD_NOTES {
        note: ^BoardNote = &board.notes[i]
        if !note.used || string(note.room[:note.room_length]) != room {
            continue
        }
        if seen == index {
            if len(out) < note.length {
                return 0, false
            }
            copy(out, note.data[:note.length])
            return note.length, true
        }
        seen += 1
    }
    return 0, false
}

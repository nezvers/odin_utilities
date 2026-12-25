package p2p

// Pairing in a rendezvous room (design: PAIRING.md, the exchange itself is pair.odin). Two programs that know the same short code
// meet in the room `pair:<number>` (the number is public, the words are the password), swap the two messages of the key exchange,
// then each leaves its own `Invite` sealed with the key and its confirmation tag. A wrong code shows as a note that does not open:
// `.WRONG_CODE`, once, and the pairing is over (a room is for one attempt: whoever guessed wrong has had its guess). A third
// program in the room is told `.ROOM_FULL`. Nothing here allocates: the caller gives the random bytes and the board.
//
//   PairRoomBegin(&room, "7", "7-crossover-clockwork", "my app", entropy[:], my_invite)
//   each frame: PairRoomUpdate(&room, rendezvous, now_ms), until room.state is DONE or an error; room.theirs is the other's Invite.
//
// Limits: the room must hold two notes of each side (`RendezvousBoard` does; a provider that keeps one note per room could not);
// a bogus first message (somebody who is not the peer) ends the pairing as `.WRONG_CODE`, as in magic-wormhole: the person starts
// over with a new number.

PAIR_ROOM_ENTROPY :: PAIR_ENTROPY_SIZE + 4 + BOX_NONCE_SIZE        // for the exchange, the side id, the nonce of the seal

PAIR_NOTE_MESSAGE :: u8(1)
PAIR_NOTE_SEALED :: u8(2)
PAIR_NOTE_HEADER :: 1 + 4                                           // type, side id
PAIR_PAYLOAD_MAX :: 96                                              // opaque bytes that ride in the sealed note (a group name and password)
PAIR_SEALED_PLAIN_MAX :: PAIR_TAG_SIZE + 1 + PAIR_PAYLOAD_MAX + CODE_BINARY_MAX
#assert(PAIR_NOTE_HEADER + BOX_NONCE_SIZE + BOX_AUTH_SIZE + PAIR_SEALED_PLAIN_MAX <= RENDEZVOUS_NOTE_MAX)

PairRoomState :: enum {
    IDLE,
    WAITING_MESSAGE,        // our message is in the room, the other's is not yet
    WAITING_SEALED,         // the key is made, our sealed invite is in the room, the other's is not yet
    DONE,                   // room.theirs is the other's invite
    WRONG_CODE,             // the other's note did not open or its tag was wrong: another code, or somebody in between
    ROOM_FULL,              // more than two sides left a message
    TAKEN,                  // a host found notes of others in the room before it said its code: PairHost tries another number
    BROKEN,                 // a note that makes no sense (damaged, an invite that does not read)
}

PairRoom :: struct {
    state: PairRoomState,
    room: [RENDEZVOUS_ROOM_MAX]byte,
    room_length: int,
    side: u32,                                  // ours, never 0, 30 bits
    other: u32,                                 // the side whose message we took
    pair: Pair,
    key: [PAIR_KEY_SIZE]byte,
    nonce: [BOX_NONCE_SIZE]byte,
    message_note: [PAIR_NOTE_HEADER + PAIR_MESSAGE_SIZE]byte,
    sealed_note: [RENDEZVOUS_NOTE_MAX]byte,
    sealed_length: int,
    post_turn: bool,                            // which of the two notes is left next
    sealed_posted: bool,                        // our sealed note has been left once: only then is the other's read, else a program that
                                                // finished first would leave without ever handing over its own invite
    post_ms: i64,
    poll_ms: i64,
    theirs: Invite,
    payload: [PAIR_PAYLOAD_MAX]byte,            // ours, set by PairRoomPayload before the first update
    payload_length: int,
    their_payload: [PAIR_PAYLOAD_MAX]byte,      // the other's, valid when the state is DONE
    their_payload_length: int,
}

// Bytes the other side gets together with our invite, sealed with it (before the first PairRoomUpdate). False when they are too long.
PairRoomPayload :: proc(room: ^PairRoom, payload: []byte) -> bool {
    if len(payload) > PAIR_PAYLOAD_MAX {
        return false
    }
    copy(room.payload[:], payload)
    room.payload_length = len(payload)
    return true
}

// `number` is the public part of the code, `code` the whole text ("7-crossover-clockwork"), `entropy` PAIR_ROOM_ENTROPY random bytes.
// Our invite goes into the sealed note once the key exists; false when the number does not fit a room name.
PairRoomBegin :: proc(room: ^PairRoom, number: string, code: string, identity: string, entropy: []byte, invite: Invite) -> bool {
    assert(len(entropy) == PAIR_ROOM_ENTROPY)
    name_length: int = len("pair:") + len(number)
    if len(number) == 0 || name_length > RENDEZVOUS_ROOM_MAX {
        return false
    }
    room^ = {}
    copy(room.room[:], "pair:")
    copy(room.room[len("pair:"):], number)
    room.room_length = name_length
    for i in 0 ..< 4 {
        room.side = room.side << 8 | u32(entropy[PAIR_ENTROPY_SIZE + i])
    }
    room.side &= 0x3fff_ffff
    if room.side == 0 {
        room.side = 1
    }
    copy(room.nonce[:], entropy[PAIR_ENTROPY_SIZE + 4:])
    PairStart(&room.pair, code, identity, entropy[:PAIR_ENTROPY_SIZE])
    room.message_note[0] = PAIR_NOTE_MESSAGE
    PutU32BE(room.message_note[1:], room.side)
    copy(room.message_note[PAIR_NOTE_HEADER:], room.pair.message[:])

    // the sealed note is made when the key is known, but the invite is kept in it already (plain, until then) so that the caller's
    // copy need not live on: it is sealed in place by PairRoomSeal
    binary: [CODE_BINARY_MAX]byte
    length: int = InviteToBinary(invite, binary[:])
    if length == 0 {
        return false
    }
    copy(room.sealed_note[PAIR_NOTE_HEADER + BOX_NONCE_SIZE + BOX_AUTH_SIZE + PAIR_TAG_SIZE:], binary[:length])
    room.sealed_length = length
    room.post_ms = LONG_AGO
    room.poll_ms = LONG_AGO
    room.state = .WAITING_MESSAGE
    return true
}

// Seals [tag][payload length][payload][invite] under the key into `sealed_note`: [type][side][nonce][auth][ciphertext].
@(private = "file")
PairRoomSeal :: proc(room: ^PairRoom) {
    plain: [PAIR_SEALED_PLAIN_MAX]byte
    tag: [PAIR_TAG_SIZE]byte = PairTag(&room.pair, room.key)
    copy(plain[:], tag[:])
    invite_at: int = PAIR_NOTE_HEADER + BOX_NONCE_SIZE + BOX_AUTH_SIZE + PAIR_TAG_SIZE
    plain[PAIR_TAG_SIZE] = u8(room.payload_length)
    copy(plain[PAIR_TAG_SIZE + 1:], room.payload[:room.payload_length])
    payload_end: int = PAIR_TAG_SIZE + 1 + room.payload_length
    copy(plain[payload_end:], room.sealed_note[invite_at:invite_at + room.sealed_length])
    room.sealed_note[0] = PAIR_NOTE_SEALED
    PutU32BE(room.sealed_note[1:], room.side)
    copy(room.sealed_note[PAIR_NOTE_HEADER:], room.nonce[:])
    total: int = payload_end + room.sealed_length
    BoxSeal(room.sealed_note[PAIR_NOTE_HEADER + BOX_NONCE_SIZE:], plain[:total], room.nonce, BoxKey(room.key))
    room.sealed_length = total + BOX_AUTH_SIZE + BOX_NONCE_SIZE        // now: what follows the header
}

// Leaves our notes in the room, one at a time and in turns (see the comments inside). The sealed note goes first until it was left once: a
// side that had to wait for its turn held the other side up (a stall seen live between two networks).
PairRoomPost :: proc(room: ^PairRoom, rendezvous: Rendezvous, now_ms: i64) {
    name: string = string(room.room[:room.room_length])
    if now_ms - room.post_ms < RENDEZVOUS_POST_MS {
        return
    }
    room.post_ms = now_ms
    // the message stays in the room while we wait for the sealed note: a provider that was not ready when we first posted has
    // never held it (found live on Freenet: the side that read the other's message first moved on with its own message never
    // posted, and the other side waited for ever)
    // one note a time, taking turns: a provider on a network (Freenet) takes seconds for each and queues only a few
    room.post_turn = !room.post_turn
    sealed_state: bool = room.state == .WAITING_SEALED || room.state == .DONE
    if sealed_state && (room.post_turn || !room.sealed_posted) {
        if rendezvous.post(rendezvous.user, name, room.side | 0x8000_0000, room.sealed_note[:PAIR_NOTE_HEADER + room.sealed_length]) {
            room.sealed_posted = true
        }
    } else {
        rendezvous.post(rendezvous.user, name, room.side, room.message_note[:])
    }
}

// After DONE: renews our notes, so that a slow other side can still read them before they age out of the room.
PairRoomRefresh :: proc(room: ^PairRoom, rendezvous: Rendezvous, now_ms: i64) {
    if room.state == .DONE {
        PairRoomPost(room, rendezvous, now_ms)
    }
}

// Call it every frame (the board is polled every RENDEZVOUS_POLL_MS, our notes are left again every RENDEZVOUS_POST_MS).
PairRoomUpdate :: proc(room: ^PairRoom, rendezvous: Rendezvous, now_ms: i64) -> PairRoomState {
    if room.state != .WAITING_MESSAGE && room.state != .WAITING_SEALED {
        return room.state
    }
    name: string = string(room.room[:room.room_length])
    PairRoomPost(room, rendezvous, now_ms)
    if now_ms - room.poll_ms < RENDEZVOUS_POLL_MS {
        return room.state
    }
    room.poll_ms = now_ms

    note: [RENDEZVOUS_NOTE_MAX]byte
    if room.state == .WAITING_MESSAGE {
        // more than one other side in the room: it is for two, so nobody takes a message (which of them is the peer?)
        first: u32
        for index := 0; index < 64; index += 1 {
            length, ok := rendezvous.fetch(rendezvous.user, name, index, note[:])
            if !ok {
                break
            }
            if length != PAIR_NOTE_HEADER + PAIR_MESSAGE_SIZE || note[0] != PAIR_NOTE_MESSAGE || GetU32BE(note[1:]) == room.side {
                continue
            }
            side: u32 = GetU32BE(note[1:])
            if first == 0 {
                first = side
            } else if side != first {
                room.state = .ROOM_FULL
                return room.state
            }
        }
    }
    for index := 0; index < 64; index += 1 {
        length, ok := rendezvous.fetch(rendezvous.user, name, index, note[:])
        if !ok {
            break
        }
        if length < PAIR_NOTE_HEADER {
            continue
        }
        side: u32 = GetU32BE(note[1:])
        if side == room.side {
            continue
        }
        switch room.state {
        case .WAITING_MESSAGE:
            if note[0] != PAIR_NOTE_MESSAGE || length != PAIR_NOTE_HEADER + PAIR_MESSAGE_SIZE {
                continue
            }
            if room.other == 0 {
                room.other = side
                key, error := PairFinish(&room.pair, note[PAIR_NOTE_HEADER:length])
                if error != .NONE {
                    room.state = .WRONG_CODE if error == .BAD_ELEMENT else .BROKEN
                    return room.state
                }
                room.key = key
                PairRoomSeal(room)
                room.state = .WAITING_SEALED
                room.post_ms = LONG_AGO
            }
        case .WAITING_SEALED:
            if !room.sealed_posted || note[0] != PAIR_NOTE_SEALED || side != room.other || length < PAIR_NOTE_HEADER + BOX_NONCE_SIZE + BOX_AUTH_SIZE + PAIR_TAG_SIZE {
                continue
            }
            nonce: [BOX_NONCE_SIZE]byte
            copy(nonce[:], note[PAIR_NOTE_HEADER:])
            plain: [PAIR_SEALED_PLAIN_MAX]byte
            sealed: []byte = note[PAIR_NOTE_HEADER + BOX_NONCE_SIZE:length]
            if len(sealed) - BOX_AUTH_SIZE > len(plain) || !BoxOpen(plain[:], sealed, nonce, BoxKey(room.key)) {
                room.state = .WRONG_CODE
                return room.state
            }
            plain_length: int = len(sealed) - BOX_AUTH_SIZE
            if !PairTagOk(&room.pair, room.key, plain[:PAIR_TAG_SIZE]) {
                room.state = .WRONG_CODE
                return room.state
            }
            payload_length: int = int(plain[PAIR_TAG_SIZE]) if plain_length > PAIR_TAG_SIZE else PAIR_PAYLOAD_MAX + 1
            if payload_length > PAIR_PAYLOAD_MAX || PAIR_TAG_SIZE + 1 + payload_length > plain_length {
                room.state = .BROKEN
                return room.state
            }
            copy(room.their_payload[:], plain[PAIR_TAG_SIZE + 1:PAIR_TAG_SIZE + 1 + payload_length])
            room.their_payload_length = payload_length
            invite, invite_ok := InviteFromBinary(plain[PAIR_TAG_SIZE + 1 + payload_length:plain_length])
            if !invite_ok {
                room.state = .BROKEN
                return room.state
            }
            room.theirs = invite
            room.state = .DONE
            return room.state
        case .IDLE, .DONE, .WRONG_CODE, .ROOM_FULL, .TAKEN, .BROKEN:
        }
    }
    return room.state
}

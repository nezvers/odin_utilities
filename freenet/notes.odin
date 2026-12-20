package freenet

// The notes of a room: what the room contract stores and what every client of it keeps as its local copy (the client of a local node in
// `local_node`, the light node that talks to a gateway itself). One note per key, merged by the rule of the contract, so every client that
// reads the same states ends with the same notes. Pure data and rules: no sockets, so it also builds for the web.
//
// Stamps are the writer's wall clock in milliseconds and only order the notes of one key. How old a note is follows OUR clock: the time we first saw
// that stamp (`seen`), so computers whose clocks differ by minutes (a Steam Deck 92 s behind a PC, found 2026-12-20) still see each other. A note whose
// stamp is more than ROOM_NOTE_SKEW_MS behind our clock is a relic (a host that left long ago) and is not taken at all. A writer that is still
// there posts again before ROOM_NOTE_AGE_MS passes, which brings a new stamp.

import "core:time"

import blake3 "../openid_connect/blake3_hash"

ROOM_NOTES :: 32
ROOM_NOTE_MAX :: 512
ROOM_NOTE_AGE_MS :: 30_000
ROOM_NOTE_SKEW_MS :: 300_000
ROOM_NOTE_LIVE_MS :: 6_000              // a renewal this recent: the writer is still there (hosts renew every second, rooms are read every 0.6-3 s)

RoomNote :: struct {
    used: bool,
    key: u32,
    stamp: u64,
    seen: u64,                      // our wall clock when this stamp first arrived
    renewed: u64,                   // our wall clock at the last renewal
    updates: u32,                   // how often its writer replaced it with a newer stamp while we watched: a writer that is still there keeps doing it
    length: int,
    data: [ROOM_NOTE_MAX]u8,
}

RoomNotes :: struct {
    notes: [ROOM_NOTES]RoomNote,
}

// The parameter of a room's contract: a hash of its name (the node does not see the name).
RoomParameters :: proc(name: string) -> (parameters: [HASH_SIZE]u8) {
    hasher: blake3.Blake3Hasher
    blake3.Blake3Init(&hasher)
    prefix: string = "freenet-room-v1:"
    blake3.Blake3Update(&hasher, transmute([]u8)prefix)
    blake3.Blake3Update(&hasher, transmute([]u8)name)
    blake3.Blake3Final(&hasher, parameters[:])
    return
}

RoomWallMs :: proc() -> u64 {
    return u64(time.to_unix_nanoseconds(time.now()) / 1_000_000)
}

// Merges an encoded state (count u16, then per note key u32, stamp u64, length u16, bytes: the layout of the contract) into the cache.
RoomNotesMerge :: proc(notes: ^RoomNotes, state: []u8) {
    if len(state) < 2 {
        return
    }
    count: int = int(state[0]) | int(state[1]) << 8
    at: int = 2
    for _ in 0 ..< count {
        if at + 14 > len(state) {
            return
        }
        key: u32 = u32(state[at]) | u32(state[at + 1]) << 8 | u32(state[at + 2]) << 16 | u32(state[at + 3]) << 24
        stamp: u64
        for i in 0 ..< 8 {
            stamp |= u64(state[at + 4 + i]) << uint(8 * i)
        }
        length: int = int(state[at + 12]) | int(state[at + 13]) << 8
        at += 14
        if length > ROOM_NOTE_MAX || at + length > len(state) {
            return
        }
        RoomNotesPut(notes, key, stamp, state[at:at + length])
        at += length
    }
}

// The rule of the contract: per key the higher stamp wins, equal stamps the larger bytes. Full cache: the oldest note makes room.
RoomNotesPut :: proc(notes: ^RoomNotes, key: u32, stamp: u64, data: []u8) {
    now: u64 = RoomWallMs()
    updates: u32
    renewed: u64
    if now > stamp + ROOM_NOTE_SKEW_MS {
        return
    }
    free_slot: int = -1
    oldest: int = 0
    for i in 0 ..< ROOM_NOTES {
        note: ^RoomNote = &notes.notes[i]
        if !note.used {
            if free_slot < 0 {
                free_slot = i
            }
            continue
        }
        if note.key == key {
            if stamp < note.stamp {
                return
            }
            if stamp == note.stamp {
                now = note.seen
            }
            if stamp > note.stamp {
                updates = note.updates + 1
                renewed = now
            } else {
                updates, renewed = note.updates, note.renewed
            }
            free_slot = i
            break
        }
        if note.stamp < notes.notes[oldest].stamp || !notes.notes[oldest].used {
            oldest = i
        }
    }
    if free_slot < 0 {
        free_slot = oldest
    }
    note: ^RoomNote = &notes.notes[free_slot]
    note.used = true
    note.key = key
    note.stamp = stamp
    note.seen = now
    note.updates = updates
    note.renewed = renewed
    note.length = len(data)
    copy(note.data[:], data)
}

// The state that holds one note (what an update of the room carries): `buffer` has room for ROOM_NOTE_STATE_MAX bytes.
ROOM_NOTE_STATE_MAX :: 16 + ROOM_NOTE_MAX
RoomNoteState :: proc(buffer: []u8, key: u32, stamp: u64, data: []u8) -> []u8 {
    assert(len(buffer) >= ROOM_NOTE_STATE_MAX && len(data) <= ROOM_NOTE_MAX)
    buffer[0], buffer[1] = 1, 0
    for i in 0 ..< 4 {
        buffer[2 + i] = u8(key >> uint(8 * i))
    }
    for i in 0 ..< 8 {
        buffer[6 + i] = u8(stamp >> uint(8 * i))
    }
    buffer[14] = u8(len(data))
    buffer[15] = u8(len(data) >> 8)
    copy(buffer[16:], data)
    return buffer[:16 + len(data)]
}

// The index-th note that is fresh enough to be handed out (the order of the cache), or false: what a Rendezvous fetch answers.
RoomNotesFetch :: proc(notes: ^RoomNotes, index: int, out: []u8) -> (length: int, ok: bool) {
    now: u64 = RoomWallMs()
    seen: int
    for i in 0 ..< ROOM_NOTES {
        note: ^RoomNote = &notes.notes[i]
        if !note.used || now > note.seen + ROOM_NOTE_AGE_MS || len(out) < note.length {
            continue
        }
        if seen == index {
            copy(out, note.data[:note.length])
            return note.length, true
        }
        seen += 1
    }
    return 0, false
}

// Whether the writer of the index-th fresh note (the same numbering as RoomNotesFetch) was seen replacing it: a note that was only found, and never
// renewed, may belong to a writer that left (its note stays until it ages out); one that was renewed is there now.
RoomNotesLive :: proc(notes: ^RoomNotes, index: int) -> bool {
    now: u64 = RoomWallMs()
    seen: int
    for i in 0 ..< ROOM_NOTES {
        note: ^RoomNote = &notes.notes[i]
        if !note.used || now > note.seen + ROOM_NOTE_AGE_MS {
            continue
        }
        if seen == index {
            return note.updates > 0 && now <= note.renewed + ROOM_NOTE_LIVE_MS
        }
        seen += 1
    }
    return false
}

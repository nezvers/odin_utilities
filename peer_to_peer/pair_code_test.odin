#+build !js
package p2p

import "core:crypto"
import "core:net"
import "core:testing"

@(test)
PairWordsAreDistinctTest :: proc(t: ^testing.T) {
    words := PAIR_WORDS
    for a, i in words {
        testing.expect(t, len(a) >= 3 && len(a) <= 10)
        for c in transmute([]byte)a {
            testing.expect(t, c >= 'a' && c <= 'z')
        }
        for b, j in words {
            if i != j {
                testing.expectf(t, PairWordDistance(a, b) >= 2, "%s and %s", a, b)
                testing.expectf(t, !(len(a) <= len(b) && b[:len(a)] == a), "%s starts %s", a, b)
            }
        }
    }
}

@(test)
PairCodeRoundTripTest :: proc(t: ^testing.T) {
    out: [PAIR_CODE_MAX]byte
    code: string = PairCodeMake(out[:], 7, {0, 255})
    testing.expect_value(t, code, "7-acorn-nest")
    parts, ok, _ := PairCodeParse(code)
    testing.expect(t, ok)
    testing.expect_value(t, parts.number, "7")
    testing.expect_value(t, parts.count, 2)
    testing.expect_value(t, parts.words[0], u8(0))
    testing.expect_value(t, parts.words[1], u8(255))
    // every byte value comes back as itself, four words, a long number
    code = PairCodeMake(out[:], 12345678, {17, 200, 3, 99})
    parts, ok, _ = PairCodeParse(code)
    testing.expect(t, ok && parts.number == "12345678" && parts.count == 4)
    testing.expect(t, parts.words[0] == 17 && parts.words[1] == 200 && parts.words[2] == 3 && parts.words[3] == 99)
}

@(test)
PairCodeCleanAndRefuseTest :: proc(t: ^testing.T) {
    buffer: [PAIR_CODE_MAX]byte
    testing.expect_value(t, PairCodeClean(buffer[:], "  7 Acorn--NEST\n"), "7-acorn-nest")
    testing.expect_value(t, PairCodeClean(buffer[:], "7-acorn-nest"), "7-acorn-nest")
    for bad in ([?]string{"", "acorn-nest", "7", "7-acorn", "07-acorn-nest", "7-acorn-notaword", "123456789-acorn-nest", "7-acorn-nest-acorn-acorn-acorn-acorn-acorn"}) {
        _, ok, _ := PairCodeParse(bad)
        testing.expectf(t, !ok, "%q", bad)
    }
}

@(test)
PairCodeSuggestsTheNearWordTest :: proc(t: ^testing.T) {
    out: [PAIR_CODE_MAX]byte
    fixed, ok := PairCodeSuggest(out[:], "7-acornn-nest")
    testing.expect(t, ok)
    testing.expect_value(t, fixed, "7-acorn-nest")
    fixed, ok = PairCodeSuggest(out[:], "7-acorn-nesr")
    testing.expect(t, ok)
    testing.expect_value(t, fixed, "7-acorn-nest")
    _, ok = PairCodeSuggest(out[:], "7-acorn-nest")        // nothing wrong: nothing to suggest
    testing.expect(t, !ok)
    _, ok = PairCodeSuggest(out[:], "7-acorn-qqqqqqq")       // not a slip
    testing.expect(t, !ok)
}

// A code made here, typed with other capitals and spaces, still opens the room of the other side.
@(test)
PairCodeOpensTheRoomTest :: proc(t: ^testing.T) {
    out: [PAIR_CODE_MAX]byte
    words: [2]byte
    crypto.rand_bytes(words[:])
    made: string = PairCodeMake(out[:], 4711, words[:])
    typed_text: [PAIR_CODE_MAX + 8]byte
    typed: string = PairCodeClean(typed_text[:], made)
    testing.expect_value(t, typed, made)
    parts, ok, _ := PairCodeParse(typed)
    testing.expect(t, ok)

    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    rooms: [2]^PairRoom = {new(PairRoom), new(PairRoom)}
    defer free(rooms[0])
    defer free(rooms[1])
    for room, i in rooms {
        entropy: [PAIR_ROOM_ENTROPY]byte
        crypto.rand_bytes(entropy[:])
        invite: Invite = {kind = .INVITE, id = u32(i + 1)}
        InviteAddCandidate(&invite, {address = net.IP4_Address{10, 0, 0, u8(i + 1)}, port = 4000})
        testing.expect(t, PairRoomBegin(room, parts.number, typed, "app", entropy[:], invite))
    }
    provider: Rendezvous = RendezvousBoardProvider(board)
    for now: i64 = 0; now < 5000; now += 100 {
        PairRoomUpdate(rooms[0], provider, now)
        PairRoomUpdate(rooms[1], provider, now)
    }
    testing.expect_value(t, rooms[0].state, PairRoomState.DONE)
    testing.expect_value(t, rooms[1].theirs.id, u32(1))
}

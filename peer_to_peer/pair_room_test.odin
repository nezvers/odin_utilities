#+build !js
package p2p

import "core:crypto"
import "core:net"
import "core:testing"

@(private = "file")
PairRoomMake :: proc(room: ^PairRoom, number: string, code: string, name: string, id: u32) {
    entropy: [PAIR_ROOM_ENTROPY]byte
    crypto.rand_bytes(entropy[:])
    invite: Invite = {kind = .INVITE, session = u64(id) << 8, id = id}
    InviteSetName(&invite, name)
    InviteAddCandidate(&invite, {address = net.IP4_Address{10, 0, 0, u8(id)}, port = 4000})
    _ = PairRoomBegin(room, number, code, "app", entropy[:], invite)
}

@(private = "file")
PairRoomRun :: proc(rooms: []^PairRoom, board: ^RendezvousBoard, limit_ms: i64, from_ms: i64 = 0) {
    provider: Rendezvous = RendezvousBoardProvider(board)
    for now: i64 = from_ms; now < limit_ms; now += 100 {
        for room in rooms {
            PairRoomUpdate(room, provider, now)
        }
    }
}

@(test)
PairRoomExchangesInvitesTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    a, b: ^PairRoom = new(PairRoom), new(PairRoom)
    defer free(a)
    defer free(b)
    PairRoomMake(a, "7", "7-crossover-clockwork", "Ann", 11)
    PairRoomMake(b, "7", "7-crossover-clockwork", "Bob", 12)
    PairRoomRun({a, b}, board, 5000)
    testing.expect_value(t, a.state, PairRoomState.DONE)
    testing.expect_value(t, b.state, PairRoomState.DONE)
    testing.expect_value(t, InviteName(&a.theirs), "Bob")
    testing.expect_value(t, InviteName(&b.theirs), "Ann")
    testing.expect_value(t, a.theirs.id, u32(12))
    testing.expect_value(t, b.theirs.session, u64(11) << 8)
    testing.expect_value(t, a.theirs.candidate_count, 1)
}

@(test)
PairRoomWrongCodeTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    a, b: ^PairRoom = new(PairRoom), new(PairRoom)
    defer free(a)
    defer free(b)
    PairRoomMake(a, "7", "7-crossover-clockwork", "Ann", 11)
    PairRoomMake(b, "7", "7-crossover-clockwerk", "Bob", 12)
    PairRoomRun({a, b}, board, 5000)
    testing.expect_value(t, a.state, PairRoomState.WRONG_CODE)
    testing.expect_value(t, b.state, PairRoomState.WRONG_CODE)
    testing.expect_value(t, a.theirs.id, u32(0))                // nothing of the other's was taken
    testing.expect_value(t, b.theirs.id, u32(0))
}

@(test)
PairRoomOtherNumberAndThirdSideTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    a, b, c, d: ^PairRoom = new(PairRoom), new(PairRoom), new(PairRoom), new(PairRoom)
    defer free(a)
    defer free(b)
    defer free(c)
    defer free(d)
    // two pairings on one board, numbers 7 and 8, do not meet
    PairRoomMake(a, "7", "7-a-b", "Ann", 11)
    PairRoomMake(b, "8", "8-a-b", "Bob", 12)
    PairRoomRun({a, b}, board, 3000)
    testing.expect_value(t, a.state, PairRoomState.WAITING_MESSAGE)
    testing.expect_value(t, b.state, PairRoomState.WAITING_MESSAGE)
    // one more program comes into room 7 while a and a second one are meeting: the room is for two, the late one is told so
    PairRoomMake(c, "7", "7-a-b", "Cy", 13)
    PairRoomRun({a, c}, board, 6000, 3000)
    testing.expect_value(t, c.state, PairRoomState.DONE)
    PairRoomMake(d, "7", "7-a-b", "Di", 14)
    PairRoomRun({d}, board, 9000, 6000)
    testing.expect_value(t, d.state, PairRoomState.ROOM_FULL)
    testing.expect_value(t, d.theirs.id, u32(0))
}

@(private = "file")
LateProvider :: struct {
    board: ^RendezvousBoard,
    clock: ^i64,
    ready_ms: i64,
}

@(private = "file")
LatePost :: proc(user: rawptr, room: string, key: u32, data: []byte) -> bool {
    late: ^LateProvider = cast(^LateProvider)user
    return late.clock^ >= late.ready_ms && RendezvousBoardPost(late.board, room, key, data)
}

@(private = "file")
LateFetch :: proc(user: rawptr, room: string, index: int, out: []byte) -> (length: int, ok: bool) {
    late: ^LateProvider = cast(^LateProvider)user
    return RendezvousBoardFetch(late.board, room, index, out)
}

// A provider that is not ready for a while (Freenet joins its room after a few seconds): the side that reads the other's message
// before it could leave its own must still hand its message over (found live: the other side waited for ever).
@(test)
PairRoomSlowProviderTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    a, b: ^PairRoom = new(PairRoom), new(PairRoom)
    defer free(a)
    defer free(b)
    PairRoomMake(a, "7", "7-a-b", "Ann", 11)
    PairRoomMake(b, "7", "7-a-b", "Bob", 12)
    clock: i64
    quick: LateProvider = {board, &clock, 0}
    slow: LateProvider = {board, &clock, 3000}
    provider_quick: Rendezvous = {user = &quick, post = LatePost, fetch = LateFetch}
    provider_slow: Rendezvous = {user = &slow, post = LatePost, fetch = LateFetch}
    for clock = 0; clock < 12000; clock += 100 {
        PairRoomUpdate(a, provider_quick, clock)
        PairRoomUpdate(b, provider_slow, clock)
    }
    testing.expect_value(t, a.state, PairRoomState.DONE)
    testing.expect_value(t, b.state, PairRoomState.DONE)
}

@(test)
PairRoomPayloadTest :: proc(t: ^testing.T) {
    board: ^RendezvousBoard = new(RendezvousBoard)
    defer free(board)
    a, b: ^PairRoom = new(PairRoom), new(PairRoom)
    defer free(a)
    defer free(b)
    PairRoomMake(a, "7", "7-crossover-clockwork", "Ann", 11)
    PairRoomMake(b, "7", "7-crossover-clockwork", "Bob", 12)
    group: string = "paired-0123456789abcdef0123456789abcdef\nsecret password"
    testing.expect(t, PairRoomPayload(a, transmute([]byte)group))
    longest: [PAIR_PAYLOAD_MAX + 1]byte
    testing.expect(t, !PairRoomPayload(b, longest[:]), "a payload over the limit is refused")
    PairRoomRun({a, b}, board, 5000)
    testing.expect_value(t, a.state, PairRoomState.DONE)
    testing.expect_value(t, b.state, PairRoomState.DONE)
    testing.expect_value(t, string(b.their_payload[:b.their_payload_length]), group)
    testing.expect_value(t, a.their_payload_length, 0)
    testing.expect_value(t, InviteName(&b.theirs), "Ann")          // the invite still follows the payload
}

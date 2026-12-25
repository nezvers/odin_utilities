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

#+build !js
package p2p

import "core:net"
import "core:testing"

// ============================================================ tests

@(test)
StunRoundTripTest :: proc(t: ^testing.T) {
    txid: StunTxId = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
    request: [STUN_HEADER_SIZE + 8]byte
    testing.expect_value(t, StunBuildRequest(request[:], txid), STUN_HEADER_SIZE)
    testing.expect_value(t, StunBuildRequest(request[:], txid, STUN_CHANGE_IP | STUN_CHANGE_PORT), STUN_HEADER_SIZE + 8)
    change, change_found := StunFindAttribute(request[:STUN_HEADER_SIZE + 8], STUN_ATTR_CHANGE_REQUEST)
    testing.expect(t, change_found && GetU32BE(change) == 6)
    StunBuildRequest(request[:], txid)
    testing.expect(t, StunLooksLikeStun(request[:]))

    // a response as a server builds it: 203.0.113.9:54321, XOR-MAPPED-ADDRESS
    response: [32]byte
    PutU16BE(response[0:], STUN_BINDING_SUCCESS)
    PutU16BE(response[2:], 12)
    PutU32BE(response[4:], STUN_MAGIC)
    copy(response[8:20], txid[:])
    PutU16BE(response[20:], STUN_ATTR_XOR_MAPPED)
    PutU16BE(response[22:], 8)
    response[25] = 1
    PutU16BE(response[26:], u16(54321) ~ u16(STUN_MAGIC >> 16))
    ip: [4]byte = {203, 0, 113, 9}
    for i in 0 ..< 4 {
        response[28 + i] = ip[i] ~ byte(STUN_MAGIC >> u32(24 - 8 * i))
    }

    endpoint, ok := StunParseResponse(response[:], txid)
    testing.expect(t, ok)
    testing.expect_value(t, endpoint.port, 54321)
    testing.expect_value(t, endpoint.address, net.Address(net.IP4_Address{203, 0, 113, 9}))

    other: StunTxId = {9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9, 9}
    _, wrong_ok := StunParseResponse(response[:], other)
    testing.expect(t, !wrong_ok)
    _, short_ok := StunParseResponse(response[:10], txid)
    testing.expect(t, !short_ok)
}

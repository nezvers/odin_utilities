package fake_lan

import "core:testing"
import p2p "../peer_to_peer"

// The messages between the room owner (host) and a guest, each one message of the p2p Link (at most p2p.MAX_PAYLOAD bytes). The first byte says which.
//   PROFILE   host to guest, reliable   the profile of the room
//   TCP_OPEN  guest to host, reliable   [id u16][port u16]   a game client connected to a forwarded TCP port
//   TCP_DATA  both ways,     reliable   [id u16][bytes]
//   TCP_CLOSE both ways,     reliable   [id u16]
//   TCP_TOOK  both ways,     reliable   [id u16][bytes u32]  our game took that many more bytes of the connection. Id 0: "I report this, so wait for my reports" (an older
//                                       build ignores the kind and sends none: nobody waits for it)
//   UDP       both ways,     unreliable [id u16][port u16][bytes]   one datagram of a game (a session is a client of the guest and a socket of the host)
//   ANNOUNCE  host to guest, unreliable [index u8][bytes]           an announcement the host's game made, sent again on the network of the guest

MsgKind :: enum u8 {
    PROFILE = 1,
    TCP_OPEN,
    TCP_DATA,
    TCP_CLOSE,
    UDP,
    ANNOUNCE,
    TCP_TOOK,
}

MESSAGE_HEADER :: 5                 // kind, id, port: the longest header
CHUNK :: p2p.MAX_PAYLOAD - MESSAGE_HEADER

wirePut16 :: proc(buffer: []byte, value: u16) {
    buffer[0], buffer[1] = byte(value >> 8), byte(value)
}

wireGet16 :: proc(buffer: []byte) -> u16 {
    return u16(buffer[0]) << 8 | u16(buffer[1])
}

// The profile as a message; returns its length
ProfileEncode :: proc(profile: ^Profile, out: []byte) -> int {
    assert(len(out) >= 1 + 1 + PROFILE_NAME_MAX + 3 + 2 * (PORTS_MAX * 2) + ANNOUNCE_MAX * 7)
    out[0] = byte(MsgKind.PROFILE)
    out[1] = byte(profile.name_length)
    copy(out[2:], profile.name[:profile.name_length])
    at: int = 2 + profile.name_length
    out[at] = byte(profile.tcp_count)
    at += 1
    for i in 0 ..< profile.tcp_count { wirePut16(out[at:], profile.tcp[i]); at += 2 }
    out[at] = byte(profile.udp_count)
    at += 1
    for i in 0 ..< profile.udp_count { wirePut16(out[at:], profile.udp[i]); at += 2 }
    out[at] = byte(profile.announce_count)
    at += 1
    for i in 0 ..< profile.announce_count {
        announce: Announce = profile.announce[i]
        wirePut16(out[at:], announce.port)
        copy(out[at + 2:], announce.group[:])
        out[at + 6] = transmute(u8)announce.flags
        at += 7
    }
    return at
}

// The profile of a PROFILE message (the kind byte included); false when it is cut short or has more than the capacities allow
ProfileDecode :: proc(data: []byte) -> (profile: Profile, ok: bool) {
    if len(data) < 2 || data[0] != byte(MsgKind.PROFILE) { return {}, false }
    profile.name_length = int(data[1])
    if profile.name_length > PROFILE_NAME_MAX || len(data) < 2 + profile.name_length + 3 { return {}, false }
    copy(profile.name[:], data[2:2 + profile.name_length])
    at: int = 2 + profile.name_length
    profile.tcp_count = int(data[at])
    at += 1
    if profile.tcp_count > PORTS_MAX || len(data) < at + 2 * profile.tcp_count + 2 { return {}, false }
    for i in 0 ..< profile.tcp_count { profile.tcp[i] = wireGet16(data[at:]); at += 2 }
    profile.udp_count = int(data[at])
    at += 1
    if profile.udp_count > PORTS_MAX || len(data) < at + 2 * profile.udp_count + 1 { return {}, false }
    for i in 0 ..< profile.udp_count { profile.udp[i] = wireGet16(data[at:]); at += 2 }
    profile.announce_count = int(data[at])
    at += 1
    if profile.announce_count > ANNOUNCE_MAX || len(data) < at + 7 * profile.announce_count { return {}, false }
    for i in 0 ..< profile.announce_count {
        announce: Announce = {port = wireGet16(data[at:])}
        copy(announce.group[:], data[at + 2:at + 6])
        announce.flags = transmute(bit_set[ProfileFlag; u8])data[at + 6]
        profile.announce[i] = announce
        at += 7
    }
    return profile, true
}

@(test)
test_a_profile_survives_the_wire :: proc(t: ^testing.T) {
    profile, ok := ProfileParse("t7777 t7778 u27015-27017 a4445@224.0.2.60!mc a5000", "a game")
    testing.expect(t, ok)
    message: [p2p.MAX_PAYLOAD]byte
    length: int = ProfileEncode(&profile, message[:])
    back, decoded := ProfileDecode(message[:length])
    testing.expect(t, decoded && back == profile)
    for cut in 0 ..< length {
        _, whole := ProfileDecode(message[:cut])
        testing.expectf(t, !whole, "a profile cut at %d of %d bytes is refused", cut, length)
    }
}

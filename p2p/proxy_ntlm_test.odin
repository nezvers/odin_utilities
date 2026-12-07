#+build !js
package p2p

import "core:testing"

// ---------------------------------------------------------------------------------------------------------------- tests

@(test)
Md4Test :: proc(t: ^testing.T) {
    // RFC 1320, appendix A.5
    cases: [5][2]string = {
        {"", "31d6cfe0d16ae931b73c59d7e0c089c0"},
        {"a", "bde52cb31de33e46245e05fbdbd6fb24"},
        {"abc", "a448017aaf21d8525fc10ae87aa6729d"},
        {"message digest", "d9130a8164549fe818874806e1c7014b"},
        {"12345678901234567890123456789012345678901234567890123456789012345678901234567890", "e33b4ddc9c38f2199c3e7b164fcc0536"},
    }
    for entry in cases {
        digest: [16]byte = Md4(transmute([]byte)entry[0])
        hex: [32]byte
        digits: string = "0123456789abcdef"
        for b, i in digest {
            hex[2 * i] = digits[b >> 4]
            hex[2 * i + 1] = digits[b & 15]
        }
        testing.expect_value(t, string(hex[:]), entry[1])
    }
}

@(private)
NtlmHex :: proc(data: []byte) -> string {
    digits: string = "0123456789abcdef"
    out: []byte = make([]byte, 2 * len(data), context.temp_allocator)
    for b, i in data {
        out[2 * i] = digits[b >> 4]
        out[2 * i + 1] = digits[b & 15]
    }
    return string(out)
}

// The example of MS-NLMP 4.2.4 (user "User", domain "Domain", password "Password").
@(test)
NtlmV2Test :: proc(t: ^testing.T) {
    nt_hash: [16]byte = Md4(NtlmUtf16("Password", context.temp_allocator))
    testing.expect_value(t, NtlmHex(nt_hash[:]), "a4f49c406510bdcab6824ee7c30fd852")
    key: [16]byte = NtlmHashV2("User", "Domain", "Password")
    testing.expect_value(t, NtlmHex(key[:]), "0c868a403bfd7a93a3001ef22ef02e3f")

    server_challenge: [8]byte = {0x01, 0x23, 0x45, 0x67, 0x89, 0xab, 0xcd, 0xef}
    client_challenge: [8]byte = {0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa, 0xaa}
    // the server name list of the example: NetBIOS domain "Domain", NetBIOS computer "Server", end
    info: []byte = {0x02, 0x00, 0x0c, 0x00, 'D', 0, 'o', 0, 'm', 0, 'a', 0, 'i', 0, 'n', 0, 0x01, 0x00, 0x0c, 0x00, 'S', 0, 'e', 0, 'r', 0, 'v', 0, 'e', 0, 'r', 0, 0, 0, 0, 0}
    response: []byte = NtlmResponseV2(key, server_challenge, client_challenge, 0, info, context.temp_allocator)
    testing.expect_value(t, NtlmHex(response[:16]), "68cd0ab851e51c96aabc927bebef6a1c")
    testing.expect_value(t, len(response), 16 + 28 + len(info) + 4)

    // the messages: type 1 is only flags; a type 2 built by hand is read back; the type 3 names user and domain and points at its data
    negotiate: [32]byte
    testing.expect_value(t, NtlmNegotiate(negotiate[:]), 32)
    testing.expect_value(t, string(negotiate[:8]), NTLM_SIGNATURE)
    challenge: [48 + 36]byte
    copy(challenge[:], NTLM_SIGNATURE)
    challenge[8] = 2
    challenge[20], challenge[21], challenge[22], challenge[23] = 0x05, 0x82, 0x88, 0xA0
    copy(challenge[24:], server_challenge[:])
    challenge[40], challenge[41], challenge[44] = u8(len(info)), 0, 48
    copy(challenge[48:], info)
    parsed_challenge, flags, target_info, ok := NtlmParseChallenge(challenge[:])
    testing.expect(t, ok)
    testing.expect_value(t, parsed_challenge, server_challenge)
    testing.expect_value(t, flags, u32(0xA0888205))
    testing.expect_value(t, len(target_info), len(info))
    testing.expect_value(t, NtlmServerTime(target_info), u64(0))
    message: []byte = NtlmAuthenticate("Domain\\User", "Password", parsed_challenge, flags, target_info, client_challenge, 0, context.temp_allocator)
    testing.expect_value(t, string(message[:8]), NTLM_SIGNATURE)
    testing.expect_value(t, message[8], 3)
    nt_offset: int = int(message[24]) | int(message[25]) << 8
    testing.expect_value(t, nt_offset, 64 + 24)
    testing.expect_value(t, NtlmHex(message[nt_offset:nt_offset + 16]), "68cd0ab851e51c96aabc927bebef6a1c")
    testing.expect_value(t, int(message[28]), 12)         // "Domain" in UTF-16
    testing.expect_value(t, int(message[36]), 8)          // "User"

    _, _, _, bad := NtlmParseChallenge(negotiate[:])
    testing.expect(t, !bad)
}

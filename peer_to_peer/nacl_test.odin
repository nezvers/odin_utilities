#+build !js
package p2p

import "core:crypto"
import "core:testing"

// ---------------------------------------------------------------------------------------------------------------- tests

@(private)
FromHex :: proc(text: string, out: []byte) {
    value :: proc(c: u8) -> u8 {
        switch {
        case c >= '0' && c <= '9':
            return c - '0'
        case c >= 'a' && c <= 'f':
            return c - 'a' + 10
        }
        return 0
    }
    for i in 0 ..< len(text) / 2 {
        out[i] = value(text[2 * i]) << 4 | value(text[2 * i + 1])
    }
}

// Values computed by the derpnet C reference (derpnet.h compiled on its own) for fixed keys, a fixed nonce and four message sizes:
// the same bytes must come out of this implementation (and the live DERP servers accept it, see tool/derp).
@(test)
test_device_the_box_matches_the_reference_bytes :: proc(t: ^testing.T) {
    alice, bob: BoxKey
    for i in 0 ..< 32 {
        alice[i] = u8(i + 1)
        bob[i] = u8(0xA0 + i)
    }
    alice[0] &= 248
    alice[31] = alice[31] & 127 | 64
    bob[0] &= 248
    bob[31] = bob[31] & 127 | 64
    expected_alice, expected_bob, expected_shared: BoxKey
    FromHex("07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c", expected_alice[:])
    FromHex("605a725d2a4adfeeb1a29e17edd621c1b7593ee8cdbc44ac6c4ab6e2f805d23c", expected_bob[:])
    FromHex("be2a85ab99cae8251db5dd19afeee3a14e1cdb0e871a06d4d65f0596e7b30906", expected_shared[:])
    testing.expect_value(t, BoxPublicKey(alice), expected_alice)
    testing.expect_value(t, BoxPublicKey(bob), expected_bob)
    shared: BoxKey = BoxShared(alice, BoxPublicKey(bob))
    testing.expect_value(t, shared, expected_shared)
    testing.expect_value(t, BoxShared(bob, BoxPublicKey(alice)), shared)

    nonce: [BOX_NONCE_SIZE]byte
    for i in 0 ..< 24 {
        nonce[i] = u8(0x40 + i)
    }
    Case :: struct {
        size: int,
        auth: string,
        ciphertext: string,
    }
    cases: [4]Case = {
        {0, "618ca3d5383ed87928923a9d70e8cb67", ""},
        {5, "ec91f530846022843414560de66575d9", "02bf1608e5"},
        {32, "4a501ef30d65e0db148f694af7ab58f3", "02bf1608e5f8ba66eee026ffb3772bd19b1fa7c1c23bd546dfa5986a84c529ee"},
        {100, "fb9f817823209be3a5bb17dc610da873", "02bf1608e5f8ba66eee026ffb3772bd19b1fa7c1c23bd546dfa5986a84c529ee155944f6cbd0bae1ba7dff943c273a772bcfaeb162a76046f3a8680606c9b34a3d38dc9dbd5759ce053bad25a6a49d4208a1a320fe784e4f1797f04519b4bd135cc3d5ba"},
    }
    for item in cases {
        message: [100]byte
        for i in 0 ..< item.size {
            message[i] = u8(i * 7 + 3)
        }
        sealed: [116]byte
        BoxSeal(sealed[:], message[:item.size], nonce, shared)
        expected: [116]byte
        FromHex(item.auth, expected[:16])
        FromHex(item.ciphertext, expected[16:])
        testing.expectf(t, string(sealed[:16 + item.size]) == string(expected[:16 + item.size]), "size %d: sealed bytes differ from the reference", item.size)

        opened: [100]byte
        testing.expect(t, BoxOpen(opened[:], sealed[:16 + item.size], nonce, shared))
        testing.expect(t, string(opened[:item.size]) == string(message[:item.size]))
        if item.size > 0 {
            sealed[16] ~= 1                                      // one flipped bit and it is refused
            testing.expect(t, !BoxOpen(opened[:], sealed[:16 + item.size], nonce, shared))
        }
    }
    // the derived blocks of the reference
    hs: [32]byte
    input: [16]byte
    for i in 0 ..< 16 {
        input[i] = u8(i)
    }
    HSalsa(&hs, input[:], shared[:])
    expected_hs: [32]byte
    FromHex("6ed1962bcbb72f3e675e6bd87821abe67f253e0e4cd031db0f81ca074c68d286", expected_hs[:])
    testing.expect_value(t, hs, expected_hs)
    block: [64]byte
    for i in 0 ..< 16 {
        input[i] = u8(0x80 + i)
    }
    SalsaBlock(block[:], input[:], shared[:])
    expected_block: [64]byte
    FromHex("2ea3155bd1101ab4688a2a479b35884e6fed8d4e19c394576d0e82bb6b195bf44ff4b7941fa0ac051c1161fefa079fcd35c88c06b916f0205fe76e01579db555", expected_block[:])
    testing.expect_value(t, block, expected_block)
}

@(test)
BoxRandomTest :: proc(t: ^testing.T) {
    private_a, public_a, private_b, public_b: BoxKey
    testing.expect(t, BoxKeyGenerate(&private_a, &public_a))
    testing.expect(t, BoxKeyGenerate(&private_b, &public_b))
    shared: BoxKey = BoxShared(private_a, public_b)
    testing.expect_value(t, BoxShared(private_b, public_a), shared)
    // every size around the block edges (64) and the 32 byte first-block split, sealed in place of different buffers
    for size in 0 ..< 200 {
        message: [200]byte
        crypto.rand_bytes(message[:size])
        nonce: [BOX_NONCE_SIZE]byte = BoxNonce()
        sealed: [216]byte
        BoxSeal(sealed[:], message[:size], nonce, shared)
        opened: [200]byte
        testing.expect(t, BoxOpen(opened[:], sealed[:16 + size], nonce, shared))
        testing.expect(t, string(opened[:size]) == string(message[:size]))
        other: [BOX_NONCE_SIZE]byte = nonce
        other[0] ~= 1
        testing.expect(t, !BoxOpen(opened[:], sealed[:16 + size], other, shared))      // wrong nonce
    }
}

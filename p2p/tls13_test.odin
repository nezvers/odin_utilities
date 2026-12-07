#+build !js
package p2p

import "core:crypto/aead"
import "core:crypto/sha2"
import "core:crypto/x25519"
import "core:testing"

// ---------------------------------------------------------------------------------------------------------------- tests

@(private)
HexBytes :: proc(text: string) -> []byte {
    out: []byte = make([]byte, len(text) / 2, context.temp_allocator)
    FromHex(text, out)
    return out
}

// The whole server side of the RFC 8448 trace, through this implementation: our key schedule, our record decryption, our handshake
// state machine, our client Finished and its encryption must reproduce the published values.
@(test)
TlsRfc8448Test :: proc(t: ^testing.T) {
    handshake: ^TlsHandshake = new(TlsHandshake)
    defer free(handshake)
    client_hello: []byte = HexBytes(RFC8448_CLIENT_HELLO)
    server_hello: []byte = HexBytes(RFC8448_SERVER_HELLO)
    // the transcript starts with the ClientHello the trace used (ours differs in its extensions, the machine does not care)
    sha2.init_256(&handshake.transcript)
    sha2.update(&handshake.transcript, client_hello)
    copy(handshake.private[:], HexBytes(RFC8448_CLIENT_PRIVATE))
    handshake.state = .WAIT_SERVER_HELLO

    public: [32]byte
    x25519.scalarmult_basepoint(public[:], handshake.private[:])
    testing.expect_value(t, string(public[:]), string(HexBytes(RFC8448_CLIENT_PUBLIC)))

    testing.expect(t, TlsServerHello(handshake, server_hello))
    testing.expect_value(t, handshake.algorithm, aead.Algorithm.AES_GCM_128)
    th_sh: TlsHash = TlsTranscriptHash(handshake)
    testing.expect_value(t, string(th_sh[:]), string(HexBytes(RFC8448_TH_SH)))
    testing.expect_value(t, string(handshake.handshake_secret[:]), string(HexBytes(RFC8448_HS_SECRET)))
    testing.expect_value(t, string(handshake.client_handshake[:]), string(HexBytes(RFC8448_C_HS)))
    testing.expect_value(t, string(handshake.server_handshake[:]), string(HexBytes(RFC8448_S_HS)))

    // the server's keys for the handshake, and its encrypted flight (EncryptedExtensions, Certificate, CertificateVerify, Finished)
    server: TlsDirection
    TlsDirectionSet(&server, .AES_GCM_128, handshake.server_handshake)
    testing.expect_value(t, string(server.key[:16]), string(HexBytes(RFC8448_S_KEY)))
    testing.expect_value(t, string(server.iv[:]), string(HexBytes(RFC8448_S_IV)))
    record: []byte = HexBytes(RFC8448_SERVER_RECORD)
    inner_type, length, ok := TlsRecordOpen(&server, record)
    testing.expect(t, ok)
    testing.expect_value(t, inner_type, TLS_TYPE_HANDSHAKE)
    payload: []byte = record[5:5 + length]
    testing.expect_value(t, string(payload), string(HexBytes(RFC8448_SERVER_PAYLOAD)))
    offset: int
    leaf: []byte
    for offset < len(payload) {
        size: int = 4 + (int(payload[offset + 1]) << 16 | int(payload[offset + 2]) << 8 | int(payload[offset + 3]))
        message: []byte = payload[offset:offset + size]
        if message[0] == 11 {
            leaf = message[11:11 + (int(message[8]) << 16 | int(message[9]) << 8 | int(message[10]))]
        }
        if message[0] == 15 {
            // the signature of the trace (rsa_pss_rsae_sha256) over its transcript: our check accepts it, and refuses it damaged
            transcript: TlsHash = TlsTranscriptHash(handshake)
            scheme: u16 = u16(message[4]) << 8 | u16(message[5])
            why, signature_ok := TlsVerifyCertificateSignature(leaf, scheme, message[8:], transcript[:])
            testing.expect(t, signature_ok, why)
            damaged: [512]byte
            copy(damaged[:], message[8:])
            damaged[10] ~= 1
            _, damaged_ok := TlsVerifyCertificateSignature(leaf, scheme, damaged[:len(message) - 8], transcript[:])
            testing.expect(t, !damaged_ok)
            _, other_ok := TlsVerifyCertificateSignature(leaf, 0x0403, message[8:], transcript[:])     // a scheme that does not fit the key
            testing.expect(t, !other_ok)
            transcript[0] ~= 1
            _, replay_ok := TlsVerifyCertificateSignature(leaf, scheme, message[8:], transcript[:])    // signed over another conversation
            testing.expect(t, !replay_ok)
        }
        testing.expect(t, TlsServerMessage(handshake, message))
        offset += size
    }
    testing.expect_value(t, handshake.state, TlsState.CONNECTED)
    testing.expect_value(t, string(handshake.client_finished[4:]), string(HexBytes(RFC8448_C_FINISHED)))
    testing.expect_value(t, string(handshake.client_finished[:]), string(HexBytes(RFC8448_C_FINISHED_MSG)))
    testing.expect_value(t, string(handshake.client_application[:]), string(HexBytes(RFC8448_C_AP)))
    testing.expect_value(t, string(handshake.server_application[:]), string(HexBytes(RFC8448_S_AP)))
    app: TlsDirection
    TlsDirectionSet(&app, .AES_GCM_128, handshake.server_application)
    testing.expect_value(t, string(app.key[:16]), string(HexBytes(RFC8448_S_AP_KEY)))
    testing.expect_value(t, string(app.iv[:]), string(HexBytes(RFC8448_S_AP_IV)))

    // our encrypted client Finished is byte for byte the record of the trace
    client: TlsDirection
    TlsDirectionSet(&client, .AES_GCM_128, handshake.client_handshake)
    sealed: [128]byte
    sealed_length: int = TlsRecordSeal(&client, TLS_TYPE_HANDSHAKE, handshake.client_finished[:], sealed[:])
    testing.expect_value(t, string(sealed[:sealed_length]), string(HexBytes(RFC8448_C_RECORD)))

    // a damaged Finished is refused
    handshake.state = .WAIT_FINISHED
    bad: [4 + TLS_HASH_SIZE]byte = {20, 0, 0, 32, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
    testing.expect(t, !TlsServerMessage(handshake, bad[:]))
}

@(test)
TlsClientHelloTest :: proc(t: ^testing.T) {
    handshake: ^TlsHandshake = new(TlsHandshake)
    defer free(handshake)
    hello: [512]byte
    random: [32]byte
    private: [32]byte
    for i in 0 ..< 32 {
        random[i] = u8(i)
        private[i] = u8(0x40 + i)
    }
    length: int = TlsClientHello(handshake, hello[:], "derp1.tailscale.com", random, private)
    // header: type 1 and the body length, then legacy version 3,3 and our random
    testing.expect_value(t, hello[0], u8(1))
    testing.expect_value(t, 4 + (int(hello[1]) << 16 | int(hello[2]) << 8 | int(hello[3])), length)
    testing.expect_value(t, hello[4], u8(3))
    testing.expect_value(t, hello[5], u8(3))
    testing.expect_value(t, string(hello[6:38]), string(random[:]))
    testing.expect(t, string(hello[:length]) != "")
    // the name is in the server_name extension and our public key in the key_share
    found_name: bool
    found_key: bool
    for i in 0 ..< length - 19 {
        found_name ||= string(hello[i:i + 19]) == "derp1.tailscale.com"
    }
    for i in 0 ..= length - 32 {
        found_key ||= string(hello[i:i + 32]) == string(handshake.public[:])
    }
    testing.expect(t, found_name && found_key)
    testing.expect_value(t, handshake.state, TlsState.WAIT_SERVER_HELLO)
}

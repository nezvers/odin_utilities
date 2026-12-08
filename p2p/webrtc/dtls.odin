#+build !js
package webrtc

// DTLS 1.2 (RFC 6347 on RFC 5246), the client, one cipher suite: TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256, which every browser has to
// offer. Both sides have a certificate they made themselves; what counts is that the page's matches the fingerprint in its offer, and
// that it signs the key exchange with it.
//
// Lost handshake datagrams: the last flight is sent again on a timer. A message of the server that arrives ahead of its turn is
// dropped, the server's own resending brings it again.

import "core:crypto"
import "core:crypto/aes"
import "core:crypto/ecdh"
import "core:crypto/ecdsa"
import "core:crypto/hmac"
import "core:crypto/sha2"
import "core:crypto/x509"
import "core:time"
import "base:runtime"
import "core:net"
import "core:testing"

RECORD_HEADER :: 13
HANDSHAKE_HEADER :: 12
GCM_EXPLICIT :: 8
GCM_TAG :: 16
DTLS_VERSION :: 0xFEFD
CIPHER_SUITE :: 0xC02B
GROUP_X25519 :: 29
GROUP_P256 :: 23
SIGNATURE_ECDSA_SHA256 :: 0x0403
HANDSHAKE_MAX :: 4096           // one message of the server (its certificate)
TRANSCRIPT_MAX :: 8192
FLIGHT_MAX :: 2048
RESEND_MS :: 500                // doubled each time, up to 4 s
HANDSHAKE_TIMEOUT_MS :: 15000

RECORD_CHANGE_CIPHER :: 20
RECORD_ALERT :: 21
RECORD_HANDSHAKE :: 22
RECORD_DATA :: 23

HANDSHAKE_CLIENT_HELLO :: 1
HANDSHAKE_SERVER_HELLO :: 2
HANDSHAKE_VERIFY_REQUEST :: 3
HANDSHAKE_CERTIFICATE :: 11
HANDSHAKE_KEY_EXCHANGE :: 12
HANDSHAKE_CERTIFICATE_REQUEST :: 13
HANDSHAKE_HELLO_DONE :: 14
HANDSHAKE_CERTIFICATE_VERIFY :: 15
HANDSHAKE_CLIENT_KEY_EXCHANGE :: 16
HANDSHAKE_FINISHED :: 20

DtlsPhase :: enum {
    IDLE,                       // waits for a path
    HELLO_SENT,
    FINISH_SENT,
    CONNECTED,
}

Dtls :: struct {
    phase: DtlsPhase,
    key: ecdsa.Private_Key,
    certificate: [1024]byte,
    certificate_length: int,
    certificate_hash: [32]byte,
    client_random: [32]byte,
    server_random: [32]byte,
    cookie: [255]byte,
    cookie_length: int,
    message_sequence: u16,      // of our next handshake message
    expected: u16,              // of the server's next one
    assembly: [HANDSHAKE_MAX]byte,
    assembly_have: [HANDSHAKE_MAX / 8]u8,
    assembly_count: int,
    assembly_length: int,
    assembly_kind: u8,
    transcript: [TRANSCRIPT_MAX]byte,
    transcript_length: int,
    record_sequence: [2]u64,    // per epoch
    group: u16,
    server_key: [65]byte,
    server_key_length: int,
    server_point: [65]byte,     // the public key of the server's certificate
    has_certificate: bool,
    extended_master: bool,
    certificate_requested: bool,
    server_stage: u8,           // the kind of the server's last message: they come in one order
    read_top: u64,              // the highest record number opened
    read_seen: u64,             // bit n: read_top - n was opened
    read_any: bool,
    master: [48]byte,
    write_key, read_key: [16]byte,
    write_salt, read_salt: [4]byte,
    has_keys: bool,
    // the last flight, as [record type][epoch][length u16][payload], to be sent again
    flight: [FLIGHT_MAX]byte,
    flight_length: int,
    resend_ms: i64,
    resend_after: i64,
    started_ms: i64,
}

@(private)
DtlsInit :: proc(rtc: ^WebRtc) -> bool {
    dtls: ^Dtls = &rtc.dtls
    if !ecdsa.private_key_generate(&dtls.key, .SECP256R1) {
        return false
    }
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    public: ecdsa.Public_Key
    ecdsa.public_key_set_priv(&public, &dtls.key)
    point: [65]byte
    ecdsa.public_key_bytes(&public, point[:])
    serial: [8]byte
    crypto.rand_bytes(serial[:])
    serial[0] = serial[0] & 0x7F | 1
    now: time.Time = time.now()
    name: [1]x509.DN_Attribute = {{type = .Common_Name, value = "WebRTC"}}
    body, body_error := x509.marshal_tbs_certificate({serial = serial[:], signature_algorithm = .ECDSA_SHA256, issuer = name[:], subject = name[:],
        not_before = time.time_add(now, -24 * time.Hour), not_after = time.time_add(now, 30 * 24 * time.Hour),
        public_key = {algorithm = .ECDSA_P256, ec_point = point[:]}}, context.temp_allocator)
    if body_error != .None {
        return false
    }
    signature, signed := ecdsa.sign_asn1(&dtls.key, .SHA256, body, context.temp_allocator)
    if !signed {
        return false
    }
    certificate, certificate_error := x509.marshal_certificate(body, .ECDSA_SHA256, signature, context.temp_allocator)
    if certificate_error != .None || len(certificate) > len(dtls.certificate) {
        return false
    }
    dtls.certificate_length = copy(dtls.certificate[:], certificate)
    digest(dtls.certificate[:dtls.certificate_length], dtls.certificate_hash[:])
    crypto.rand_bytes(dtls.client_random[:])
    return true
}

@(private)
DtlsUpdate :: proc(rtc: ^WebRtc) {
    dtls: ^Dtls = &rtc.dtls
    switch dtls.phase {
    case .IDLE:
        if rtc.has_remote {
            dtls.started_ms = rtc.now_ms
            DtlsClientHello(rtc)
        }
    case .HELLO_SENT, .FINISH_SENT:
        if rtc.now_ms - dtls.started_ms >= HANDSHAKE_TIMEOUT_MS {
            fail(rtc, "the DTLS handshake got no answer")
        } else if rtc.now_ms - dtls.resend_ms >= dtls.resend_after {
            dtls.resend_after = min(dtls.resend_after * 2, 4000)
            DtlsSendFlight(rtc)
        }
    case .CONNECTED:
    }
}

@(private)
DtlsClose :: proc(rtc: ^WebRtc) {
    if rtc.dtls.phase == .CONNECTED {
        notify: [2]byte = {1, 0}        // warning, close_notify
        DtlsSendRecord(rtc, RECORD_ALERT, 1, notify[:])
        rtc.dtls.phase = .IDLE
    }
}

// SCTP packets travel as application data
@(private)
DtlsSendData :: proc(rtc: ^WebRtc, data: []byte) {
    if rtc.dtls.phase == .CONNECTED {
        DtlsSendRecord(rtc, RECORD_DATA, 1, data)
    }
}

// ---------------------------------------------------------------------------------------------------------------- records

@(private)
DtlsSendRecord :: proc(rtc: ^WebRtc, kind: u8, epoch: u16, payload: []byte) {
    dtls: ^Dtls = &rtc.dtls
    buffer: [RECORD_HEADER + GCM_EXPLICIT + DATAGRAM_MAX + 64 + GCM_TAG]byte
    if len(payload) > DATAGRAM_MAX + 64 {
        return
    }
    buffer[0] = kind
    put_u16(buffer[1:], DTLS_VERSION)
    sequence: u64 = dtls.record_sequence[epoch]
    dtls.record_sequence[epoch] += 1
    number: u64 = u64(epoch) << 48 | sequence
    put_u32(buffer[3:], u32(number >> 32))
    put_u32(buffer[7:], u32(number))
    length: int = len(payload)
    if epoch == 0 {
        copy(buffer[RECORD_HEADER:], payload)
    } else {
        nonce: [12]byte
        copy(nonce[:4], dtls.write_salt[:])
        copy(nonce[4:], buffer[3:11])
        extra: [13]byte
        copy(extra[:8], buffer[3:11])
        extra[8] = kind
        put_u16(extra[9:], DTLS_VERSION)
        put_u16(extra[11:], u16(len(payload)))
        copy(buffer[RECORD_HEADER:], buffer[3:11])
        context_gcm: aes.Context_GCM
        aes.init_gcm(&context_gcm, dtls.write_key[:])
        sealed: []byte = buffer[RECORD_HEADER + GCM_EXPLICIT:]
        aes.seal_gcm(&context_gcm, sealed[:len(payload)], sealed[len(payload):len(payload) + GCM_TAG], nonce[:], extra[:], payload)
        length = GCM_EXPLICIT + len(payload) + GCM_TAG
    }
    put_u16(buffer[11:], u16(length))
    send_datagram(rtc, buffer[:RECORD_HEADER + length])
}

// The records of one datagram
@(private)
DtlsDatagram :: proc(rtc: ^WebRtc, data: []byte) {
    dtls: ^Dtls = &rtc.dtls
    rest: []byte = data
    for len(rest) >= RECORD_HEADER && rtc.state != .CLOSED {
        kind: u8 = rest[0]
        epoch: u16 = get_u16(rest[3:])
        length: int = int(get_u16(rest[11:]))
        if length > len(rest) - RECORD_HEADER {
            return
        }
        header: []byte = rest[:RECORD_HEADER]
        payload: []byte = rest[RECORD_HEADER:RECORD_HEADER + length]
        rest = rest[RECORD_HEADER + length:]
        plain: [4096]byte
        if epoch == 1 {
            if !dtls.has_keys || length < GCM_EXPLICIT + GCM_TAG || length - GCM_EXPLICIT - GCM_TAG > len(plain) {
                continue
            }
            size: int = length - GCM_EXPLICIT - GCM_TAG
            number: u64 = u64(get_u16(header[5:])) << 32 | u64(get_u32(header[7:]))
            if dtls.read_any && number <= dtls.read_top && (dtls.read_top - number >= 64 || dtls.read_seen >> (dtls.read_top - number) & 1 != 0) {
                continue        // a copy, or too old to know (RFC 6347, 4.1.2.6)
            }
            nonce: [12]byte
            copy(nonce[:4], dtls.read_salt[:])
            copy(nonce[4:], payload[:GCM_EXPLICIT])
            extra: [13]byte
            copy(extra[:8], header[3:11])
            extra[8] = kind
            copy(extra[9:11], header[1:3])
            put_u16(extra[11:], u16(size))
            context_gcm: aes.Context_GCM
            aes.init_gcm(&context_gcm, dtls.read_key[:])
            if !aes.open_gcm(&context_gcm, plain[:size], nonce[:], extra[:], payload[GCM_EXPLICIT:GCM_EXPLICIT + size], payload[GCM_EXPLICIT + size:]) {
                continue
            }
            payload = plain[:size]
            // only a record that proved genuine moves the window
            if !dtls.read_any || number > dtls.read_top {
                step: u64 = number - dtls.read_top if dtls.read_any else 64
                dtls.read_seen = dtls.read_seen << step if step < 64 else 0
                dtls.read_top, dtls.read_any = number, true
            }
            dtls.read_seen |= 1 << (dtls.read_top - number)
        } else if epoch != 0 || dtls.phase == .CONNECTED && kind != RECORD_HANDSHAKE {
            continue            // nothing unencrypted counts once connected
        }
        switch kind {
        case RECORD_HANDSHAKE:
            DtlsHandshake(rtc, payload, epoch)
        case RECORD_DATA:
            if epoch == 1 && dtls.phase == .CONNECTED {
                SctpPacket(rtc, payload)
            }
        case RECORD_ALERT:
            // close_notify, or anything fatal. Not unencrypted: anybody could have sent that, and a handshake that really failed times out
            if epoch == 1 && len(payload) >= 2 && (payload[0] == 2 || payload[1] == 0) {
                fail(rtc, "the other side closed or refused the DTLS connection")
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------------------------- handshake

// One record may hold several messages and pieces of messages
@(private)
DtlsHandshake :: proc(rtc: ^WebRtc, payload: []byte, epoch: u16) {
    dtls: ^Dtls = &rtc.dtls
    if dtls.phase == .CONNECTED {
        return                  // there is no second handshake, so nothing sent now can disturb the connection
    }
    rest: []byte = payload
    for len(rest) >= HANDSHAKE_HEADER && rtc.state != .CLOSED {
        kind: u8 = rest[0]
        length: int = get_u24(rest[1:])
        sequence: u16 = get_u16(rest[4:])
        offset: int = get_u24(rest[6:])
        size: int = get_u24(rest[9:])
        if size > len(rest) - HANDSHAKE_HEADER || length > HANDSHAKE_MAX || offset + size > length {
            return
        }
        fragment: []byte = rest[HANDSHAKE_HEADER:HANDSHAKE_HEADER + size]
        rest = rest[HANDSHAKE_HEADER + size:]
        if sequence != dtls.expected {
            // the server repeats a flight: it has not heard ours
            if sequence < dtls.expected && dtls.phase == .FINISH_SENT && rtc.now_ms - dtls.resend_ms >= RESEND_MS / 2 {
                DtlsSendFlight(rtc)
            }
            continue
        }
        if dtls.assembly_count == 0 || dtls.assembly_length != length || dtls.assembly_kind != kind {
            dtls.assembly_kind, dtls.assembly_length, dtls.assembly_count = kind, length, 0
            dtls.assembly_have = {}
        }
        for value, i in fragment {
            at: int = offset + i
            if dtls.assembly_have[at / 8] & (1 << u8(at % 8)) == 0 {
                dtls.assembly_have[at / 8] |= 1 << u8(at % 8)
                dtls.assembly[at] = value
                dtls.assembly_count += 1
            }
        }
        if dtls.assembly_count < length {
            continue
        }
        dtls.assembly_count = 0
        dtls.expected += 1
        // only the Finished of the server is encrypted, and it has to be
        if (kind == HANDSHAKE_FINISHED) != (epoch == 1) {
            fail(rtc, "a DTLS message in the wrong protection")
            return
        }
        DtlsMessage(rtc, kind, sequence, dtls.assembly[:length])
    }
}

// Adds a message to what the Finished and CertificateVerify sign: with its header, as if it had come in one piece
@(private)
DtlsTranscript :: proc(dtls: ^Dtls, kind: u8, sequence: u16, body: []byte) -> bool {
    if dtls.transcript_length + HANDSHAKE_HEADER + len(body) > TRANSCRIPT_MAX {
        return false
    }
    header: []byte = dtls.transcript[dtls.transcript_length:]
    header[0] = kind
    put_u24(header[1:], len(body))
    put_u16(header[4:], sequence)
    put_u24(header[6:], 0)
    put_u24(header[9:], len(body))
    copy(header[HANDSHAKE_HEADER:], body)
    dtls.transcript_length += HANDSHAKE_HEADER + len(body)
    return true
}

@(private)
DtlsMessage :: proc(rtc: ^WebRtc, kind: u8, sequence: u16, body: []byte) {
    dtls: ^Dtls = &rtc.dtls
    if kind == HANDSHAKE_VERIFY_REQUEST {
        if dtls.phase != .HELLO_SENT || len(body) < 3 || int(body[2]) > len(body) - 3 {
            return
        }
        dtls.cookie_length = copy(dtls.cookie[:], body[3:3 + int(body[2])])
        DtlsClientHello(rtc)
        return
    }
    if kind == HANDSHAKE_FINISHED {
        expected: [12]byte
        DtlsVerifyData(dtls, "server finished", expected[:])
        if dtls.phase != .FINISH_SENT || len(body) != 12 || crypto.compare_constant_time(expected[:], body) != 1 {
            fail(rtc, "the DTLS Finished does not match")
            return
        }
        dtls.phase = .CONNECTED
        dtls.flight_length = 0
        return
    }
    if dtls.phase != .HELLO_SENT || !DtlsTranscript(dtls, kind, sequence, body) {
        return
    }
    if !DtlsInTurn(dtls.server_stage, kind) {
        fail(rtc, "a DTLS message out of its turn")
        return
    }
    dtls.server_stage = kind
    ok: bool = true
    switch kind {
    case HANDSHAKE_SERVER_HELLO:
        ok = DtlsServerHello(dtls, body)
    case HANDSHAKE_CERTIFICATE:
        ok = DtlsCertificate(rtc, body)
    case HANDSHAKE_KEY_EXCHANGE:
        ok = DtlsKeyExchange(dtls, body)
    case HANDSHAKE_CERTIFICATE_REQUEST:
        dtls.certificate_requested = true
    case HANDSHAKE_HELLO_DONE:
        ok = dtls.has_certificate && dtls.server_key_length > 0 && DtlsFinishFlight(rtc)
    }
    if !ok {
        fail(rtc, "the DTLS handshake of the other side is not acceptable")
    }
}

// ServerHello, Certificate, ServerKeyExchange, perhaps CertificateRequest, ServerHelloDone
@(private)
DtlsInTurn :: proc(last, kind: u8) -> bool {
    switch kind {
    case HANDSHAKE_SERVER_HELLO: return last == 0
    case HANDSHAKE_CERTIFICATE: return last == HANDSHAKE_SERVER_HELLO
    case HANDSHAKE_KEY_EXCHANGE: return last == HANDSHAKE_CERTIFICATE
    case HANDSHAKE_CERTIFICATE_REQUEST: return last == HANDSHAKE_KEY_EXCHANGE
    case HANDSHAKE_HELLO_DONE: return last == HANDSHAKE_KEY_EXCHANGE || last == HANDSHAKE_CERTIFICATE_REQUEST
    }
    return false
}

@(private)
DtlsClientHello :: proc(rtc: ^WebRtc) {
    dtls: ^Dtls = &rtc.dtls
    body: [512]byte
    put_u16(body[0:], DTLS_VERSION)
    copy(body[2:34], dtls.client_random[:])
    length: int = 34
    body[length] = 0                    // no session to resume
    length += 1
    body[length] = u8(dtls.cookie_length)
    length += 1
    length += copy(body[length:], dtls.cookie[:dtls.cookie_length])
    // one suite, no compression
    put_u16(body[length:], 2)
    put_u16(body[length + 2:], CIPHER_SUITE)
    body[length + 4], body[length + 5] = 1, 0
    length += 6
    EXTENSIONS := [?]byte{
        0x00, 0x0A, 0x00, 0x06, 0x00, 0x04, 0x00, GROUP_X25519, 0x00, GROUP_P256,       // supported groups
        0x00, 0x0B, 0x00, 0x02, 0x01, 0x00,                                             // uncompressed points
        0x00, 0x0D, 0x00, 0x04, 0x00, 0x02, 0x04, 0x03,                                 // ecdsa_secp256r1_sha256
        0x00, 0x17, 0x00, 0x00,                                                         // extended master secret
        0xFF, 0x01, 0x00, 0x01, 0x00,                                                   // renegotiation info, empty
    }
    put_u16(body[length:], len(EXTENSIONS))
    length += 2
    length += copy(body[length:], EXTENSIONS[:])

    // a hello that a cookie was asked for does not count: the signed transcript starts again with this one
    dtls.transcript_length = 0
    dtls.flight_length = 0
    dtls.server_stage = 0
    DtlsFlightHandshake(dtls, HANDSHAKE_CLIENT_HELLO, 0, body[:length])
    dtls.phase = .HELLO_SENT
    dtls.resend_after = RESEND_MS
    DtlsSendFlight(rtc)
}

// Appends a handshake message of ours to the flight and the transcript
@(private)
DtlsFlightHandshake :: proc(dtls: ^Dtls, kind: u8, epoch: u8, body: []byte) -> bool {
    start: int = dtls.transcript_length
    if !DtlsTranscript(dtls, kind, dtls.message_sequence, body) {
        return false
    }
    dtls.message_sequence += 1
    return DtlsFlightAdd(dtls, RECORD_HANDSHAKE, epoch, dtls.transcript[start:dtls.transcript_length])
}

@(private)
DtlsFlightAdd :: proc(dtls: ^Dtls, kind: u8, epoch: u8, payload: []byte) -> bool {
    if dtls.flight_length + 4 + len(payload) > FLIGHT_MAX {
        return false
    }
    at: []byte = dtls.flight[dtls.flight_length:]
    at[0], at[1] = kind, epoch
    put_u16(at[2:], u16(len(payload)))
    copy(at[4:], payload)
    dtls.flight_length += 4 + len(payload)
    return true
}

// Each record in a datagram of its own, with new record numbers every time
@(private)
DtlsSendFlight :: proc(rtc: ^WebRtc) {
    dtls: ^Dtls = &rtc.dtls
    dtls.resend_ms = rtc.now_ms
    for at := 0; at < dtls.flight_length; {
        length: int = int(get_u16(dtls.flight[at + 2:]))
        DtlsSendRecord(rtc, dtls.flight[at], u16(dtls.flight[at + 1]), dtls.flight[at + 4:at + 4 + length])
        at += 4 + length
    }
}

@(private)
DtlsServerHello :: proc(dtls: ^Dtls, body: []byte) -> bool {
    if len(body) < 35 || get_u16(body) != DTLS_VERSION {
        return false
    }
    copy(dtls.server_random[:], body[2:34])
    at: int = 35 + int(body[34])
    if at + 3 > len(body) || get_u16(body[at:]) != CIPHER_SUITE || body[at + 2] != 0 {
        return false
    }
    at += 3
    if at + 2 > len(body) {
        return true
    }
    end: int = at + 2 + int(get_u16(body[at:]))
    if end > len(body) {
        return false
    }
    for at += 2; at + 4 <= end; at += 4 + int(get_u16(body[at + 2:])) {
        if get_u16(body[at:]) == 0x0017 {
            dtls.extended_master = true
        }
    }
    return true
}

@(private)
DtlsCertificate :: proc(rtc: ^WebRtc, body: []byte) -> bool {
    dtls: ^Dtls = &rtc.dtls
    if len(body) < 6 {
        return false
    }
    length: int = get_u24(body[3:])
    if length > len(body) - 6 {
        return false
    }
    der: []byte = body[6:6 + length]
    hash: [32]byte
    digest(der, hash[:])
    if hash != rtc.fingerprint {
        return false            // not the certificate the offer named: somebody else
    }
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    certificate, error := x509.parse(der, context.temp_allocator)
    if error != .None || certificate.public_key_algorithm != .ECDSA_P256 || len(certificate.ec_point) != 65 {
        return false
    }
    copy(dtls.server_point[:], certificate.ec_point)
    dtls.has_certificate = true
    return true
}

@(private)
DtlsKeyExchange :: proc(dtls: ^Dtls, body: []byte) -> bool {
    // curve type "named", group, point, then the signature over both randoms and these
    if !dtls.has_certificate || len(body) < 4 || body[0] != 3 {
        return false
    }
    dtls.group = get_u16(body[1:])
    length: int = int(body[3])
    parameters: int = 4 + length
    if dtls.group != GROUP_X25519 && dtls.group != GROUP_P256 || length > len(dtls.server_key) || parameters + 4 > len(body) {
        return false
    }
    if get_u16(body[parameters:]) != SIGNATURE_ECDSA_SHA256 {
        return false
    }
    signature_length: int = int(get_u16(body[parameters + 2:]))
    if signature_length > len(body) - parameters - 4 {
        return false
    }
    signed: [64 + 4 + 65]byte
    copy(signed[:32], dtls.client_random[:])
    copy(signed[32:64], dtls.server_random[:])
    copy(signed[64:], body[:parameters])
    public: ecdsa.Public_Key
    if !ecdsa.public_key_set_bytes(&public, .SECP256R1, dtls.server_point[:]) ||
       !ecdsa.verify_asn1(&public, .SHA256, signed[:64 + parameters], body[parameters + 4:parameters + 4 + signature_length]) {
        return false
    }
    dtls.server_key_length = copy(dtls.server_key[:], body[4:parameters])
    return true
}

// Our certificate, our half of the key exchange, the proof that the certificate is ours, then "from here on encrypted" and Finished.
@(private)
DtlsFinishFlight :: proc(rtc: ^WebRtc) -> bool {
    dtls: ^Dtls = &rtc.dtls
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    dtls.flight_length = 0
    body: [1200]byte
    if dtls.certificate_requested {
        put_u24(body[0:], dtls.certificate_length + 3)
        put_u24(body[3:], dtls.certificate_length)
        copy(body[6:], dtls.certificate[:dtls.certificate_length])
        DtlsFlightHandshake(dtls, HANDSHAKE_CERTIFICATE, 0, body[:6 + dtls.certificate_length]) or_return
    }

    curve: ecdh.Curve = .X25519 if dtls.group == GROUP_X25519 else .SECP256R1
    private: ecdh.Private_Key
    server: ecdh.Public_Key
    public: ecdh.Public_Key
    if !ecdh.private_key_generate(&private, curve) || !ecdh.public_key_set_bytes(&server, curve, dtls.server_key[:dtls.server_key_length]) {
        return false
    }
    ecdh.public_key_set_priv(&public, &private)
    size: int = 32 if curve == .X25519 else 65
    body[0] = u8(size)
    ecdh.public_key_bytes(&public, body[1:1 + size])
    shared: [32]byte
    ecdh.ecdh(&private, &server, shared[:]) or_return
    DtlsFlightHandshake(dtls, HANDSHAKE_CLIENT_KEY_EXCHANGE, 0, body[:1 + size]) or_return

    // the secrets: bound to the whole handshake so far when the server can (RFC 7627)
    if dtls.extended_master {
        session: [32]byte
        digest(dtls.transcript[:dtls.transcript_length], session[:])
        prf(shared[:], "extended master secret", session[:], nil, dtls.master[:])
    } else {
        prf(shared[:], "master secret", dtls.client_random[:], dtls.server_random[:], dtls.master[:])
    }
    block: [40]byte
    prf(dtls.master[:], "key expansion", dtls.server_random[:], dtls.client_random[:], block[:])
    copy(dtls.write_key[:], block[0:16])
    copy(dtls.read_key[:], block[16:32])
    copy(dtls.write_salt[:], block[32:36])
    copy(dtls.read_salt[:], block[36:40])
    dtls.has_keys = true

    if dtls.certificate_requested {
        signature, signed := ecdsa.sign_asn1(&dtls.key, .SHA256, dtls.transcript[:dtls.transcript_length], context.temp_allocator)
        if !signed {
            return false
        }
        put_u16(body[0:], SIGNATURE_ECDSA_SHA256)
        put_u16(body[2:], u16(len(signature)))
        copy(body[4:], signature)
        DtlsFlightHandshake(dtls, HANDSHAKE_CERTIFICATE_VERIFY, 0, body[:4 + len(signature)]) or_return
    }

    change: [1]byte = {1}
    DtlsFlightAdd(dtls, RECORD_CHANGE_CIPHER, 0, change[:]) or_return
    finished: [12]byte
    DtlsVerifyData(dtls, "client finished", finished[:])
    DtlsFlightHandshake(dtls, HANDSHAKE_FINISHED, 1, finished[:]) or_return

    dtls.phase = .FINISH_SENT
    dtls.resend_after = RESEND_MS
    DtlsSendFlight(rtc)
    return true
}

@(private)
DtlsVerifyData :: proc(dtls: ^Dtls, label: string, out: []byte) {
    hash: [32]byte
    digest(dtls.transcript[:dtls.transcript_length], hash[:])
    prf(dtls.master[:], label, hash[:], nil, out)
}

@(private)
digest :: proc(data: []byte, out: []byte) {
    context_256: sha2.Context_256
    sha2.init_256(&context_256)
    sha2.update(&context_256, data)
    sha2.final(&context_256, out)
}

// The pseudo random function of TLS 1.2 (P_SHA256) over label + a + b
@(private)
prf :: proc(secret: []byte, label: string, a, b: []byte, out: []byte) {
    seed: [128]byte
    length: int = copy(seed[:], label)
    length += copy(seed[length:], a)
    length += copy(seed[length:], b)
    chain: [32]byte
    hmac.sum(.SHA256, chain[:], seed[:length], secret)
    input: [32 + 128]byte
    for written := 0; written < len(out); {
        copy(input[:32], chain[:])
        copy(input[32:], seed[:length])
        block: [32]byte
        hmac.sum(.SHA256, block[:], input[:32 + length], secret)
        written += copy(out[written:], block[:])
        next: [32]byte
        hmac.sum(.SHA256, next[:], chain[:], secret)
        chain = next
    }
}

// ============================================================ tests

// A copy of an encrypted record is not taken a second time
@(test)
DtlsReplayTest :: proc(t: ^testing.T) {
    Wire :: struct { count, length: int, last: [1500]byte }
    wire: ^Wire = new(Wire)
    rtc: ^WebRtc = new(WebRtc)
    defer { free(wire); free(rtc) }
    rtc.output = {user = wire, send = proc(user: rawptr, to: net.Endpoint, data: []byte) {
        wire: ^Wire = cast(^Wire)user
        wire.count += 1
        wire.length = copy(wire.last[:], data)
    }}
    // one key both ways, so that what is sealed here can be opened here
    rtc.has_remote, rtc.state, rtc.dtls.phase, rtc.dtls.has_keys = true, .OPEN, .CONNECTED, true
    rtc.sctp.phase, rtc.sctp.tag = .ESTABLISHED, 7
    heartbeat: [SCTP_HEADER + 8]byte
    put_u32(heartbeat[4:], 7)
    heartbeat[SCTP_HEADER] = CHUNK_HEARTBEAT
    put_u16(heartbeat[SCTP_HEADER + 2:], 8)
    records: [3][100]byte
    lengths: [3]int
    for &record, i in records {
        DtlsSendRecord(rtc, RECORD_DATA, 1, heartbeat[:])
        lengths[i] = copy(record[:], wire.last[:wire.length])
    }
    take :: proc(rtc: ^WebRtc, wire: ^Wire, record: []byte) -> bool {
        before: int = wire.count
        DtlsDatagram(rtc, record)
        return wire.count > before
    }
    testing.expect(t, take(rtc, wire, records[1][:lengths[1]]))
    testing.expect(t, !take(rtc, wire, records[1][:lengths[1]]))
    testing.expect(t, take(rtc, wire, records[0][:lengths[0]]))     // late is fine, once
    testing.expect(t, !take(rtc, wire, records[0][:lengths[0]]))
    testing.expect(t, take(rtc, wire, records[2][:lengths[2]]))
}

// The handshake takes no orders from what anybody could have sent, and its messages only in their order
@(test)
DtlsHandshakeIsStrictTest :: proc(t: ^testing.T) {
    rtc: ^WebRtc = new(WebRtc)
    defer free(rtc)
    rtc.dtls.phase = .HELLO_SENT
    alert: [RECORD_HEADER + 2]byte
    alert[0] = RECORD_ALERT
    alert[12], alert[13], alert[14] = 2, 2, 40          // length 2; fatal, handshake_failure, not encrypted
    DtlsDatagram(rtc, alert[:])
    testing.expect_value(t, rtc.state, State.CONNECTING)

    DtlsMessage(rtc, HANDSHAKE_CERTIFICATE_REQUEST, 0, nil)
    testing.expect_value(t, rtc.state, State.CLOSED)
}

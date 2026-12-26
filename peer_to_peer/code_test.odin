#+build !js
package p2p

import "core:hash"
import serial "../binary_serialization"
import "core:net"
import "core:testing"

// ============================================================ tests

@(test)
InviteRoundTripTest :: proc(t: ^testing.T) {
    invite: Invite = {kind = .REPLY, session = 0x1122334455667788, id = 0xCAFEBABE}
    InviteSetName(&invite, "Ann the second")
    InviteAddCandidate(&invite, {address = net.IP4_Address{203, 0, 113, 9}, port = 54321})
    InviteAddCandidate(&invite, {address = net.IP4_Address{192, 168, 1, 20}, port = 40000})
    InviteAddCandidate(&invite, {address = net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 0x42}, port = 40001})
    testing.expect(t, !InviteAddCandidate(&invite, {address = net.IP6_Address{0x2001, 0x0db8, 0, 0, 0, 0, 0, 0x43}, port = 40001}))
    invite.nat_mapping = .DEPENDENT
    invite.nat_filtering = .PORT
    invite.port_delta = -2
    invite.last_port = 54321
    testing.expect(t, !InviteAddCandidate(&invite, invite.candidates[0]))

    buffer: [CODE_TEXT_MAX]byte
    text, ok := InviteEncode(invite, buffer[:])
    testing.expect(t, ok)

    decoded, decoded_ok := InviteDecode(text)
    testing.expect(t, decoded_ok)
    testing.expect(t, decoded == invite)
    testing.expect_value(t, InviteName(&decoded), "Ann the second")

    // pasted the way a chat app mangles it: lower case, spaces, a line break, I for 1
    mangled: [CODE_TEXT_MAX + 8]byte
    count: int
    for i in 0 ..< len(text) {
        c: byte = text[i]
        if c == '-' {
            mangled[count] = ' '
            count += 1
            continue
        }
        if c == '1' {
            c = 'I'
        } else if c >= 'A' && c <= 'Z' {
            c += 'a' - 'A'
        }
        mangled[count] = c
        count += 1
    }
    mangled[count] = '\n'
    count += 1
    again, again_ok := InviteDecode(string(mangled[:count]))
    testing.expect(t, again_ok)
    testing.expect(t, again == invite)
}

@(test)
InviteRejectsDamageTest :: proc(t: ^testing.T) {
    invite: Invite = {kind = .INVITE, session = 7, id = 9}
    InviteAddCandidate(&invite, {address = net.IP4_Address{10, 0, 0, 1}, port = 1000})
    buffer: [CODE_TEXT_MAX]byte
    text, _ := InviteEncode(invite, buffer[:])

    // one changed character: the crc must catch it
    damaged: [CODE_TEXT_MAX]byte
    copy(damaged[:], text)
    damaged[3] = 'Z' if damaged[3] != 'Z' else 'Y'
    _, damaged_ok := InviteDecode(string(damaged[:len(text)]))
    testing.expect(t, !damaged_ok)

    _, cut_ok := InviteDecode(text[:len(text) / 2])
    testing.expect(t, !cut_ok)
    _, bad_ok := InviteDecode("hello world!")
    testing.expect(t, !bad_ok)
    _, empty_ok := InviteDecode("")
    testing.expect(t, !empty_ok)
}

// One wrong character is found and named; two wrong ones, a code that is fine and rubbish get no suggestion.
@(test)
InviteSuggestFixesOneCharacterTest :: proc(t: ^testing.T) {
    invite: Invite = {kind = .INVITE, session = 7, id = 9}
    InviteAddCandidate(&invite, {address = net.IP4_Address{10, 0, 0, 1}, port = 1000})
    buffer: [CODE_TEXT_MAX]byte
    text, _ := InviteEncode(invite, buffer[:])

    out: [CODE_TEXT_MAX]byte
    _, _, same := InviteSuggest(text, out[:])
    testing.expect(t, !same)

    // every place of the code, a mistyped letter each: the sender's code comes back, dashes where they were
    damaged: [CODE_TEXT_MAX]byte
    for at in 0 ..< len(text) {
        if text[at] == '-' {
            continue
        }
        copy(damaged[:], text)
        damaged[at] = 'Z' if damaged[at] != 'Z' else 'Y'
        fixed, place, ok := InviteSuggest(string(damaged[:len(text)]), out[:])
        testing.expect(t, ok)
        testing.expect_value(t, fixed, text)
        _, back_ok := InviteDecode(fixed)
        testing.expect(t, back_ok)
        testing.expect(t, place >= 0 && place <= at)
    }

    copy(damaged[:], text)
    damaged[0] = 'Z' if damaged[0] != 'Z' else 'Y'
    damaged[3] = 'Z' if damaged[3] != 'Z' else 'Y'
    _, _, two := InviteSuggest(string(damaged[:len(text)]), out[:])
    testing.expect(t, !two)
    _, _, rubbish := InviteSuggest("hello world!", out[:])
    testing.expect(t, !rubbish)
}

// The relay fields and the short form: a code with no addresses is accepted only when it names a relay and a key there.
@(test)
InviteDerpTest :: proc(t: ^testing.T) {
    invite: Invite = {kind = .INVITE, session = 77, id = 5, derp_server = 8}
    for i in 0 ..< 32 {
        invite.derp_key[i] = u8(i + 1)
    }
    InviteSetName(&invite, "Host")
    buffer: [CODE_TEXT_MAX]byte
    text, ok := InviteEncode(invite, buffer[:])
    testing.expect(t, ok)
    testing.expect(t, len(text) < 160)                                   // no addresses, the relay and its key (32 bytes) take their place
    decoded, decoded_ok := InviteDecode(text)
    testing.expect(t, decoded_ok)
    testing.expect(t, decoded == invite)

    // addresses plus relay
    InviteAddCandidate(&invite, {address = net.IP4_Address{203, 0, 113, 9}, port = 54321})
    text, ok = InviteEncode(invite, buffer[:])
    testing.expect(t, ok)
    decoded, decoded_ok = InviteDecode(text)
    testing.expect(t, decoded_ok && decoded == invite)

    // no addresses and no relay is nothing to connect to
    nothing: Invite = {kind = .INVITE, session = 77, id = 5}
    text, ok = InviteEncode(nothing, buffer[:])
    testing.expect(t, ok)
    _, decoded_ok = InviteDecode(text)
    testing.expect(t, !decoded_ok)

    // a relay number that does not exist
    invite.derp_server = u8(len(DERP_SERVERS) + 1)
    text, ok = InviteEncode(invite, buffer[:])
    testing.expect(t, ok)
    _, decoded_ok = InviteDecode(text)
    testing.expect(t, !decoded_ok)

    // binary form with its crc, as used in SIGNAL packets
    invite.derp_server = 3
    binary: [CODE_BINARY_MAX]byte
    length: int = InviteToBinary(invite, binary[:])
    testing.expect(t, length > 0)
    again, again_ok := InviteFromBinary(binary[:length])
    testing.expect(t, again_ok && again == invite)
    binary[5] ~= 1
    _, again_ok = InviteFromBinary(binary[:length])
    testing.expect(t, !again_ok)
}

@(test)
InviteExplainTest :: proc(t: ^testing.T) {
    invite: Invite = {kind = .INVITE, session = 5, id = 9}
    InviteAddCandidate(&invite, {address = net.IP4_Address{203, 0, 113, 9}, port = 1234})
    text_buffer: [CODE_TEXT_MAX]byte
    text, _ := InviteEncode(invite, text_buffer[:])
    fault, _ := InviteExplain(text)
    testing.expect_value(t, fault, InviteFault.NONE)
    fault, _ = InviteExplain("!!! no code ???")
    testing.expect_value(t, fault, InviteFault.NOT_A_CODE)
    // one character changed: the checksum says
    changed: [CODE_TEXT_MAX]byte
    copy(changed[:], text)
    changed[3] = 'A' if changed[3] != 'A' else 'B'
    fault, _ = InviteExplain(string(changed[:len(text)]))
    testing.expect_value(t, fault, InviteFault.DAMAGED)
    // the same code written by a program of another version: the envelope is the same, only the first byte and the checksum differ
    binary: [CODE_BINARY_MAX]byte
    length := InviteToBinary(invite, binary[:])
    binary[0] = INVITE_VERSION + 1
    body := binary[:length - 4]
    check := hash.crc32(body)
    {
        writer: serial.Writer
        serial.WriterInit(&writer, binary[length - 4:length])
        serial.WriteU32(&writer, check)
    }
    other: [CODE_TEXT_MAX]byte
    other_text := string(other[:TextEncode(binary[:length], other[:])])
    version: u8
    fault, version = InviteExplain(other_text)
    testing.expect_value(t, fault, InviteFault.OTHER_VERSION)
    testing.expect_value(t, version, INVITE_VERSION + 1)
    testing.expect(t, len(InviteFaultText(fault, version)) > 10, "a sentence")
}

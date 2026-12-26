// Session codes: what two people copy and paste to find each other without a server.
//
// An Invite holds the candidate addresses of one side (where it can be reached), a random session and peer id, and a name.
// The host makes an INVITE, the guest pastes it and answers with a REPLY, the host pastes the reply. After that both sides
// send packets at the same time (see link.odin) and the NATs let them through.
//
// Text form: binary fields (serial Writer) + crc32, written in Crockford base32 (no I L O U, case free, dashes and spaces
// ignored when reading) so it survives chat apps, line wraps and being typed from a phone. No allocation: the caller gives
// the text buffer, the decoded Invite is plain data.
package p2p

import "core:fmt"
import "core:hash"
import "core:net"
import serial "../binary_serialization"

INVITE_VERSION :: u8(8)            // also stands for the packet format of the link
NAME_MAX :: 24
SECRET_SIZE :: 16                   // the key material of a session: only an INVITE carries it
MAX_CANDIDATES :: 6
CODE_BINARY_MAX :: 1 + 1 + 8 + 4 + 1 + NAME_MAX + 1 + MAX_CANDIDATES * 7 + 12 + 5 + 1 + 1 + DERP_HOST_MAX + 32 + SECRET_SIZE + 4
CODE_TEXT_MAX :: (CODE_BINARY_MAX * 8 + 4) / 5 + CODE_BINARY_MAX     // characters plus the dashes between groups of 5

CODE_ALPHABET := "0123456789ABCDEFGHJKMNPQRSTVWXYZ"

InviteKind :: enum u8 {
    INVITE = 1,         // made by the host, pasted by the guest
    REPLY = 2,          // made by the guest, pasted by the host
}

Invite :: struct {
    kind: InviteKind,
    session: u64,                   // random, chosen by the host, the same in the whole session
    id: u32,                        // random, identifies the sender in punch packets (addresses can change, this does not)
    name: [NAME_MAX]byte,
    name_len: int,
    candidates: [MAX_CANDIDATES]net.Endpoint,
    candidate_count: int,
    // what the sender measured about its NAT, so the other side can pick a way to reach it (see LinkSpray)
    nat_mapping: NatMapping,
    nat_filtering: NatFiltering,
    port_delta: int,                // public port step of a symmetric NAT, 0 = unknown
    last_port: int,                 // the last public port it handed out while gathering
    // A DERP relay both sides can use (see derp.odin): the index in DERP_SERVERS plus one (0 = none) and the sender's public key there.
    // With it the code can be short (no candidates): the rest travels through the relay.
    derp_server: u8,                // DERP_CUSTOM: a relay that is not in the list, its name is in derp_host
    derp_host: [DERP_HOST_MAX]byte,
    derp_host_length: int,
    derp_key: [32]byte,
    // Chosen by the host and handed only through the invite. Every packet of the session is sealed with a key made from it, so
    // whoever does not hold the code cannot read, forge or replay anything, however the packets travel.
    secret: [SECRET_SIZE]byte,
}

// The relay an invite names ("" when none).
InviteDerpHost :: proc(invite: ^Invite) -> string {
    switch {
    case invite.derp_server == DERP_CUSTOM:
        return string(invite.derp_host[:invite.derp_host_length])
    case invite.derp_server != 0 && int(invite.derp_server) <= len(DERP_SERVERS):
        return DERP_SERVERS[invite.derp_server - 1].host
    }
    return ""
}

InviteSetName :: proc(invite: ^Invite, name: string) {
    invite.name_len = min(len(name), NAME_MAX)
    copy(invite.name[:invite.name_len], name)
}

InviteName :: proc(invite: ^Invite) -> string {
    return string(invite.name[:invite.name_len])
}

// Adds a candidate (IPv4, or one IPv6). Duplicates and a full list are ignored (returns false).
InviteAddCandidate :: proc(invite: ^Invite, endpoint: net.Endpoint) -> bool {
    if _, is_v6 := endpoint.address.(net.IP6_Address); is_v6 {
        for i in 0 ..< invite.candidate_count {
            if _, other_v6 := invite.candidates[i].address.(net.IP6_Address); other_v6 {
                return false
            }
        }
    }
    for i in 0 ..< invite.candidate_count {
        if invite.candidates[i] == endpoint {
            return false
        }
    }
    if invite.candidate_count >= MAX_CANDIDATES {
        return false
    }
    invite.candidates[invite.candidate_count] = endpoint
    invite.candidate_count += 1
    return true
}

// The invite as bytes with its crc (what goes into a code and into a SIGNAL packet). Returns the length, 0 when it does not fit.
InviteToBinary :: proc(invite: Invite, binary: []byte) -> int {
    assert(len(binary) >= CODE_BINARY_MAX)
    writer: serial.Writer
    serial.WriterInit(&writer, binary)
    serial.WriteU8(&writer, INVITE_VERSION)
    serial.WriteU8(&writer, u8(invite.kind))
    serial.WriteU64(&writer, invite.session)
    serial.WriteU32(&writer, invite.id)
    serial.WriteU8(&writer, u8(invite.name_len))
    name: [NAME_MAX]byte = invite.name
    serial.WriteBytes(&writer, name[:invite.name_len])
    serial.WriteU8(&writer, u8(invite.candidate_count))
    for i in 0 ..< invite.candidate_count {
        switch address in invite.candidates[i].address {
        case net.IP4_Address:
            serial.WriteU8(&writer, 4)
            ip4: net.IP4_Address = address
            serial.WriteBytes(&writer, ip4[:])
        case net.IP6_Address:
            serial.WriteU8(&writer, 6)
            for part in address {
                serial.WriteU8(&writer, u8(u16(part) >> 8))
                serial.WriteU8(&writer, u8(u16(part)))
            }
        case:
            return 0
        }
        serial.WriteU16(&writer, u16(invite.candidates[i].port))
    }
    serial.WriteU8(&writer, u8(invite.nat_mapping))
    serial.WriteU8(&writer, u8(invite.nat_filtering))
    serial.WriteU8(&writer, u8(i8(invite.port_delta)))
    serial.WriteU16(&writer, u16(invite.last_port))
    serial.WriteU8(&writer, invite.derp_server)
    if invite.derp_server == DERP_CUSTOM {
        serial.WriteU8(&writer, u8(invite.derp_host_length))
        host: [DERP_HOST_MAX]byte = invite.derp_host
        serial.WriteBytes(&writer, host[:invite.derp_host_length])
    }
    if invite.derp_server != 0 {
        key: [32]byte = invite.derp_key
        serial.WriteBytes(&writer, key[:])
    }
    if invite.kind == .INVITE {
        secret: [SECRET_SIZE]byte = invite.secret
        serial.WriteBytes(&writer, secret[:])
    }
    // the check catches a typo or a half copied code before any packet is sent
    serial.WriteU32(&writer, hash.crc32(binary[:writer.offset]))
    if !serial.WriterOk(&writer) {
        return 0
    }
    return writer.offset
}

// Writes the text code into `out` (CODE_TEXT_MAX is enough) and returns it as a view of `out`.
InviteEncode :: proc(invite: Invite, out: []byte) -> (text: string, ok: bool) {
    assert(len(out) >= CODE_TEXT_MAX)
    binary: [CODE_BINARY_MAX]byte
    length: int = InviteToBinary(invite, binary[:])
    if length == 0 {
        return
    }
    return string(out[:TextEncode(binary[:length], out)]), true
}

// Reads a code the way people paste it: any case, with dashes, spaces, line breaks, I/L/O typed for 1/1/0.
InviteDecode :: proc(text: string) -> (invite: Invite, ok: bool) {
    binary: [CODE_BINARY_MAX + 8]byte
    length: int = TextDecode(text, binary[:]) or_return
    return InviteFromBinary(binary[:length])
}

// Why a pasted text is not a code: the program says it at once and in words instead of timing out (the idea of a hello with a fixed version offset, Cheetah). A code of
// another version still has the same envelope (text, checksum, version byte first), so its version can be read: the person learns that one side needs an update.
InviteFault :: enum {
    NONE,
    NOT_A_CODE,         // the text has characters no code has, or is too short
    DAMAGED,            // the checksum does not match: a character was mistyped or cut (`InviteSuggest` may find it)
    OTHER_VERSION,      // a code of a program with another INVITE_VERSION
    INVALID,            // the checksum is right and the version too, but the content is not an invitation
}

InviteExplain :: proc(text: string) -> (fault: InviteFault, version: u8) {
    binary: [CODE_BINARY_MAX + 8]byte
    length, decoded := TextDecode(text, binary[:])
    if !decoded || length < 5 { return .NOT_A_CODE, 0 }
    check: u32
    {
        reader: serial.Reader
        serial.ReaderInit(&reader, binary[length - 4:length])
        check = serial.ReadU32(&reader)
    }
    if check != hash.crc32(binary[:length - 4]) { return .DAMAGED, 0 }
    if binary[0] != INVITE_VERSION { return .OTHER_VERSION, binary[0] }
    if _, ok := InviteFromBinary(binary[:length]); !ok { return .INVALID, binary[0] }
    return .NONE, binary[0]
}

// A sentence for the person, empty for a good code
InviteFaultText :: proc(fault: InviteFault, version: u8, allocator := context.temp_allocator) -> string {
    switch fault {
    case .NONE: return ""
    case .NOT_A_CODE: return "that is not a code"
    case .DAMAGED: return "that code does not check out: a character is wrong or missing"
    case .OTHER_VERSION: return fmt.aprintf("that code is of another version of the program (%d, this one is %d): one side needs an update", version, INVITE_VERSION, allocator = allocator)
    case .INVALID: return "that code is damaged inside"
    }
    return ""
}

InviteFromBinary :: proc(binary: []byte) -> (invite: Invite, ok: bool) {
    length: int = len(binary)
    if length < 4 {
        return
    }
    body: []byte = binary[:length - 4]
    check: u32
    {
        reader: serial.Reader
        serial.ReaderInit(&reader, binary[length - 4:length])
        check = serial.ReadU32(&reader)
    }
    if check != hash.crc32(body) {
        return
    }

    reader: serial.Reader
    serial.ReaderInit(&reader, body)
    if serial.ReadU8(&reader) != INVITE_VERSION {
        return
    }
    invite.kind = InviteKind(serial.ReadU8(&reader))
    invite.session = serial.ReadU64(&reader)
    invite.id = serial.ReadU32(&reader)
    invite.name_len = int(serial.ReadU8(&reader))
    if invite.name_len > NAME_MAX {
        return
    }
    copy(invite.name[:], serial.ReadBytes(&reader, invite.name_len))
    count: int = int(serial.ReadU8(&reader))
    if count > MAX_CANDIDATES {
        return
    }
    for _ in 0 ..< count {
        family: u8 = serial.ReadU8(&reader)
        address: net.Address
        switch family {
        case 4:
            ip4: [4]byte
            copy(ip4[:], serial.ReadBytes(&reader, 4))
            address = net.IP4_Address(ip4)
        case 6:
            ip6: net.IP6_Address
            for i in 0 ..< 8 {
                high: u16 = u16(serial.ReadU8(&reader))
                ip6[i] = u16be(high << 8 | u16(serial.ReadU8(&reader)))
            }
            address = ip6
        case:
            return
        }
        port: u16 = serial.ReadU16(&reader)
        InviteAddCandidate(&invite, {address = address, port = int(port)})
    }
    mapping: u8 = serial.ReadU8(&reader)
    filtering: u8 = serial.ReadU8(&reader)
    if mapping > u8(max(NatMapping)) || filtering > u8(max(NatFiltering)) {
        return
    }
    invite.nat_mapping = NatMapping(mapping)
    invite.nat_filtering = NatFiltering(filtering)
    invite.port_delta = int(i8(serial.ReadU8(&reader)))
    invite.last_port = int(serial.ReadU16(&reader))
    invite.derp_server = serial.ReadU8(&reader)
    if invite.derp_server != 0 {
        if invite.derp_server == DERP_CUSTOM {
            invite.derp_host_length = int(serial.ReadU8(&reader))
            if invite.derp_host_length == 0 || invite.derp_host_length > DERP_HOST_MAX {
                return
            }
            copy(invite.derp_host[:], serial.ReadBytes(&reader, invite.derp_host_length))
        } else if int(invite.derp_server) > len(DERP_SERVERS) {
            return
        }
        copy(invite.derp_key[:], serial.ReadBytes(&reader, 32))
    }
    if invite.kind == .INVITE {
        copy(invite.secret[:], serial.ReadBytes(&reader, SECRET_SIZE))
    }
    if !serial.ReaderOk(&reader) || serial.ReaderRemaining(&reader) != 0 {
        return
    }
    // a code without addresses is only valid when it says where to find the sender: a relay both sides use
    if invite.kind != .INVITE && invite.kind != .REPLY || invite.candidate_count == 0 && invite.derp_server == 0 {
        return
    }
    return invite, true
}

// ============================================================ Crockford base32 text

// Bytes to text in groups of 5 characters separated by '-'. `out` needs CODE_TEXT_MAX when data is CODE_BINARY_MAX long.
TextEncode :: proc(data: []byte, out: []byte) -> int {
    length: int
    bits: u32
    bit_count: u32
    chars: int
    put :: proc(out: []byte, length: ^int, chars: ^int, value: u32) {
        if chars^ > 0 && chars^ % 5 == 0 {
            out[length^] = '-'
            length^ += 1
        }
        out[length^] = CODE_ALPHABET[value]
        length^ += 1
        chars^ += 1
    }
    for b in data {
        bits = bits << 8 | u32(b)
        bit_count += 8
        for bit_count >= 5 {
            put(out, &length, &chars, (bits >> (bit_count - 5)) & 31)
            bit_count -= 5
        }
    }
    if bit_count > 0 {
        put(out, &length, &chars, (bits << (5 - bit_count)) & 31)
    }
    return length
}

// The 5 bit value of a character of a code as people type it (any case, I/L as 1, O as 0), -1 for anything else.
CodeValue :: proc(char: byte) -> int {
    c: byte = char
    switch c {
    case 'o', 'O':
        return 0
    case 'i', 'I', 'l', 'L':
        return 1
    case 'a' ..= 'z':
        c -= 'a' - 'A'
    }
    for j in 0 ..< len(CODE_ALPHABET) {
        if CODE_ALPHABET[j] == c {
            return j
        }
    }
    return -1
}

// Text to bytes. Fails on a character that is not part of the alphabet.
TextDecode :: proc(text: string, out: []byte) -> (length: int, ok: bool) {
    bits: u32
    bit_count: u32
    for i in 0 ..< len(text) {
        switch text[i] {
        case '-', ' ', '\n', '\r', '\t':
            continue
        }
        value: int = CodeValue(text[i])
        if value < 0 {
            return
        }
        bits = bits << 5 | u32(value)
        bit_count += 5
        if bit_count >= 8 {
            if length >= len(out) {
                return
            }
            out[length] = byte(bits >> (bit_count - 8))
            length += 1
            bit_count -= 8
        }
    }
    return length, true
}

// A code that fails its checksum with ONE character wrong (a mistyped or misread letter): the code with that character
// corrected, written into `out` (CODE_TEXT_MAX), and the place of the character among the code's characters (dashes and
// spaces not counted). The checksum is 32 bits, so a correction that passes it is the sender's code, not a lucky
// guess; nothing is suggested for a code that decodes already or that is wrong in two places.
InviteSuggest :: proc(text: string, out: []byte) -> (fixed: string, place: int, ok: bool) {
    symbols: [CODE_TEXT_MAX]byte
    count: int
    for i in 0 ..< len(text) {
        switch text[i] {
        case '-', ' ', '\n', '\r', '\t':
            continue
        }
        value: int = CodeValue(text[i])
        if value < 0 || count >= len(symbols) {
            return
        }
        symbols[count] = byte(value)
        count += 1
    }
    pack :: proc(symbols: []byte, binary: []byte) -> int {
        length: int
        bits: u32
        bit_count: u32
        for v in symbols {
            bits = bits << 5 | u32(v)
            bit_count += 5
            if bit_count >= 8 {
                if length >= len(binary) {
                    return -1
                }
                binary[length] = byte(bits >> (bit_count - 8))
                length += 1
                bit_count -= 8
            }
        }
        return length
    }
    binary: [CODE_BINARY_MAX + 8]byte
    valid :: proc(binary: []byte) -> bool {
        if len(binary) < 4 {
            return false
        }
        reader: serial.Reader
        serial.ReaderInit(&reader, binary[len(binary) - 4:])
        return serial.ReadU32(&reader) == hash.crc32(binary[:len(binary) - 4])
    }
    length: int = pack(symbols[:count], binary[:])
    if length < 0 || valid(binary[:length]) {
        return
    }
    for at in 0 ..< count {
        was: byte = symbols[at]
        for v in 0 ..< 32 {
            if byte(v) == was {
                continue
            }
            symbols[at] = byte(v)
            length = pack(symbols[:count], binary[:])
            if length > 0 && valid(binary[:length]) {
                return string(out[:TextEncode(binary[:length], out)]), at, true
            }
        }
        symbols[at] = was
    }
    return
}

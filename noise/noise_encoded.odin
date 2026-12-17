package noise

// The node tree strings of the FastNoise2 Node Editor (Base64 of a byte stream, with runs of 'A' packed as '@' and a count) read into a `Noise`.

ENCODED_REFERENCE :: u8(255)

@(private="file")
Stream :: struct {
    bytes:     []u8,
    position:  int,
    end_stack: int,      // node ends that were packed into the last end marker and are not handed out yet
}

@(private="file")
base64Value :: proc(c: u8) -> int {
    switch c {
    case 'A' ..= 'Z': return int(c - 'A')
    case 'a' ..= 'z': return int(c - 'a') + 26
    case '0' ..= '9': return int(c - '0') + 52
    case '+': return 62
    case '/': return 63
    }
    return -1
}

// Decodes into `out` (the bytes are at most 3/4 of the unpacked text); the bytes, or nil for a malformed string or a buffer that is too small
EncodedDecodeBase64 :: proc(text: string, out: []u8) -> []u8 {
    // the unpacked characters are produced one at a time through `next`
    index: int
    run: int
    next := proc(text: string, index: ^int, run: ^int) -> (c: u8, ok: bool) {
        if run^ > 0 {
            run^ -= 1
            return 'A', true
        }
        if index^ >= len(text) { return 0, false }
        c = text[index^]
        index^ += 1
        if c == '@' {
            if index^ >= len(text) { return 0, false }
            count: int = base64Value(text[index^])
            index^ += 1
            if count < 0 { return 0, false }
            run^ = count + 2    // the 'A' returned now is the first of count + 3
            return 'A', true
        }
        return c, true
    }
    // length of the unpacked text
    unpacked: int
    {
        i: int
        for i < len(text) {
            if text[i] == '@' {
                if i + 1 >= len(text) { return nil }
                count: int = base64Value(text[i + 1])
                if count < 0 { return nil }
                unpacked += count + 3
                i += 2
            } else {
                unpacked += 1
                i += 1
            }
        }
    }
    if unpacked == 0 || unpacked % 4 != 0 { return nil }
    length: int = unpacked / 4 * 3
    if text[len(text) - 1] == '=' {
        length -= 1
        if len(text) > 1 && text[len(text) - 2] == '=' { length -= 1 }
    }
    if length > len(out) { return nil }
    written: int
    for block in 0 ..< unpacked / 4 {
        values: [4]int
        for k in 0 ..< 4 {
            c, ok := next(text, &index, &run)
            if !ok { return nil }
            values[k] = max(0, base64Value(c))    // '=' counts as 0 like the reference
        }
        triple: int = values[0] << 18 | values[1] << 12 | values[2] << 6 | values[3]
        for k in 0 ..< 3 {
            if written < length {
                out[written] = u8(triple >> uint(16 - 8 * k) & 0xFF)
                written += 1
            }
        }
        _ = block
    }
    return out[:length]
}

@(private="file")
readInt :: proc(stream: ^Stream, $T: typeid) -> (value: T, ok: bool) {
    if stream.end_stack > 0 || stream.position + size_of(T) > len(stream.bytes) { return {}, false }
    for i in 0 ..< size_of(T) { value |= T(stream.bytes[stream.position + i]) << uint(8 * i) }
    stream.position += size_of(T)
    return value, true
}

MEMBER_VARIABLE :: u8(0)
MEMBER_LOOKUP :: u8(1)
MEMBER_HYBRID_LOOKUP :: u8(2)
MEMBER_HYBRID_VARIABLE :: u8(3)
MEMBER_NODE_END :: u8(4)

// A member marker: the type in the low 3 bits, the index in the high 5
@(private="file")
readMember :: proc(stream: ^Stream) -> (type, index: u8, ok: bool) {
    if stream.end_stack > 0 {
        stream.end_stack -= 1
        return MEMBER_NODE_END, 0, true
    }
    if stream.position >= len(stream.bytes) { return 0, 0, false }
    data: u8 = stream.bytes[stream.position]
    stream.position += 1
    type, index = data & 7, data >> 3
    if type == MEMBER_NODE_END { stream.end_stack = int(index) }
    return type, index, true
}

@(private="file")
readNode :: proc(noise: ^Noise, stream: ^Stream, references: []i32, reference_count: ^int) -> (node: i32, ok: bool) {
    kind_id: u8
    kind_id, ok = readInt(stream, u8)
    if !ok { return NONE, false }
    if kind_id == ENCODED_REFERENCE {
        id: u16
        id, ok = readInt(stream, u16)
        if !ok || int(id) >= reference_count^ { return NONE, false }
        return references[id], true
    }
    if int(kind_id) >= NODE_COUNT { return NONE, false }
    node = NoiseNew(noise, NodeKind(kind_id))
    if node == NONE { return NONE, false }
    info: ^NodeInfo = &NODE_INFO[NodeKind(kind_id)]
    type, index: u8
    type, index, ok = readMember(stream)
    if !ok { return NONE, false }
    for type == MEMBER_VARIABLE {
        bits: u32
        bits, ok = readInt(stream, u32)
        if !ok { return NONE, false }
        if int(index) < len(info.vars) { NoiseSetInt(noise, node, int(index), i32(bits)) }
        type, index, ok = readMember(stream)
        if !ok { return NONE, false }
    }
    if type == MEMBER_LOOKUP {
        for i in 0 ..< int(index) {
            source: i32
            source, ok = readNode(noise, stream, references, reference_count)
            if !ok { return NONE, false }
            if i < len(info.lookups) { NoiseSetLookup(noise, node, i, source) }
        }
        // a lookup the string does not have is a constant
        for i in int(index) ..< len(info.lookups) {
            constant: i32 = NoiseNew(noise, .Constant)
            if constant == NONE { return NONE, false }
            NoiseSetLookup(noise, node, i, constant)
        }
        type, index, ok = readMember(stream)
        if !ok { return NONE, false }
    }
    for type != MEMBER_NODE_END {
        switch type {
        case MEMBER_HYBRID_LOOKUP:
            source: i32
            source, ok = readNode(noise, stream, references, reference_count)
            if !ok { return NONE, false }
            if int(index) < len(info.hybrids) { NoiseSetHybridNode(noise, node, int(index), source) }
        case MEMBER_HYBRID_VARIABLE:
            bits: u32
            bits, ok = readInt(stream, u32)
            if !ok { return NONE, false }
            if int(index) < len(info.hybrids) { NoiseSetHybridValue(noise, node, int(index), transmute(f32)bits) }
        case: return NONE, false
        }
        type, index, ok = readMember(stream)
        if !ok { return NONE, false }
    }
    if reference_count^ >= len(references) { return NONE, false }
    references[reference_count^] = node
    reference_count^ += 1
    return node, true
}

// Builds the tree of an encoded string in `noise` and returns its root (NONE when the string is malformed or a buffer is too small). `bytes` takes the decoded bytes and `references` one entry per
// node of the string (the string can use a node several times).
NoiseFromEncoded :: proc(noise: ^Noise, text: string, bytes: []u8, references: []i32) -> i32 {
    decoded: []u8 = EncodedDecodeBase64(text, bytes)
    if decoded == nil { return NONE }
    stream: Stream = {bytes = decoded}
    reference_count: int
    root, ok := readNode(noise, &stream, references, &reference_count)
    if !ok { return NONE }
    return root
}

#+build !js
package light

// Little endian bincode 1.x pieces (fixed width integers, u64 length prefixes, u32 enum tags), written from the wire facts in
// references/freenet/spike_gateway/FINDINGS.md. Both sides work on caller storage: a message that does not fit sets `failed`.

Out :: struct {
    data: []u8,
    length: int,
    failed: bool,
}

OutInit :: proc(out: ^Out, buffer: []u8) {
    out^ = {data = buffer}
}

OutResult :: proc(out: ^Out) -> []u8 {
    return out.data[:out.length] if !out.failed else nil
}

outBytes :: proc(out: ^Out, bytes: []u8) {
    if out.failed || out.length + len(bytes) > len(out.data) {
        out.failed = true
        return
    }
    copy(out.data[out.length:], bytes)
    out.length += len(bytes)
}

outU8 :: proc(out: ^Out, value: u8) {
    one: [1]u8 = {value}
    outBytes(out, one[:])
}

outU16 :: proc(out: ^Out, value: u16) {
    two: [2]u8 = {u8(value), u8(value >> 8)}
    outBytes(out, two[:])
}

outU32 :: proc(out: ^Out, value: u32) {
    four: [4]u8
    for i in 0 ..< 4 {
        four[i] = u8(value >> uint(8 * i))
    }
    outBytes(out, four[:])
}

outU64 :: proc(out: ^Out, value: u64) {
    eight: [8]u8
    for i in 0 ..< 8 {
        eight[i] = u8(value >> uint(8 * i))
    }
    outBytes(out, eight[:])
}

// Vec<u8>, Bytes, String: u64 length, then the bytes.
outBlob :: proc(out: ^Out, bytes: []u8) {
    outU64(out, u64(len(bytes)))
    outBytes(out, bytes)
}

// SocketAddr as serde writes it for a binary format: enum tag 0 (V4), four address bytes, the port.
outAddrV4 :: proc(out: ^Out, ip: [4]u8, port: u16) {
    address: [4]u8 = ip
    outU32(out, 0)
    outBytes(out, address[:])
    outU16(out, port)
}

In :: struct {
    data: []u8,
    at: int,
    failed: bool,
}

inBytes :: proc(in_: ^In, count: int) -> []u8 {
    if in_.failed || count < 0 || in_.at + count > len(in_.data) {
        in_.failed = true
        return nil
    }
    bytes: []u8 = in_.data[in_.at:in_.at + count]
    in_.at += count
    return bytes
}

inU8 :: proc(in_: ^In) -> u8 {
    bytes: []u8 = inBytes(in_, 1)
    return bytes[0] if !in_.failed else 0
}

inU16 :: proc(in_: ^In) -> u16 {
    bytes: []u8 = inBytes(in_, 2)
    return u16(bytes[0]) | u16(bytes[1]) << 8 if !in_.failed else 0
}

inU32 :: proc(in_: ^In) -> u32 {
    bytes: []u8 = inBytes(in_, 4)
    if in_.failed {
        return 0
    }
    return u32(bytes[0]) | u32(bytes[1]) << 8 | u32(bytes[2]) << 16 | u32(bytes[3]) << 24
}

inU64 :: proc(in_: ^In) -> u64 {
    low: u64 = u64(inU32(in_))
    high: u64 = u64(inU32(in_))
    return low | high << 32
}

inBlob :: proc(in_: ^In) -> []u8 {
    count: u64 = inU64(in_)
    if count > u64(len(in_.data)) {
        in_.failed = true
        return nil
    }
    return inBytes(in_, int(count))
}

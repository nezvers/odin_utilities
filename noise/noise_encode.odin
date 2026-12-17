package noise

// The other way of noise_encoded.odin: a tree written as the string the FastNoise2 Node Editor reads (a node used by several parents is written once, then referred to).

@(private="file")
Writer :: struct {
    bytes:     []u8,
    length:    int,
    end_stack: int,
    failed:    bool,
}

@(private="file")
put :: proc(w: ^Writer, value: u8) {
    // the node ends that are waiting are written first, as one marker
    flushEnds(w)
    if w.length >= len(w.bytes) { w.failed = true; return }
    w.bytes[w.length] = value
    w.length += 1
}

@(private="file")
flushEnds :: proc(w: ^Writer) {
    if w.end_stack > 0 {
        marker: u8 = MEMBER_NODE_END | u8(w.end_stack - 1) << 3
        w.end_stack = 0
        put(w, marker)
    }
}

@(private="file")
putInt :: proc(w: ^Writer, value: u32, size: int) {
    for i in 0 ..< size { put(w, u8(value >> uint(8 * i))) }
}

@(private="file")
writeNode :: proc(noise: ^Noise, w: ^Writer, id: i32, references: []i32, reference_count: ^int) -> bool {
    if id == NONE { return false }
    if references[id] >= 0 {
        put(w, ENCODED_REFERENCE)
        putInt(w, u32(references[id]), 2)
        return !w.failed
    }
    node: ^Node = &noise.nodes[id]
    info: ^NodeInfo = &NODE_INFO[node.kind]
    put(w, u8(node.kind))
    for v, i in info.vars {
        default_bits: i32 = transmute(i32)v.default_float if v.type == .FLOAT else v.default_int
        if node.vars[i].i != default_bits {
            put(w, MEMBER_VARIABLE | u8(i) << 3)
            putInt(w, u32(node.vars[i].i), 4)
        }
    }
    if len(info.lookups) > 0 { put(w, MEMBER_LOOKUP | u8(len(info.lookups)) << 3) }
    for i in 0 ..< len(info.lookups) {
        if !writeNode(noise, w, node.lookups[i], references, reference_count) { return false }
    }
    for h, i in info.hybrids {
        source: Hybrid = node.hybrids[i]
        if source.node == NONE {
            if source.value != h.default {
                put(w, MEMBER_HYBRID_VARIABLE | u8(i) << 3)
                putInt(w, transmute(u32)source.value, 4)
            }
        } else {
            put(w, MEMBER_HYBRID_LOOKUP | u8(i) << 3)
            if !writeNode(noise, w, source.node, references, reference_count) { return false }
        }
    }
    w.end_stack += 1
    if w.end_stack >= 32 { flushEnds(w) }
    references[id] = i32(reference_count^)
    reference_count^ += 1
    return !w.failed
}

@(private="file")
BASE64: string = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// Base64 with the runs of 'A' packed as '@' and a count, as the reference writes it
@(private="file")
encodeBase64 :: proc(data: []u8, out: []u8) -> (text: string, ok: bool) {
    length: int
    consecutive: int
    overflow: bool
    append_char :: proc(c: u8, out: []u8, length: ^int, consecutive: ^int, overflow: ^bool) {
        add :: proc(c: u8, out: []u8, length: ^int, overflow: ^bool) {
            if length^ >= len(out) { overflow^ = true; return }
            out[length^] = c
            length^ += 1
        }
        if c == 'A' {
            before: int = consecutive^
            consecutive^ += 1
            if before <= 1 {
                add('A', out, length, overflow)
            } else if consecutive^ >= len(BASE64) + 2 {
                // the longest run: the marker replaces the last two characters written
                out[length^ - 2] = '@'
                out[length^ - 1] = BASE64[consecutive^ - 3]
                consecutive^ = 0
            }
        } else {
            if consecutive^ >= 3 {
                out[length^ - 2] = '@'
                out[length^ - 1] = BASE64[consecutive^ - 3]
            }
            if c != 0 { add(c, out, length, overflow) }
            consecutive^ = 0
        }
    }
    i: int
    for ; i + 2 < len(data); i += 3 {
        append_char(BASE64[(data[i] >> 2) & 0x3F], out, &length, &consecutive, &overflow)
        append_char(BASE64[((data[i] & 0x3) << 4) | ((data[i + 1] & 0xF0) >> 4)], out, &length, &consecutive, &overflow)
        append_char(BASE64[((data[i + 1] & 0xF) << 2) | ((data[i + 2] & 0xC0) >> 6)], out, &length, &consecutive, &overflow)
        append_char(BASE64[data[i + 2] & 0x3F], out, &length, &consecutive, &overflow)
    }
    if i < len(data) {
        append_char(BASE64[(data[i] >> 2) & 0x3F], out, &length, &consecutive, &overflow)
        if i == len(data) - 1 {
            append_char(BASE64[(data[i] & 0x3) << 4], out, &length, &consecutive, &overflow)
            append_char('=', out, &length, &consecutive, &overflow)
        } else {
            append_char(BASE64[((data[i] & 0x3) << 4) | ((data[i + 1] & 0xF0) >> 4)], out, &length, &consecutive, &overflow)
            append_char(BASE64[(data[i + 1] & 0xF) << 2], out, &length, &consecutive, &overflow)
        }
        append_char('=', out, &length, &consecutive, &overflow)
    } else {
        // trailing As
        append_char(0, out, &length, &consecutive, &overflow)
    }
    if overflow { return "", false }
    return string(out[:length]), true
}

// The encoded string of the tree below `root`, written into `text`. `bytes` is the scratch for the byte stream and `references` has one entry per node of the tree. ok is false when a source that has to be
// a node is not connected, or a buffer is too small.
NoiseToEncoded :: proc(noise: ^Noise, root: i32, bytes: []u8, references: []i32, text: []u8) -> (encoded: string, ok: bool) {
    assert(len(references) >= noise.count)
    for i in 0 ..< noise.count { references[i] = -1 }
    w: Writer = {bytes = bytes}
    reference_count: int
    if !writeNode(noise, &w, root, references, &reference_count) { return "", false }
    flushEnds(&w)
    if w.failed { return "", false }
    return encodeBase64(bytes[:w.length], text)
}

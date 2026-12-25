package splats

// The `.ply` of the original 3D Gaussian Splatting trainer (binary little endian, one `vertex` element): position x y z, colour as the
// band 0 spherical harmonic f_dc_0..2 (or red green blue bytes), opacity as a logit, scale_0..2 as logs, rot_0..3 as a quaternion
// (w, x, y, z). The higher bands f_rest_* are skipped. Nothing allocates: the caller gives `out`.
//
// Limits: binary little endian only (no ascii, no big endian), the vertex element must come first, at most PLY_PROPERTIES properties.

import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

PLY_PROPERTIES :: 96
PLY_REST_MAX :: 45 // degree 3: 15 coefficients for each of 3 channels
SH_C0 :: 0.28209479177387814 // band 0 of the spherical harmonics: colour = 0.5 + SH_C0 * f_dc

PlyType :: enum u8 {
    Invalid,
    Int8,
    Uint8,
    Int16,
    Uint16,
    Int32,
    Uint32,
    Float32,
    Float64,
}

PlyProperty :: struct {
    type:   PlyType,
    offset: int, // inside a vertex record
}

PlyLayout :: struct {
    count:  int,
    stride: int,
    start:  int, // byte offset of the first record
    x, y, z:       PlyProperty,
    scale:         [3]PlyProperty,
    rotation:      [4]PlyProperty,
    opacity:       PlyProperty,
    dc:            [3]PlyProperty, // f_dc_0..2
    rgb:           [3]PlyProperty, // red green blue
    rest:          [PLY_REST_MAX]PlyProperty, // f_rest_0..: the higher bands of the spherical harmonics, channel after channel
    rest_count:    int,
}

@(private = "file")
plyTypeOf :: proc(name: string) -> (type: PlyType, size: int) {
    switch name {
    case "char", "int8":     return .Int8, 1
    case "uchar", "uint8":   return .Uint8, 1
    case "short", "int16":   return .Int16, 2
    case "ushort", "uint16": return .Uint16, 2
    case "int", "int32":     return .Int32, 4
    case "uint", "uint32":   return .Uint32, 4
    case "float", "float32": return .Float32, 4
    case "double", "float64": return .Float64, 8
    }
    return .Invalid, 0
}

@(private = "file")
plyNextLine :: proc(bytes: []u8, at: ^int) -> (line: string, ok: bool) {
    begin: int = at^
    for i in begin ..< len(bytes) {
        if bytes[i] == '\n' {
            end: int = i
            if end > begin && bytes[end - 1] == '\r' { end -= 1 }
            at^ = i + 1
            return string(bytes[begin:end]), true
        }
    }
    return "", false
}

@(private = "file")
plySplit :: proc(line: string, words: []string) -> int {
    n: int = 0
    i: int = 0
    for i < len(line) && n < len(words) {
        for i < len(line) && line[i] == ' ' { i += 1 }
        begin: int = i
        for i < len(line) && line[i] != ' ' { i += 1 }
        if i > begin {
            words[n] = line[begin:i]
            n += 1
        }
    }
    return n
}

// Reads the header: the layout of the vertex records and where they start.
PlyHeader :: proc(bytes: []u8) -> (layout: PlyLayout, ok: bool) {
    at: int = 0
    line: string
    got: bool
    line, got = plyNextLine(bytes, &at)
    if !got || line != "ply" { return }
    words: [8]string
    in_vertex: bool = false
    seen_vertex: bool = false
    little: bool = false
    found: [3 + 3 + 4 + 1 + 3]bool // x y z, scale, rotation, opacity, dc
    for {
        line, got = plyNextLine(bytes, &at)
        if !got { return }
        n: int = plySplit(line, words[:])
        if n == 0 { continue }
        switch words[0] {
        case "format":
            little = n >= 2 && words[1] == "binary_little_endian"
        case "element":
            in_vertex = n >= 3 && words[1] == "vertex"
            if in_vertex {
                if seen_vertex { return }
                seen_vertex = true
                value, parsed := strconv.parse_int(words[2])
                if !parsed || value < 0 { return }
                layout.count = value
            } else if !seen_vertex {
                return // an element before the vertices would have to be skipped: not supported
            }
        case "property":
            if !in_vertex { continue }
            if n < 3 || words[1] == "list" { return }
            type, size := plyTypeOf(words[1])
            if type == .Invalid { return }
            property: PlyProperty = {type, layout.stride}
            layout.stride += size
            switch words[2] {
            case "x":       layout.x = property; found[0] = true
            case "y":       layout.y = property; found[1] = true
            case "z":       layout.z = property; found[2] = true
            case "scale_0": layout.scale[0] = property; found[3] = true
            case "scale_1": layout.scale[1] = property; found[4] = true
            case "scale_2": layout.scale[2] = property; found[5] = true
            case "rot_0":   layout.rotation[0] = property; found[6] = true
            case "rot_1":   layout.rotation[1] = property; found[7] = true
            case "rot_2":   layout.rotation[2] = property; found[8] = true
            case "rot_3":   layout.rotation[3] = property; found[9] = true
            case "opacity": layout.opacity = property; found[10] = true
            case "f_dc_0":  layout.dc[0] = property; found[11] = true
            case "f_dc_1":  layout.dc[1] = property; found[12] = true
            case "f_dc_2":  layout.dc[2] = property; found[13] = true
            case "red":     layout.rgb[0] = property
            case "green":   layout.rgb[1] = property
            case "blue":    layout.rgb[2] = property
            case:
                if strings.has_prefix(words[2], "f_rest_") {
                    index, parsed := strconv.parse_int(words[2][len("f_rest_"):])
                    if !parsed || index < 0 || index >= PLY_REST_MAX { return }
                    layout.rest[index] = property
                    layout.rest_count = max(layout.rest_count, index + 1)
                }
            }
        case "end_header":
            for i in 0 ..< 10 {
                if !found[i] { return }
            }
            if !little || !seen_vertex || layout.stride == 0 { return }
            layout.start = at
            if len(bytes) - at < layout.count * layout.stride { return }
            return layout, true
        }
    }
}

@(private = "file")
plyRead :: proc(record: []u8, p: PlyProperty) -> f32 {
    b: []u8 = record[p.offset:]
    switch p.type {
    case .Int8:    return f32(i8(b[0]))
    case .Uint8:   return f32(b[0])
    case .Int16:   v: i16; mem.copy(&v, raw_data(b), 2); return f32(v)
    case .Uint16:  v: u16; mem.copy(&v, raw_data(b), 2); return f32(v)
    case .Int32:   v: i32; mem.copy(&v, raw_data(b), 4); return f32(v)
    case .Uint32:  v: u32; mem.copy(&v, raw_data(b), 4); return f32(v)
    case .Float32: v: f32; mem.copy(&v, raw_data(b), 4); return v
    case .Float64: v: f64; mem.copy(&v, raw_data(b), 8); return f32(v)
    case .Invalid: return 0
    }
    return 0
}

// Number of splats in the file (0 when the header is not one this reader takes).
PlyCount :: proc(bytes: []u8) -> int {
    layout, ok := PlyHeader(bytes)
    return layout.count if ok else 0
}

// Reads the vertices of a trainer `.ply` into `out` (stops at the end of `out`) and returns how many were read. Opacity is
// sigmoid(logit), scale is exp(log scale), colour 0.5 + SH_C0 * f_dc (clamped); a file with red green blue bytes and no f_dc keeps them.
PlyDecode :: proc(bytes: []u8, out: []Splat) -> (n: int, ok: bool) {
    layout: PlyLayout
    layout, ok = PlyHeader(bytes)
    if !ok { return }
    has_dc: bool = layout.dc[0].type != .Invalid
    has_rgb: bool = layout.rgb[0].type != .Invalid
    n = min(layout.count, len(out))
    for i in 0 ..< n {
        record: []u8 = bytes[layout.start + i * layout.stride:][:layout.stride]
        position: [3]f32 = {plyRead(record, layout.x), plyRead(record, layout.y), plyRead(record, layout.z)}
        scale: [3]f32
        for k in 0 ..< 3 { scale[k] = math.exp(plyRead(record, layout.scale[k])) }
        rotation: [4]f32
        for k in 0 ..< 4 { rotation[k] = plyRead(record, layout.rotation[k]) }
        rgb: [3]f32 = {1, 1, 1}
        if has_dc {
            for k in 0 ..< 3 { rgb[k] = 0.5 + SH_C0 * plyRead(record, layout.dc[k]) }
        } else if has_rgb {
            for k in 0 ..< 3 { rgb[k] = plyRead(record, layout.rgb[k]) / 255 }
        }
        alpha: f32 = 1.0 / (1.0 + math.exp(-plyRead(record, layout.opacity)))
        color: [4]u8
        for k in 0 ..< 3 { color[k] = u8(math.clamp(rgb[k], 0, 1) * 255 + 0.5) }
        color[3] = u8(math.clamp(alpha, 0, 1) * 255 + 0.5)
        out[i] = SplatMake(position[:], scale[:], color, rotation)
        out[i].id = u32(i)
    }
    return n, true
}

// The degree of the spherical harmonics a file holds: 0 (none), 1, 2 or 3, from the number of f_rest properties (9, 24, 45).
// A count that is no degree gives 0.
PlyShDegree :: proc(bytes: []u8) -> int {
    layout, ok := PlyHeader(bytes)
    if !ok { return 0 }
    switch layout.rest_count {
    case 9:  return 1
    case 24: return 2
    case 45: return 3
    }
    return 0
}

// Reads the f_rest values of every vertex as half floats into `sh`, `ShCount(degree)` numbers a splat, in file order (the `id` of a
// splat is its place). Returns the degree, or 0 when the file has none or `sh` is too short.
PlyDecodeSh :: proc(bytes: []u8, sh: []f16) -> (degree: int) {
    layout, ok := PlyHeader(bytes)
    if !ok { return 0 }
    degree = PlyShDegree(bytes)
    if degree == 0 { return 0 }
    per: int = ShPerSplat(degree)
    if len(sh) < layout.count * per { return 0 }
    for i in 0 ..< layout.count {
        record: []u8 = bytes[layout.start + i * layout.stride:][:layout.stride]
        for k in 0 ..< per {
            sh[i * per + k] = f16(plyRead(record, layout.rest[k]))
        }
    }
    return degree
}

// The base colour coefficients (f_dc, or a file with red green blue bytes turned into them) of every vertex, as they are: a value beyond what colours
// 0 to 1 give is kept, which `Splat.color` (a clamped byte) cannot do. `out` has one entry a vertex, indexed like `Splat.id`; returns how many were read.
PlyDecodeDc :: proc(bytes: []u8, out: [][3]f32) -> (n: int) {
    layout, ok := PlyHeader(bytes)
    if !ok { return 0 }
    has_dc: bool = layout.dc[0].type != .Invalid
    has_rgb: bool = layout.rgb[0].type != .Invalid
    n = min(layout.count, len(out))
    for i in 0 ..< n {
        record: []u8 = bytes[layout.start + i * layout.stride:][:layout.stride]
        for k in 0 ..< 3 {
            switch {
            case has_dc:
                out[i][k] = plyRead(record, layout.dc[k])
            case has_rgb:
                out[i][k] = (plyRead(record, layout.rgb[k]) / 255 - 0.5) / SH_C0
            case:
                out[i][k] = 0.5 / SH_C0
            }
        }
    }
    return
}

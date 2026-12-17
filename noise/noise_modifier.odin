package noise

import "core:simd"

genDomainScale :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    scale: F32v = F32v(node.vars[0].f)
    return lookup(noise, node, 0, seed, {p[0] * scale, p[1] * scale, p[2] * scale, p[3] * scale}, dims)
}

// The offsets are hybrids 0 to 3, each asked at the original position
genDomainOffset :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    moved: Pos = p
    for i in 0 ..< dims { moved[i] = p[i] + hybrid(noise, node, i, seed, p, dims) }
    return lookup(noise, node, 0, seed, moved, dims)
}

genDomainRotate :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    d: ^[12]f32 = &node.derived
    switch dims {
    case 2:
        if d[11] == 0 {
            // a turn in the plane
            return lookup(noise, node, 0, seed, {nmad(p[1], F32v(d[10]), p[0] * F32v(d[9])), mad(p[0], F32v(d[10]), p[1] * F32v(d[9])), {}, {}}, 2)
        }
        return genDomainRotate3(noise, node, seed, {p[0], p[1], {}, {}})
    case 3: return genDomainRotate3(noise, node, seed, p)
    }
    // no rotation for 4 axes
    return lookup(noise, node, 0, seed, p, 4)
}

@(private="file")
genDomainRotate3 :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos) -> F32v {
    d: ^[12]f32 = &node.derived
    x, y, z: F32v = p[0], p[1], p[2]
    return lookup(noise, node, 0, seed, {
        mad(x, F32v(d[0]), mad(y, F32v(d[1]), z * F32v(d[2]))),
        mad(x, F32v(d[3]), mad(y, F32v(d[4]), z * F32v(d[5]))),
        mad(x, F32v(d[6]), mad(y, F32v(d[7]), z * F32v(d[8]))),
        {},
    }, 3)
}

genDomainAxisScale :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    scaled: Pos = p
    for i in 0 ..< dims { scaled[i] = p[i] * F32v(node.vars[i].f) }
    return lookup(noise, node, 0, seed, scaled, dims)
}

genRemap :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    source: F32v = lookup(noise, node, 0, seed, p, dims)
    from_min: F32v = hybrid(noise, node, 0, seed, p, dims)
    from_max: F32v = hybrid(noise, node, 1, seed, p, dims)
    to_min: F32v = hybrid(noise, node, 2, seed, p, dims)
    to_max: F32v = hybrid(noise, node, 3, seed, p, dims)
    result: F32v = to_min + ((source - from_min) / (from_max - from_min) * (to_max - to_min))
    if node.vars[0].i == 1 {
        result = simd.max(result, to_min)
        result = simd.min(result, to_max)
    }
    return result
}

// The float holds the four bytes of a grey colour with full alpha
genConvertRGBA8 :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    low, high: f32 = node.vars[0].f, node.vars[1].f
    source: F32v = lookup(noise, node, 0, seed, p, dims)
    source = simd.min(source, F32v(high))
    source = simd.max(source, F32v(low))
    source -= F32v(low)
    source *= F32v(255 / (high - low))
    byte_value: I32v = nearestToInt(source)
    output: I32v = I32v(i32(transmute(i32)u32(255 << 24)))
    output |= byte_value
    output |= simd.shl(byte_value, U32v(8))
    output |= simd.shl(byte_value, U32v(16))
    return transmute(F32v)output
}

genTerrace :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    source: F32v = lookup(noise, node, 0, seed, p, dims) * F32v(node.vars[0].f)
    rounded: F32v = simd.nearest(source)
    if node.hybrids[0].node != NONE {
        // smoothness from a generator, per lane
        smoothness: F32v = hybrid(noise, node, 0, seed, p, dims)
        non_zero := simd.lanes_ne(smoothness, F32v(0))
        if simd.reduce_any(non_zero) {
            diff: F32v = rounded - source
            negative := simd.lanes_lt(diff, F32v(0))
            diff = F32v(0.5) - simd.abs(diff)
            diff *= F32v(1) + F32v(1) / smoothness
            diff = simd.min(diff, F32v(0.5))
            diff = simd.select(negative, F32v(0.5) - diff, diff - F32v(0.5))
            rounded = simd.select(non_zero, rounded + diff, rounded)
        }
    } else if node.hybrids[0].value != 0 {
        diff: F32v = rounded - source
        negative := simd.lanes_lt(diff, F32v(0))
        diff = F32v(0.5) - simd.abs(diff)
        diff *= F32v(node.derived[1])
        diff = simd.min(diff, F32v(0.5))
        diff = simd.select(negative, F32v(0.5) - diff, diff - F32v(0.5))
        rounded += diff
    }
    return rounded * F32v(node.derived[0])
}

genPingPong :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    strength: F32v = hybrid(noise, node, 0, seed, p, dims)
    t: F32v = lookup(noise, node, 0, seed, p, dims) * strength
    t -= simd.floor(t * F32v(0.5)) * F32v(2)
    return simd.select(simd.lanes_lt(t, F32v(1)), t, F32v(2) - t)
}

genAddDimension :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    if dims == 4 { return lookup(noise, node, 0, seed, p, 4) }
    added: Pos = p
    added[dims] = hybrid(noise, node, 0, seed, p, dims)
    return lookup(noise, node, 0, seed, added, dims + 1)
}

genRemoveDimension :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    if dims == 2 { return lookup(noise, node, 0, seed, p, 2) }
    removed: int = int(node.vars[0].i)
    if removed >= dims { return lookup(noise, node, 0, seed, p, dims) }
    q: Pos
    n: int
    for i in 0 ..< dims {
        if i == removed { continue }
        q[n] = p[i]
        n += 1
    }
    return lookup(noise, node, 0, seed, q, dims - 1)
}

// The sign of the source is put on the root of its absolute value
genSignedSquareRoot :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    value: F32v = lookup(noise, node, 0, seed, p, dims)
    sign: I32v = transmute(I32v)value & I32v(transmute(i32)u32(0x80000000))
    return transmute(F32v)(transmute(I32v)simd.sqrt(simd.abs(value)) | sign)
}

@(private="file")
rotatePlane :: proc(kind: PlaneRotationType, x, y, z: F32v) -> (F32v, F32v, F32v) {
    new_x, new_y, new_z: F32v = x, y, z
    switch kind {
    case .IMPROVE_XY:
        xy: F32v = x + y
        s2: F32v = xy * F32v(-0.211324865405187)
        new_z = z * F32v(0.577350269189626)
        new_x = x + s2 - new_z
        new_y = y + s2 - new_z
        new_z = new_z + xy * F32v(0.577350269189626)
    case .IMPROVE_XZ:
        xz: F32v = x + z
        s2: F32v = xz * F32v(-0.211324865405187)
        new_y = y * F32v(0.577350269189626)
        new_x = x + s2 - new_y
        new_z = z + s2 - new_y
        new_y = new_y + xz * F32v(0.577350269189626)
    }
    return new_x, new_y, new_z
}

genDomainRotatePlane :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    switch dims {
    case 2:
        x, y, z := rotatePlane(.IMPROVE_XY, p[0], p[1], {})
        return lookup(noise, node, 0, seed, {x, y, z, {}}, 3)
    case 3:
        x, y, z := rotatePlane(PlaneRotationType(node.vars[0].i), p[0], p[1], p[2])
        return lookup(noise, node, 0, seed, {x, y, z, {}}, 3)
    }
    x, y, z := rotatePlane(PlaneRotationType(node.vars[0].i), p[0], p[1], p[2])
    return lookup(noise, node, 0, seed, {x, y, z, p[3]}, 4)
}

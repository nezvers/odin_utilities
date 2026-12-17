package noise

import "core:simd"

genWhite :: proc(node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed + I32v(node.vars[0].i)
    mixed: [4]I32v
    for i in 0 ..< dims {
        bits: I32v = transmute(I32v)p[i]
        mixed[i] = (bits ~ simd.shr(bits, U32v(16))) * I32v(PRIMES[i])
    }
    value: F32v
    switch dims {
    case 2: value = valueCoord(seeded, [2]I32v{mixed[0], mixed[1]})
    case 3: value = valueCoord(seeded, [3]I32v{mixed[0], mixed[1], mixed[2]})
    case: value = valueCoord(seeded, [4]I32v{mixed[0], mixed[1], mixed[2], mixed[3]})
    }
    return scaleOutput(node, value, -VALUE_BOUNDS, VALUE_BOUNDS)
}

genCheckerboard :: proc(node: ^Node, p: Pos, dims: int) -> F32v {
    q: Pos = scaled(node, p)
    value: I32v = nearestToInt(q[0])
    for i in 1 ..< dims { value = value ~ nearestToInt(q[i]) }
    return scaleOutput(node, transmute(F32v)simd.shl(value & I32v(1), U32v(30)), 0, 2)
}

genSineWave :: proc(node: ^Node, p: Pos, dims: int) -> F32v {
    q: Pos = scaled(node, p)
    value: F32v = sinv(q[0])
    for i in 1 ..< dims { value = value * sinv(q[i]) }
    return scaleOutput(node, value, -1, 1)
}

// Per axis: (position + offset) * multiplier, summed. Multipliers are variables 0 to 3, offsets hybrids 0 to 3.
genGradient :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    r: F32v
    for i in 0 ..< dims { r = mad(p[i] + hybrid(noise, node, i, seed, p, dims), F32v(node.vars[i].f), r) }
    return r
}

calcDistance :: proc(function: DistanceFunction, minkowski_p: F32v, offsets: [4]F32v, dims: int) -> F32v {
    switch function {
    case .EUCLIDEAN:
        sum: F32v = offsets[0] * offsets[0]
        for i in 1 ..< dims { sum = mad(offsets[i], offsets[i], sum) }
        return simd.sqrt(sum)
    case .EUCLIDEAN_SQUARED:
        sum: F32v = offsets[0] * offsets[0]
        for i in 1 ..< dims { sum = mad(offsets[i], offsets[i], sum) }
        return sum
    case .MANHATTAN:
        sum: F32v = simd.abs(offsets[0])
        for i in 1 ..< dims { sum += simd.abs(offsets[i]) }
        return sum
    case .HYBRID:
        both: F32v = mad(offsets[0], offsets[0], simd.abs(offsets[0]))
        for i in 1 ..< dims { both += mad(offsets[i], offsets[i], simd.abs(offsets[i])) }
        return both
    case .MAX_AXIS:
        largest: F32v = simd.abs(offsets[0])
        for i in 1 ..< dims { largest = simd.max(simd.abs(offsets[i]), largest) }
        return largest
    case .MINKOWSKI:
        sum: F32v = powv(simd.abs(offsets[0]), minkowski_p)
        for i in 1 ..< dims { sum += powv(simd.abs(offsets[i]), minkowski_p) }
        return powv(sum, F32v(1) / minkowski_p)
    }
    return {}
}

// The Minkowski exponent is asked once at the input position (only the Minkowski distance uses it)
minkowskiP :: #force_inline proc(noise: ^Noise, node: ^Node, hybrid_index: int, function: DistanceFunction, seed: I32v, p: Pos, dims: int) -> F32v {
    if function != .MINKOWSKI { return {} }
    return hybrid(noise, node, hybrid_index, seed, p, dims)
}

genDistanceToPoint :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    function: DistanceFunction = DistanceFunction(node.vars[0].i)
    mp: F32v = minkowskiP(noise, node, 4, function, seed, p, dims)
    offsets: [4]F32v
    for i in 0 ..< dims { offsets[i] = p[i] - hybrid(noise, node, i, seed, p, dims) }
    return calcDistance(function, mp, offsets, dims)
}

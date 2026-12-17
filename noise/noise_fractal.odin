package noise

import "core:simd"

// Octaves of a source: each one at `lacunarity` times the positions and the next seed, its contribution scaled by an amplitude that shrinks by the gain (and, weighted, by the octave before)

genFractalFBm :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed
    q: Pos = p
    gain: F32v = hybrid(noise, node, 0, seeded, p, dims)
    weighted: F32v = hybrid(noise, node, 1, seeded, p, dims)
    lacunarity: F32v = F32v(node.vars[1].f)
    amp: F32v = 1
    value: F32v = lookup(noise, node, 0, seeded, q, dims)
    sum: F32v = value * amp
    for _ in 1 ..< node.vars[0].i {
        seeded += I32v(1)
        amp *= lerp(F32v(1), (value + F32v(1)) * F32v(0.5), weighted)
        amp *= gain
        for i in 0 ..< dims { q[i] *= lacunarity }
        value = lookup(noise, node, 0, seeded, q, dims)
        sum += value * amp
    }
    return sum
}

genFractalRidged :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed
    q: Pos = p
    gain: F32v = hybrid(noise, node, 0, seeded, p, dims)
    weighted: F32v = hybrid(noise, node, 1, seeded, p, dims)
    lacunarity: F32v = F32v(node.vars[1].f)
    amp: F32v = 1
    value: F32v = simd.abs(lookup(noise, node, 0, seeded, q, dims))
    sum: F32v = (value * F32v(-2) + F32v(1)) * amp
    for _ in 1 ..< node.vars[0].i {
        seeded += I32v(1)
        amp *= lerp(F32v(1), F32v(1) - value, weighted)
        amp *= gain
        for i in 0 ..< dims { q[i] *= lacunarity }
        value = simd.abs(lookup(noise, node, 0, seeded, q, dims))
        sum += (value * F32v(-2) + F32v(1)) * amp
    }
    return sum
}

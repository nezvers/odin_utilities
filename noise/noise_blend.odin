package noise

import "core:simd"

FLT_MIN :: f32(1.17549435e-38)

genMinSmooth :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    a: F32v = lookup(noise, node, 0, seed, p, dims)
    b: F32v = hybrid(noise, node, 0, seed, p, dims)
    smoothness: F32v = simd.max(F32v(FLT_MIN), simd.abs(hybrid(noise, node, 1, seed, p, dims)))
    h: F32v = simd.max(smoothness - simd.abs(a - b), F32v(0))
    h *= F32v(1) / smoothness
    return nmad(F32v(1.0 / 6.0), h * h * h * smoothness, simd.min(a, b))
}

genMaxSmooth :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    a: F32v = -lookup(noise, node, 0, seed, p, dims)
    b: F32v = -hybrid(noise, node, 0, seed, p, dims)
    smoothness: F32v = simd.max(F32v(FLT_MIN), simd.abs(hybrid(noise, node, 1, seed, p, dims)))
    h: F32v = simd.max(smoothness - simd.abs(a - b), F32v(0))
    h *= F32v(1) / smoothness
    return -nmad(F32v(1.0 / 6.0), h * h * h * smoothness, simd.min(a, b))
}

genPowInt :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    value: F32v = lookup(noise, node, 0, seed, p, dims)
    power: F32v = value * value
    for _ in 2 ..< node.vars[0].i { power *= value }
    return power
}

genFade :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    fade: F32v = hybrid(noise, node, 0, seed, p, dims)
    fade_min: F32v = hybrid(noise, node, 1, seed, p, dims)
    fade_max: F32v = hybrid(noise, node, 2, seed, p, dims)
    range: F32v = fade_max - fade_min
    fade = (fade - fade_min) / range
    fade = simd.max(F32v(0), simd.min(F32v(1), fade))
    switch Interpolation(node.vars[0].i) {
    case .LINEAR:
    case .HERMITE: fade = interpHermite(fade)
    case .QUINTIC: fade = interpQuintic(fade)
    }
    // a range of 0 divides by zero: the middle
    fade = simd.select(simd.lanes_eq(range, F32v(0)), F32v(0.5), fade)
    return lerp(lookup(noise, node, 0, seed, p, dims), lookup(noise, node, 1, seed, p, dims), fade)
}

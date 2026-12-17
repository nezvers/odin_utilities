package noise

import "core:simd"

// Evaluates the node `id` of the tree at the positions `p` (`dims` axes of them used) for the seeds `seed`, one value per lane. Everything of a tree passes through here, so the values of
// the nodes below stay in registers.
gen :: proc(noise: ^Noise, id: i32, seed: I32v, p: Pos, dims: int) -> F32v {
    node: ^Node = &noise.nodes[id]
    switch node.kind {
    case .Constant: return F32v(node.vars[0].f)
    case .White: return genWhite(node, seed, p, dims)
    case .Checkerboard: return genCheckerboard(node, p, dims)
    case .SineWave: return genSineWave(node, p, dims)
    case .Gradient: return genGradient(noise, node, seed, p, dims)
    case .DistanceToPoint: return genDistanceToPoint(noise, node, seed, p, dims)
    case .Simplex: return genSimplex(node, seed, p, dims)
    case .SuperSimplex: return genSuperSimplex(node, seed, p, dims)
    case .Perlin: return genPerlin(node, seed, p, dims)
    case .Value: return genValue(node, seed, p, dims)
    case .CellularValue: return genCellularValue(noise, node, seed, p, dims)
    case .CellularDistance: return genCellularDistance(noise, node, seed, p, dims)
    case .CellularLookup: return genCellularLookup(noise, node, seed, p, dims)
    case .FractalFBm: return genFractalFBm(noise, node, seed, p, dims)
    case .PingPong: return genPingPong(noise, node, seed, p, dims)
    case .FractalRidged: return genFractalRidged(noise, node, seed, p, dims)
    case .DomainWarpSimplex, .DomainWarpSuperSimplex, .DomainWarpGradient: return genDomainWarp(noise, node, seed, p, dims)
    case .DomainWarpFractalProgressive: return genDomainWarpFractalProgressive(noise, node, seed, p, dims)
    case .DomainWarpFractalIndependent: return genDomainWarpFractalIndependent(noise, node, seed, p, dims)
    case .Add: return lookup(noise, node, 0, seed, p, dims) + hybrid(noise, node, 0, seed, p, dims)
    case .Subtract: return hybrid(noise, node, 0, seed, p, dims) - hybrid(noise, node, 1, seed, p, dims)
    case .Multiply: return lookup(noise, node, 0, seed, p, dims) * hybrid(noise, node, 0, seed, p, dims)
    case .Divide: return hybrid(noise, node, 0, seed, p, dims) / hybrid(noise, node, 1, seed, p, dims)
    case .Abs: return simd.abs(lookup(noise, node, 0, seed, p, dims))
    case .Min: return simd.min(lookup(noise, node, 0, seed, p, dims), hybrid(noise, node, 0, seed, p, dims))
    case .Max: return simd.max(lookup(noise, node, 0, seed, p, dims), hybrid(noise, node, 0, seed, p, dims))
    case .MinSmooth: return genMinSmooth(noise, node, seed, p, dims)
    case .MaxSmooth: return genMaxSmooth(noise, node, seed, p, dims)
    case .SignedSquareRoot: return genSignedSquareRoot(noise, node, seed, p, dims)
    case .PowFloat: return powv(simd.abs(hybrid(noise, node, 0, seed, p, dims)), hybrid(noise, node, 1, seed, p, dims))
    case .PowInt: return genPowInt(noise, node, seed, p, dims)
    case .DomainScale: return genDomainScale(noise, node, seed, p, dims)
    case .DomainOffset: return genDomainOffset(noise, node, seed, p, dims)
    case .DomainRotate: return genDomainRotate(noise, node, seed, p, dims)
    case .DomainAxisScale: return genDomainAxisScale(noise, node, seed, p, dims)
    case .SeedOffset: return lookup(noise, node, 0, seed + I32v(node.vars[0].i), p, dims)
    case .ConvertRGBA8: return genConvertRGBA8(noise, node, seed, p, dims)
    case .GeneratorCache: return lookup(noise, node, 0, seed, p, dims)    // the reference only remembers the last answer to save work; the answer is the source's
    case .Fade: return genFade(noise, node, seed, p, dims)
    case .Remap: return genRemap(noise, node, seed, p, dims)
    case .Terrace: return genTerrace(noise, node, seed, p, dims)
    case .AddDimension: return genAddDimension(noise, node, seed, p, dims)
    case .RemoveDimension: return genRemoveDimension(noise, node, seed, p, dims)
    case .Modulus: return modulus(hybrid(noise, node, 0, seed, p, dims), hybrid(noise, node, 1, seed, p, dims))
    case .DomainRotatePlane: return genDomainRotatePlane(noise, node, seed, p, dims)
    }
    return {}
}

// A source that has to be a node (0 when it is not connected)
lookup :: #force_inline proc(noise: ^Noise, node: ^Node, index: int, seed: I32v, p: Pos, dims: int) -> F32v {
    source: i32 = node.lookups[index]
    if source == NONE { return {} }
    return gen(noise, source, seed, p, dims)
}

// A source that is a node or a constant
hybrid :: #force_inline proc(noise: ^Noise, node: ^Node, index: int, seed: I32v, p: Pos, dims: int) -> F32v {
    source: Hybrid = node.hybrids[index]
    if source.node == NONE { return F32v(source.value) }
    return gen(noise, source.node, seed, p, dims)
}

// a - trunc(a / b) * b
modulus :: #force_inline proc "contextless" (a, b: F32v) -> F32v {
    return a - simd.trunc(a / b) * b
}

// The scale of a generator with a feature scale: the positions are multiplied by its frequency
scaled :: #force_inline proc "contextless" (node: ^Node, p: Pos) -> Pos {
    frequency: F32v = F32v(node.derived[0])
    return {p[0] * frequency, p[1] * frequency, p[2] * frequency, p[3] * frequency}
}

// The output of a node with an output range: its native range [native_min, native_max] mapped onto [min, max]
scaleOutput :: #force_inline proc "contextless" (node: ^Node, value: F32v, native_min, native_max: f32) -> F32v {
    return mad(F32v(1 / (native_max - native_min)) * F32v(node.derived[2]), value - F32v(native_min), F32v(node.derived[1]))
}

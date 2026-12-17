package noise

import "core:simd"

// Value noise and Perlin noise on a grid of any number of axes (the reference writes the corners out by hand; these loops give the same values, the lerps run x first, then y, z, w)

CORNERS_MAX :: 16

// The grid cell of the positions: the primed integer corners (x0 and x1 of each axis), the fractions and their smoothed fractions
@(private="file")
Cell :: struct($N: int) {
    c0, c1: [N]I32v,
    f0:     [N]F32v,
    s:      [N]F32v,
}

@(private="file")
cellOf :: #force_inline proc "contextless" ($N: int, p: Pos, smooth: proc "contextless" (t: F32v) -> F32v) -> Cell(N) {
    cell: Cell(N)
    #unroll for i in 0 ..< N {
        floored: F32v = simd.floor(p[i])
        cell.c0[i] = cast(I32v)floored * I32v(PRIMES[i])
        cell.c1[i] = cell.c0[i] + I32v(PRIMES[i])
        cell.f0[i] = p[i] - floored
        cell.s[i] = smooth(cell.f0[i])
    }
    return cell
}

// The corner `k` of the cell (bit i set: the far side on axis i): its primed corner coordinates
@(private="file")
cornerOf :: #force_inline proc "contextless" (cell: Cell($N), k: int) -> (primed: [N]I32v) {
    #unroll for i in 0 ..< N { primed[i] = cell.c1[i] if k & (1 << uint(i)) != 0 else cell.c0[i] }
    return
}

// Lerp the 2^N corner values down to one: axis 0 first
@(private="file")
reduceCorners :: #force_inline proc "contextless" ($N: int, corners: ^[CORNERS_MAX]F32v, s: [N]F32v) -> F32v {
    count: int = 1 << uint(N)
    #unroll for axis in 0 ..< N {
        count /= 2
        for j in 0 ..< count { corners[j] = lerp(corners[2 * j], corners[2 * j + 1], s[axis]) }
    }
    return corners[0]
}

@(private="file")
valueN :: #force_inline proc "contextless" ($N: int, node: ^Node, seed: I32v, p: Pos) -> F32v {
    cell: Cell(N) = cellOf(N, scaled(node, p), interpHermite)
    corners: [CORNERS_MAX]F32v
    for k in 0 ..< 1 << uint(N) { corners[k] = valueCoord(seed, cornerOf(cell, k)) }
    return scaleOutput(node, reduceCorners(N, &corners, cell.s), -VALUE_BOUNDS, VALUE_BOUNDS)
}

genValue :: proc(node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed + I32v(node.vars[1].i)
    switch dims {
    case 2: return valueN(2, node, seeded, p)
    case 3: return valueN(3, node, seeded, p)
    }
    return valueN(4, node, seeded, p)
}

@(private="file")
perlinN :: #force_inline proc "contextless" ($N: int, node: ^Node, seed: I32v, p: Pos, bounding: f32) -> F32v {
    cell: Cell(N) = cellOf(N, scaled(node, p), interpQuintic)
    corners: [CORNERS_MAX]F32v
    for k in 0 ..< 1 << uint(N) {
        // the fractions of the corner: f0 on the near side, f0 - 1 on the far side
        f: [N]F32v
        #unroll for i in 0 ..< N { f[i] = cell.f0[i] - F32v(1) if k & (1 << uint(i)) != 0 else cell.f0[i] }
        hash: I32v = hashPrimes(seed, cornerOf(cell, k))
        when N == 2 {
            corners[k] = gradientDotPerlin2(hash, f[0], f[1])
        } else when N == 3 {
            corners[k] = gradientDotCommon3(hash, f[0], f[1], f[2])
        } else {
            corners[k] = gradientDotPerlin4(hash, f[0], f[1], f[2], f[3])
        }
    }
    return scaleOutput(node, reduceCorners(N, &corners, cell.s), -bounding, bounding)
}

genPerlin :: proc(node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed + I32v(node.vars[1].i)
    switch dims {
    case 2: return perlinN(2, node, seeded, p, 1.726796627044677734375)
    case 3: return perlinN(3, node, seeded, p, 1.0363423824310302734375)
    }
    return perlinN(4, node, seeded, p, 1.33858621120452880859375)
}

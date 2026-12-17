package noise

import "core:math"
import "core:simd"

// Cellular noise: the 3^N cells around the position each hold one jittered point; the three kinds differ in what they keep of the nearest points.

CELLS_MAX :: 4  // how many nearest distances the reference keeps

@(private="file")
CellMode :: enum {VALUE, DISTANCE, LOOKUP}

@(private="file")
cellJitter :: proc "contextless" ($N: int) -> f32 {
    when N == 2 { return 0.437016 } else when N == 3 { return 0.396144 } else { return 0.366025 }
}

// The reference measures cells with the squared distance and takes the root only for the distances it returns
@(private="file")
cellDistanceFunction :: #force_inline proc "contextless" (function: DistanceFunction) -> DistanceFunction {
    return .EUCLIDEAN_SQUARED if function == .EUCLIDEAN else function
}

@(private="file")
cellularN :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, $N: int, $MODE: CellMode) -> F32v {
    seeded: I32v = seed + I32v(node.vars[1].i)
    function_var: int = 2 if MODE == .LOOKUP else 4
    function: DistanceFunction = DistanceFunction(node.vars[function_var].i)
    jitter: F32v = F32v(cellJitter(N)) * hybrid(noise, node, 1, seed, p, N)
    mp: F32v = minkowskiP(noise, node, 0, function, seed, p, N)
    measure: DistanceFunction = cellDistanceFunction(function)

    size_active: bool = node.hybrids[2].node != NONE || node.hybrids[2].value != 0
    size_jitter: F32v
    when N == 2 {
        SIZE_STEP :: f32(-1) / f32(0x3ff)
    } else when N == 3 {
        SIZE_STEP :: f32(-1) / f32(0xffff)
    } else {
        SIZE_STEP :: f32(-1) / f32(0xfffff)
    }
    if size_active { size_jitter = hybrid(noise, node, 2, seed, p, N) * F32v(SIZE_STEP) }

    // Where the bits of the hash go: one jitter per axis, the last axis takes the top bits
    when N == 2 {
        shifts: [N]uint = {0, 21}
        MASK :: i32(0x7ff)
    } else when N == 3 {
        shifts: [N]uint = {0, 11, 22}
        MASK :: i32(0x3ff)
    } else {
        shifts: [N]uint = {0, 8, 16, 24}
        MASK :: i32(0xff)
    }
    HALF :: f32(MASK) / 2

    q: Pos = scaled(node, p)
    base_f: [N]F32v
    base_primed: [N]I32v
    #unroll for a in 0 ..< N {
        c: I32v = nearestToInt(q[a]) + I32v(-1)
        base_f[a] = cast(F32v)c
        // Value noise folds the position into the running offset, the other two subtract it per cell
        when MODE == .VALUE { base_f[a] -= q[a] }
        base_primed[a] = c * I32v(PRIMES[a])
    }

    value_hash: [CELLS_MAX]I32v
    distance: [CELLS_MAX]F32v
    for i in 0 ..< CELLS_MAX { distance[i] = F32v(math.INF_F32) }
    nearest: F32v = F32v(max(f32))
    cell: Pos
    value_index: int = clamp(int(node.vars[5].i), 0, CELLS_MAX - 1) if MODE == .VALUE else 0

    _, _, _, _ = value_hash, nearest, cell, value_index

    cells: int = 9 if N == 2 else (27 if N == 3 else 81)
    for k in 0 ..< cells {
        f: [N]F32v
        primed: [N]I32v
        rest: int = k
        // the first axis is the outermost loop of the reference, so ties are resolved in the same order
        #unroll for a in 0 ..< N {
            stride: int = 1
            for _ in a + 1 ..< N { stride *= 3 }
            digit: int = (rest / stride) % 3
            f[a] = base_f[a]
            for _ in 0 ..< digit { f[a] += F32v(1) }
            primed[a] = base_primed[a] + I32v(digit) * I32v(PRIMES[a])
        }
        hash: I32v = hashPrimesHB(seeded, primed)

        d: [N]F32v
        #unroll for a in 0 ..< N {
            d[a] = cast(F32v)(simd.shr(hash, U32v(shifts[a])) & I32v(MASK)) - F32v(HALF)
        }
        sum: F32v = d[N - 1] * d[N - 1]
        #unroll for a_back in 0 ..< N - 1 {
            a: int = N - 2 - a_back
            sum = mad(d[a], d[a], sum)
        }
        inv_mag: F32v = jitter * (F32v(1) / simd.sqrt(sum))

        offsets: [4]F32v
        cell_local: Pos
        _ = cell_local
        #unroll for a in 0 ..< N {
            when MODE == .VALUE {
                offsets[a] = mad(d[a], inv_mag, f[a])
            } else when MODE == .DISTANCE {
                offsets[a] = mad(d[a], inv_mag, f[a] - q[a])
            } else {
                local: F32v = mad(d[a], inv_mag, f[a])
                cell_local[a] = local
                offsets[a] = local - q[a]
            }
        }

        new_distance: F32v = calcDistance(measure, mp, offsets, N)
        if size_active {
            jitter_bits: I32v
            when N == 2 {
                jitter_bits = simd.shr(hash, U32v(11)) & I32v(0x3ff)
            } else when N == 3 {
                jitter_bits = hash & I32v(0xffff)
            } else {
                jitter_bits = hash & I32v(0xfffff)
            }
            new_distance *= nmad(size_jitter, cast(F32v)jitter_bits, F32v(1))
        }

        when MODE == .VALUE {
            new_hash: I32v = hash
            for i in 0 ..< CELLS_MAX {
                closer := simd.lanes_lt(new_distance, distance[i])
                local_distance: F32v = distance[i]
                local_hash: I32v = value_hash[i]
                distance[i] = simd.select(closer, new_distance, distance[i])
                value_hash[i] = simd.select(closer, new_hash, value_hash[i])
                if i >= value_index { break }
                new_distance = simd.select(closer, local_distance, new_distance)
                new_hash = simd.select(closer, local_hash, new_hash)
            }
        } else when MODE == .DISTANCE {
            for i := CELLS_MAX - 1; i > 0; i -= 1 {
                distance[i] = simd.max(simd.min(distance[i], new_distance), distance[i - 1])
            }
            distance[0] = simd.min(distance[0], new_distance)
        } else {
            closer := simd.lanes_lt(new_distance, nearest)
            nearest = simd.min(new_distance, nearest)
            #unroll for a in 0 ..< N { cell[a] = simd.select(closer, cell_local[a], cell[a]) }
        }
    }

    when MODE == .VALUE {
        return scaleOutput(node, cast(F32v)value_hash[value_index], -VALUE_BOUNDS, VALUE_BOUNDS)
    } else when MODE == .DISTANCE {
        return cellReturn(node, &distance, 1 + cellJitter(N), function)
    } else {
        feature: F32v = F32v(node.vars[0].f)
        at: Pos
        #unroll for a in 0 ..< N { at[a] = cell[a] * feature }
        return lookup(noise, node, 0, seed + I32v(1), at, N)
    }
}

@(private="file")
cellReturn :: proc(node: ^Node, distance: ^[CELLS_MAX]F32v, reach: f32, function: DistanceFunction) -> F32v {
    index0: int = clamp(int(node.vars[5].i), 0, CELLS_MAX - 1)
    index1: int = clamp(int(node.vars[6].i), 0, CELLS_MAX - 1)
    if function == .EUCLIDEAN {
        distance[index0] = simd.sqrt(distance[index0])
        // A second root of the same entry would be wrong
        if index1 != index0 { distance[index1] = simd.sqrt(distance[index1]) }
    }
    max_distance: f32 = reach * reach
    d0: F32v = distance[index0]
    d1: F32v = distance[index1]
    switch CellularReturnType(node.vars[7].i) {
    case .INDEX0: return scaleOutput(node, d0, 0, max_distance)
    case .INDEX0_ADD1: return scaleOutput(node, d0 + d1, 0, max_distance * 2)
    case .INDEX0_SUB1: return scaleOutput(node, simd.abs(d0 - d1), 0, max_distance)
    case .INDEX0_MUL1: return scaleOutput(node, d0 * d1, 0, max_distance * max_distance)
    case .INDEX0_DIV1: return scaleOutput(node, d0 * (F32v(1) / d1), 0, max_distance)
    }
    return scaleOutput(node, d0, 0, max_distance)
}

genCellularValue :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    switch dims {
    case 2: return cellularN(noise, node, seed, p, 2, .VALUE)
    case 3: return cellularN(noise, node, seed, p, 3, .VALUE)
    }
    return cellularN(noise, node, seed, p, 4, .VALUE)
}

genCellularDistance :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    switch dims {
    case 2: return cellularN(noise, node, seed, p, 2, .DISTANCE)
    case 3: return cellularN(noise, node, seed, p, 3, .DISTANCE)
    }
    return cellularN(noise, node, seed, p, 4, .DISTANCE)
}

genCellularLookup :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    switch dims {
    case 2: return cellularN(noise, node, seed, p, 2, .LOOKUP)
    case 3: return cellularN(noise, node, seed, p, 3, .LOOKUP)
    }
    return cellularN(noise, node, seed, p, 4, .LOOKUP)
}

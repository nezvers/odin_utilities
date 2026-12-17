package noise

import "base:intrinsics"
import "core:simd"

// Domain warps: the position is moved by a vector noise, the source is read at the moved position (the node's value is the source's, the warp itself has none). The three warps
// share one `warpStep` that moves the positions and returns the squared length of the offset vector, which the fractal warps use to weight their octaves.

@(private = "file") WARP_R3 :: 1.7320508075688772935274463415059
@(private = "file") WARP_R5 :: 2.2360679774997896964091736687313
@(private = "file") WARP_SKEW2 :: 1.0 / (WARP_R3 + 1.0)
@(private = "file") WARP_UNSKEW2 :: -1.0 / (WARP_R3 + 3.0)
@(private = "file") WARP_SKEW4 :: 1.0 / (WARP_R5 + 1.0)
@(private = "file") WARP_UNSKEW4: f64 : -1.0 / (WARP_R5 + 5.0)
@(private = "file") WARP_ROOT2 :: 1.4142135623730951

// The sign of a float flipped when `flip` is set
@(private = "file")
warpFlip :: #force_inline proc "contextless" (v: f32, flip: bool) -> f32 {
    return -v if flip else v
}

@(private = "file")
warpFma :: #force_inline proc "contextless" (a, b, c: f32) -> f32 {
    // WebAssembly has no fused operation: it becomes a call to `fmaf`, which a page does not provide
    when ODIN_ARCH == .wasm32 || ODIN_ARCH == .wasm64p32 { return a * b + c } else { return intrinsics.fused_mul_add(a, b, c) }
}

// A logical shift right
@(private = "file")
warpShrZ :: #force_inline proc "contextless" (v: I32v, bits: u32) -> I32v {
    return transmute(I32v)simd.shr(transmute(U32v)v, U32v(bits))
}

// ---- The vector products: a hash picks a gradient (and an outer vector) and the contribution of a vertex is added to the value. The reference reads them from permute tables per
// instruction set; the choice per lane is the same, so it is done per lane here.

@(private = "file")
warpOuter2 :: proc "contextless" (v: ^[2]f32, hash: i32, f: [2]f32, mult: f32) {
    shifted: u32 = u32(hash) >> 1
    ig: i32 = i32(shifted * 3)
    io: i32 = i32((shifted * 0xAAAAAAAB) & 0xC0000003)
    use_y: bool = (ig & (1 << 29)) != 0
    u: f32 = f[1] if use_y else f[0]
    w: f32 = f[0] if use_y else f[1]
    a: f32 = u * (2 if ig < 0 else ROOT3)
    b: f32 = warpFlip(w, (ig & (1 << 30)) != 0)
    sum: f32 = a + b if ig >= 0 else a
    m: f32 = mult * warpFlip(sum, ((ig & (1 << 28)) != 0) != ((io & 1) != 0))
    a2: f32 = m * (2 if io < 0 else ROOT3)
    b2: f32 = warpFlip(m if io >= 0 else 0, (io & (1 << 30)) != 0)
    if (io & 2) != 0 {
        v[0] += b2
        v[1] += a2
    } else {
        v[0] += a2
        v[1] += b2
    }
}

@(private = "file")
warpOrtho2 :: proc "contextless" (v: ^[2]f32, hash: i32, f: [2]f32, mult: f32) {
    index: i32 = i32((u32(hash) >> 1) * 3)
    of_three: u32 = u32(index) >> 30
    masked: f32 = SKEW2 if index >= 0 else 0
    gx: f32 = warpFlip(masked + 1 if of_three != 0 else masked, (index & (1 << 28)) != 0)
    gy: f32 = warpFlip(masked + 1 if of_three != 1 else masked, (index & (1 << 29)) != 0)
    v[0] = warpFma(mult, warpFma(f[1], gy, f[0] * gx), v[0])
    m: f32 = warpFlip(mult, (hash & 1) != 0)
    v[1] = warpFma(m, warpFma(f[1], gx, -(f[0] * gy)), v[1])
}

@(private = "file")
warpOuter3 :: proc "contextless" (v: ^[3]f32, hash: i32, f: [3]f32, mult: f32) {
    shifted: u32 = u32(hash) >> 1
    ig: i32 = i32((shifted * 3) >> 28)
    io: i32 = i32((shifted * 0xAAAAAAAB) & 0xC0000003)
    io |= io >> 28
    u: f32 = f[1] if ig >= 8 else f[0]
    w: f32 = f[2] if ig >= 4 else f[1]
    m: f32 = mult * (warpFlip(u, (ig & 1) != 0) + warpFlip(w, ((ig >> 1) & 1) != 0))
    io &= 0xF
    signed0: f32 = warpFlip(m, (io & 1) != 0)
    signed1: f32 = warpFlip(m, ((io >> 1) & 1) != 0)
    not_yz: bool = io < 8
    not_xy: bool = io >= 4
    if not_yz { v[0] += signed0 }
    if not_xy { v[2] += signed1 }
    if !(not_yz && not_xy) { v[1] += signed0 if not_xy else signed1 }
}

// The components of the 4D gradient of an index (its upper five bits): a pair or a single axis, +-1 on the axes picked and a filler elsewhere
@(private = "file")
warpComponents4 :: proc "contextless" (index: i32) -> (g: [4]f32) {
    ia: i32 = index & (3 << 27)
    ib: i32 = (index >> 2) & (7 << 27)
    ib ~= ia
    extra: bool = ib >= (4 << 27)
    equal: bool = ia == ib
    if equal { ia = -1 }
    neutral: f32 = 0
    if equal || extra { neutral = -SKEW4 if extra else SKEW4 }
    for i in 0 ..< 4 {
        g[i] = neutral
        if ia == i32(i) << 27 { g[i] -= 1 }
        if ib == i32(i) << 27 { g[i] += 1 }
    }
    return
}

@(private = "file")
warpOuter4 :: proc "contextless" (v: ^[4]f32, hash: i32, f: [4]f32, mult: f32) {
    shifted: u32 = u32(hash) >> 2
    ig: i32 = i32(shifted * 5)
    o: u32 = (shifted * 0xCCCCCCCD) & 0xE0000003
    io: i32 = i32(o * (3 | (1 << 27)))
    gg: [4]f32 = warpComponents4(ig)
    go: [4]f32 = warpComponents4(io)
    m: f32 = mult * warpFma(gg[3], f[3], warpFma(gg[2], f[2], warpFma(gg[1], f[1], gg[0] * f[0])))
    for i in 0 ..< 4 { v[i] = warpFma(m, go[i], v[i]) }
}

@(private = "file")
warpOrtho3 :: proc "contextless" (v: ^[3]f32, hash: i32, f: [3]f32, mult: f32) {
    CA :: f32(2.224744871391589)
    CB :: f32(-0.224744871391589)
    CC :: f32(-1.0)
    CDE :: f32(1.0)
    CF :: f32(2.0)
    shifted: u32 = u32(hash) >> 1
    fb: u32 = shifted * 0xAAAAAAAB
    perm2_high: bool = (fb & (1 << 2)) != 0
    perm3: u32 = (shifted * 3) >> 30
    sign0: bool = (fb & 1) != 0
    sign1: bool = (fb & 2) != 0
    not_yz: bool = (fb & (1 << 31)) != 0
    not_xy: bool = (fb & (1 << 30)) != 0
    not_any: bool = not_yz || not_xy

    // the three gradients of a facet: a, b (swapped components of each other) and c
    gradient :: proc "contextless" (f: [3]f32, c0, c1, c2, c3: f32, sign0, sign1, not_yz, not_xy, not_any: bool) -> f32 {
        // c0 and c2 are the pair that is flipped by sign0, c1 and c3 the pair flipped by sign1
        gx: f32 = c2 if not_yz else warpFlip(c0, sign0)
        gy: f32 = (warpFlip(c1, sign1) if not_xy else warpFlip(c0, sign0)) if not_any else c2
        gz: f32 = c2 if not_xy else warpFlip(c1, sign1)
        _ = c3
        return warpFma(gz, f[2], warpFma(f[1], gy, f[0] * gx))
    }
    va: f32 = gradient(f, CA, CB, CC, 0, sign0, sign1, not_yz, not_xy, not_any)
    vb: f32 = gradient(f, CB, CA, CC, 0, sign0, sign1, not_yz, not_xy, not_any)
    vc: f32 = gradient(f, CDE, CDE, CF, 0, sign0, sign1, not_yz, not_xy, not_any)
    vab: f32 = vb if perm2_high else va
    vba: f32 = va if perm2_high else vb
    m: f32 = warpFlip(mult, (hash & 1) != 0)
    v[0] = warpFma(m, vc if perm3 == 0 else vab, v[0])
    v[1] = warpFma(m, vc if perm3 == 1 else (vba if perm3 == 2 else vab), v[1])
    v[2] = warpFma(m, vc if perm3 == 2 else vba, v[2])
}

@(private = "file")
warpOrtho4 :: proc "contextless" (v: ^[4]f32, hash: i32, f: [4]f32, mult: f32) {
    NEG_AB :: f32(-0.375999676691291)   // indexed negative of a pair, components A and B
    FILL_AB :: f32(0.222726847849776)
    POS_D :: f32(-SKEW4)
    UN_D :: f32(SKEW4)
    D_SINGLE_AB :: f32(-0.124000323308709)
    D_SINGLE_D :: f32(0.190983005625053)
    D_EXTRA :: f32(SKEW4)
    D_AB_TO_C :: f32(0.437016024448821)
    D_DIAGONAL :: f32(-ROOT2)

    shifted: u32 = u32(hash) >> 2
    basis: i32 = i32(shifted * 5)
    perm3: i32 = i32(shifted * 0xD5555556) >> 29
    perm8: i32 = basis >> 24

    pos: i32 = basis & (3 << 27)
    neg: i32 = ((basis >> 2) & (3 << 27)) ~ pos
    extra_case: bool = basis < 0
    single_case: bool = pos == neg
    if single_case && !extra_case { pos = -1 }

    single_ab: f32 = D_SINGLE_AB + D_EXTRA if extra_case else D_SINGLE_AB
    idx_neg_ab: f32 = NEG_AB + single_ab if single_case else NEG_AB
    fill_ab: f32 = FILL_AB + single_ab if single_case else FILL_AB
    idx_neg_c: f32 = idx_neg_ab if single_case else idx_neg_ab + D_AB_TO_C
    fill_c: f32 = fill_ab if single_case else fill_ab + D_AB_TO_C
    single_d: f32 = D_SINGLE_D + D_EXTRA if extra_case else D_SINGLE_D
    idx_pos_d: f32 = POS_D + single_d if single_case else POS_D
    un_d: f32 = UN_D + single_d if single_case else UN_D

    ga, gb, gc, gd: [4]f32
    counter: i32 = -1
    for k in 0 ..< 4 {
        indexed_positive: bool = pos == i32(k) << 27
        indexed: bool = indexed_positive || neg == i32(k) << 27
        idx_ab: f32 = idx_neg_ab + 1 if indexed_positive else idx_neg_ab
        idx_c: f32 = idx_neg_c + 1 if indexed_positive else idx_neg_c
        idx_d: f32 = idx_pos_d if indexed_positive else idx_pos_d - 1
        un_a, un_b, un_c: f32
        switch k {
        case 0:
            un_a, un_b, un_c = fill_ab + D_DIAGONAL, fill_ab, fill_c
        case 1:
            un_a = fill_ab + D_DIAGONAL if counter == -2 else fill_ab
            un_b = fill_ab + D_DIAGONAL if counter == -1 else fill_ab
            un_c = fill_c
        case 2:
            un_a = fill_ab + D_DIAGONAL if counter == -3 else fill_ab
            un_b = fill_ab + D_DIAGONAL if counter == -2 else fill_ab
            un_c = fill_c + D_DIAGONAL if counter == -1 else fill_c
        case 3:
            un_a = fill_ab
            un_b = fill_ab + D_DIAGONAL if counter == -3 else fill_ab
            un_c = fill_c + D_DIAGONAL if counter == -2 else fill_c
        }
        ga[k] = idx_ab if indexed else un_a
        gb[k] = idx_ab if indexed else un_b
        gc[k] = idx_c if indexed else un_c
        gd[k] = idx_d if indexed else un_d
        if indexed { counter -= 1 }
    }
    va: f32 = ga[0] * f[0]
    vb: f32 = gb[0] * f[0]
    vc: f32 = gc[0] * f[0]
    vd: f32 = gd[0] * f[0]
    for k in 1 ..< 4 {
        va = warpFma(ga[k], f[k], va)
        vb = warpFma(gb[k], f[k], vb)
        vc = warpFma(gc[k], f[k], vc)
        vd = warpFma(gd[k], f[k], vd)
    }

    pick :: proc "contextless" (index: i32, a, b, c, d: f32) -> f32 {
        if (index & 1) != 0 { return d if (index & 2) != 0 else b }
        return c if (index & 2) != 0 else a
    }
    ix: i32 = perm8 >> 1
    iy: i32 = (ix + 1) + perm3
    iz0: i32 = perm8 & 1
    iz: i32 = (ix + 1) + (iz0 + 1 if iz0 >= perm3 else iz0)
    sum: i32 = ix + iy + iz
    m: f32 = warpFlip(mult, (hash & 1) != 0)
    v[0] = warpFma(m, pick(ix, va, vb, vc, vd), v[0])
    v[1] = warpFma(m, pick(iy, va, vb, vc, vd), v[1])
    v[2] = warpFma(m, pick(iz, va, vb, vc, vd), v[2])
    v[3] = warpFma(m, pick(sum, vc, vb, va, vd), v[3])
}

// The contribution of a vertex to the vector value, one lane after the other
@(private = "file")
warpContribution :: proc "contextless" ($N: int, outer: bool, hash: I32v, f: [N]F32v, mult: F32v, value: ^[N]F32v) {
    hashes: [LANES]i32 = simd.to_array(hash)
    mults: [LANES]f32 = simd.to_array(mult)
    fs: [N][LANES]f32
    vs: [N][LANES]f32
    #unroll for i in 0 ..< N {
        fs[i] = simd.to_array(f[i])
        vs[i] = simd.to_array(value[i])
    }
    for l in 0 ..< LANES {
        fl: [N]f32
        vl: [N]f32
        #unroll for i in 0 ..< N {
            fl[i] = fs[i][l]
            vl[i] = vs[i][l]
        }
        when N == 2 {
            if outer { warpOuter2(&vl, hashes[l], fl, mults[l]) } else { warpOrtho2(&vl, hashes[l], fl, mults[l]) }
        } else when N == 3 {
            if outer { warpOuter3(&vl, hashes[l], fl, mults[l]) } else { warpOrtho3(&vl, hashes[l], fl, mults[l]) }
        } else {
            if outer { warpOuter4(&vl, hashes[l], fl, mults[l]) } else { warpOrtho4(&vl, hashes[l], fl, mults[l]) }
        }
        #unroll for i in 0 ..< N { vs[i][l] = vl[i] }
    }
    #unroll for i in 0 ..< N { value[i] = simd.from_array(vs[i]) }
}

// The falloff of a vertex as the reference uses it: raised to the fourth power
@(private = "file")
warpPow4 :: #force_inline proc "contextless" (f: F32v) -> F32v {
    squared: F32v = f * f
    return squared * squared
}

// The squared length of the offset: the sum of the squares, summed from the last axis in
@(private = "file")
warpLengthSquared :: #force_inline proc "contextless" (v: [$N]F32v) -> F32v {
    sum: F32v = v[N - 1] * v[N - 1]
    #unroll for i in 1 ..< N { sum = mad(v[N - 1 - i], v[N - 1 - i], sum) }
    return sum
}

// Scale the vector value by the bounding and the axis scale, add it to the output positions
@(private = "file")
warpFinish :: #force_inline proc "contextless" (value: [$N]F32v, bounding: f32, axis: [N]f32, amp: F32v, out: ^[N]F32v) -> F32v {
    scaled: [N]F32v
    #unroll for i in 0 ..< N {
        scaled[i] = value[i] * F32v(bounding * axis[i])
        out[i] = mad(scaled[i], amp, out[i])
    }
    return warpLengthSquared(scaled)
}

// ---- Gradient: a hash per grid corner holds the offset on each axis in its bits, blended by the corner weights

@(private = "file")
warpGradient :: proc "contextless" ($N: int, seed: I32v, amp: F32v, p: [N]F32v, axis: [N]f32, out: ^[N]F32v) -> F32v {
    c0, c1: [N]I32v
    s0, s1: [N]F32v
    #unroll for i in 0 ..< N {
        floored: F32v = simd.floor(p[i])
        c0[i] = cast(I32v)floored * I32v(PRIMES[i])
        c1[i] = c0[i] + I32v(PRIMES[i])
        s1[i] = interpHermite(p[i] - floored)
        s0[i] = F32v(1) - s1[i]
    }
    normalise: F32v
    when N == 2 { normalise = F32v(1.0 / f32(0xffff / 2.0)) } else when N == 3 { normalise = F32v(1.0 / f32(0x3ff / 2.0)) } else { normalise = F32v(1.0 / f32(0xff / 2.0)) }
    warp: [N]F32v
    for k in 0 ..< 1 << uint(N) {
        primed: [N]I32v
        contrib: F32v
        #unroll for i in 0 ..< N {
            far: bool = (k & (1 << uint(i))) != 0
            primed[i] = c1[i] if far else c0[i]
            weight: F32v = s1[i] if far else s0[i]
            contrib = weight if i == 0 else contrib * weight
        }
        hash: I32v = hashPrimesHB(seed, primed)
        bits: [N]I32v
        when N == 2 {
            bits[0] = hash & I32v(0xffff)
            bits[1] = warpShrZ(hash, 16)
        } else when N == 3 {
            bits[0] = hash & I32v(0x3ff)
            bits[1] = simd.shr(hash, U32v(11)) & I32v(0x3ff)
            bits[2] = warpShrZ(hash, 22)
        } else {
            bits[0] = hash & I32v(0xff)
            bits[1] = simd.shr(hash, U32v(8)) & I32v(0xff)
            bits[2] = simd.shr(hash, U32v(16)) & I32v(0xff)
            bits[3] = warpShrZ(hash, 24)
        }
        #unroll for i in 0 ..< N {
            offset: F32v = cast(F32v)bits[i]
            warp[i] = contrib * offset if k == 0 else mad(contrib, offset, warp[i])
        }
    }
    #unroll for i in 0 ..< N {
        warp[i] = mad(warp[i], normalise, F32v(-1))
        out[i] = mad(warp[i], amp * F32v(axis[i]), out[i])
    }
    sum: F32v = warp[0] * warp[0]
    #unroll for i in 1 ..< N { sum = mad(warp[i], warp[i], sum) }
    // the reference sums the squares starting from the last axis
    ordered: F32v = warp[N - 1] * warp[N - 1]
    #unroll for i in 1 ..< N { ordered = mad(warp[N - 1 - i], warp[N - 1 - i], ordered) }
    _ = sum
    return ordered
}

// ---- Simplex: the contributions of the vertices of the simplex the skewed position is in

@(private = "file")
warpSimplex2 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [2]F32v, axis: [2]f32, out: ^[2]F32v) -> F32v {
    skew_delta: F32v = F32v(f32(WARP_SKEW2)) * (p[0] + p[1])
    xs: F32v = p[0] + skew_delta
    ys: F32v = p[1] + skew_delta
    xb: F32v = simd.floor(xs)
    yb: F32v = simd.floor(ys)
    dxs: F32v = xs - xb
    dys: F32v = ys - yb
    xp: I32v = cast(I32v)xb * I32v(PRIME_X)
    yp: I32v = cast(I32v)yb * I32v(PRIME_Y)
    x_ge_y := simd.lanes_ge(dxs, dys)

    unskew_delta: F32v = F32v(f32(WARP_UNSKEW2)) * (dxs + dys)
    dx0: F32v = dxs + unskew_delta
    dy0: F32v = dys + unskew_delta
    dx1: F32v = simd.select(x_ge_y, dx0, dx0 + F32v(1)) - F32v(f32(WARP_UNSKEW2 + 1))
    dy1: F32v = simd.select(x_ge_y, dy0 + F32v(1), dy0) - F32v(f32(WARP_UNSKEW2 + 1))
    dx2: F32v = dx0 - F32v(f32(WARP_UNSKEW2 * 2 + 1))
    dy2: F32v = dy0 - F32v(f32(WARP_UNSKEW2 * 2 + 1))

    falloff0: F32v = nmad(dx0, dx0, nmad(dy0, dy0, F32v(0.5)))
    falloff1: F32v = nmad(dx1, dx1, nmad(dy1, dy1, F32v(0.5)))
    falloff2: F32v = falloff0 + mad(unskew_delta, F32v(f32(-4.0 * (WARP_R3 + 2.0) / (WARP_R3 + 3.0))), F32v(f32(-2.0 / 3.0)))
    falloff0 = warpPow4(simd.max(falloff0, F32v(0)))
    falloff1 = warpPow4(simd.max(falloff1, F32v(0)))
    falloff2 = warpPow4(simd.max(falloff2, F32v(0)))

    value: [2]F32v
    warpContribution(2, outer, hashPrimes(seed, [2]I32v{xp, yp}), [2]F32v{dx0, dy0}, falloff0, &value)
    warpContribution(2, outer, hashPrimes(seed, [2]I32v{simd.select(x_ge_y, xp + I32v(PRIME_X), xp), simd.select(x_ge_y, yp, yp + I32v(PRIME_Y))}), [2]F32v{dx1, dy1}, falloff1, &value)
    warpContribution(2, outer, hashPrimes(seed, [2]I32v{xp + I32v(PRIME_X), yp + I32v(PRIME_Y)}), [2]F32v{dx2, dy2}, falloff2, &value)

    bounding: f32 = f32(49.918426513671875 / 2.0) if outer else 70.1480577066486
    return warpFinish(value, bounding, axis, amp, out)
}

@(private = "file")
warpSimplex3 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [3]F32v, axis: [3]f32, out: ^[3]F32v) -> F32v {
    REFLECT :: -1.0 / 2.0
    skew_delta: F32v = F32v(f32(1.0 / 3.0)) * (p[0] + p[1] + p[2])
    xs: F32v = p[0] + skew_delta
    ys: F32v = p[1] + skew_delta
    zs: F32v = p[2] + skew_delta
    xb: F32v = simd.floor(xs)
    yb: F32v = simd.floor(ys)
    zb: F32v = simd.floor(zs)
    dxs: F32v = xs - xb
    dys: F32v = ys - yb
    dzs: F32v = zs - zb
    xp: I32v = cast(I32v)xb * I32v(PRIME_X)
    yp: I32v = cast(I32v)yb * I32v(PRIME_Y)
    zp: I32v = cast(I32v)zb * I32v(PRIME_Z)

    x_ge_y := simd.lanes_ge(dxs, dys)
    y_ge_z := simd.lanes_ge(dys, dzs)
    x_ge_z := simd.lanes_ge(dxs, dzs)

    unskew_delta: F32v = F32v(f32(REFLECT)) * (dxs + dys + dzs)
    dx0: F32v = dxs + unskew_delta
    dy0: F32v = dys + unskew_delta
    dz0: F32v = dzs + unskew_delta

    // the masks of the second and third vertex, `n` ones are the inverted
    mask_x1 := x_ge_y & x_ge_z
    mask_y1 := y_ge_z & ~x_ge_y
    mask_z1 := x_ge_z | y_ge_z
    nmask_x2 := x_ge_y | x_ge_z
    nmask_y2 := x_ge_y & ~y_ge_z
    nmask_z2 := x_ge_z & y_ge_z

    dx3: F32v = dx0 - F32v(f32(REFLECT * 3 + 1))
    dy3: F32v = dy0 - F32v(f32(REFLECT * 3 + 1))
    dz3: F32v = dz0 - F32v(f32(REFLECT * 3 + 1))
    dx1: F32v = simd.select(mask_x1, dx3 - F32v(1), dx3)
    dy1: F32v = simd.select(mask_y1, dy3 - F32v(1), dy3)
    dz1: F32v = simd.select(mask_z1, dz3, dz3 - F32v(1))
    dx2: F32v = simd.select(nmask_x2, dx0, dx0 + F32v(1))
    dy2: F32v = simd.select(nmask_y2, dy0 + F32v(1), dy0)
    dz2: F32v = simd.select(nmask_z2, dz0 + F32v(1), dz0)

    falloff0: F32v = nmad(dz0, dz0, nmad(dy0, dy0, nmad(dx0, dx0, F32v(0.6))))
    falloff1: F32v = nmad(dz1, dz1, nmad(dy1, dy1, nmad(dx1, dx1, F32v(0.6))))
    falloff2: F32v = nmad(dz2, dz2, nmad(dy2, dy2, nmad(dx2, dx2, F32v(0.6))))
    falloff3: F32v = falloff0 - (unskew_delta + F32v(0.75))
    falloff0 = warpPow4(simd.max(falloff0, F32v(0)))
    falloff1 = warpPow4(simd.max(falloff1, F32v(0)))
    falloff2 = warpPow4(simd.max(falloff2, F32v(0)))
    falloff3 = warpPow4(simd.max(falloff3, F32v(0)))

    px: I32v = I32v(PRIME_X)
    py: I32v = I32v(PRIME_Y)
    pz: I32v = I32v(PRIME_Z)
    value: [3]F32v
    warpContribution(3, outer, hashPrimes(seed, [3]I32v{xp, yp, zp}), [3]F32v{dx0, dy0, dz0}, falloff0, &value)
    warpContribution(3, outer, hashPrimes(seed, [3]I32v{simd.select(mask_x1, xp + px, xp), simd.select(mask_y1, yp + py, yp), simd.select(mask_z1, zp, zp + pz)}), [3]F32v{dx1, dy1, dz1}, falloff1, &value)
    warpContribution(3, outer, hashPrimes(seed, [3]I32v{simd.select(nmask_x2, xp + px, xp), simd.select(nmask_y2, yp, yp + py), simd.select(nmask_z2, zp, zp + pz)}), [3]F32v{dx2, dy2, dz2}, falloff2, &value)
    warpContribution(3, outer, hashPrimes(seed, [3]I32v{xp + px, yp + py, zp + pz}), [3]F32v{dx3, dy3, dz3}, falloff3, &value)

    if outer {
        // match the orientation of the gradients
        delta: F32v = F32v(-1) * (value[0] + value[1] + value[2])
        value[0] += delta
        value[1] += delta
        value[2] += delta
    }
    bounding: f32 = f32(32.69428253173828125 / 1.4142135623730951) if outer else 16.281631889139874
    return warpFinish(value, bounding, axis, amp, out)
}

@(private = "file")
warpSimplex4 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [4]F32v, axis: [4]f32, out: ^[4]F32v) -> F32v {
    skew_delta: F32v = F32v(f32(WARP_SKEW4)) * (p[0] + p[1] + p[2] + p[3])
    skewed: [4]F32v
    base: [4]F32v
    frac: [4]F32v
    primed: [4]I32v
    #unroll for i in 0 ..< 4 {
        skewed[i] = p[i] + skew_delta
        base[i] = simd.floor(skewed[i])
        frac[i] = skewed[i] - base[i]
        primed[i] = cast(I32v)base[i] * I32v(PRIMES[i])
    }
    unskew_delta: F32v = F32v(f32(WARP_UNSKEW4)) * (frac[0] + frac[1] + frac[2] + frac[3])
    d0: [4]F32v
    #unroll for i in 0 ..< 4 { d0[i] = frac[i] + unskew_delta }

    // the rank of each axis: how many of the others it beats
    rank: [4]I32v
    #unroll for i in 0 ..< 4 {
        for j in i + 1 ..< 4 {
            wins := simd.lanes_ge(d0[i], d0[j])
            rank[i] = simd.select(wins, rank[i] + I32v(1), rank[i])
            rank[j] = simd.select(wins, rank[j], rank[j] + I32v(1))
        }
    }
    masks: [3][4]I32v    // masks[k][i]: the vertex k + 1 steps up axis i; all ones where set
    #unroll for k in 0 ..< 3 {
        #unroll for i in 0 ..< 4 { masks[k][i] = simd.select(simd.lanes_gt(rank[i], I32v(2 - i32(k))), I32v(-1), I32v(0)) }
    }

    d: [5][4]F32v
    d[0] = d0
    #unroll for k in 0 ..< 3 {
        #unroll for i in 0 ..< 4 {
            stepped: F32v = simd.select(simd.lanes_ne(masks[k][i], I32v(0)), d0[i] - F32v(1), d0[i])
            d[k + 1][i] = stepped - F32v(f32(WARP_UNSKEW4 * f64(k + 1)))
        }
    }
    #unroll for i in 0 ..< 4 { d[4][i] = d0[i] - F32v(f32(WARP_UNSKEW4 * 4 + 1)) }

    falloff: [5]F32v
    #unroll for k in 0 ..< 4 {
        falloff[k] = nmad(d[k][3], d[k][3], nmad(d[k][2], d[k][2], nmad(d[k][1], d[k][1], nmad(d[k][0], d[k][0], F32v(0.6)))))
    }
    falloff[4] = falloff[0] + mad(unskew_delta, F32v(f32(-4.0 * (WARP_R5 + 3.0) / (WARP_R5 + 5.0))), F32v(f32(-4.0 / 5.0)))
    #unroll for k in 0 ..< 5 { falloff[k] = warpPow4(simd.max(falloff[k], F32v(0))) }

    value: [4]F32v
    warpContribution(4, outer, hashPrimes(seed, primed), d[0], falloff[0], &value)
    #unroll for k in 0 ..< 3 {
        stepped: [4]I32v
        #unroll for i in 0 ..< 4 { stepped[i] = simd.select(simd.lanes_ne(masks[k][i], I32v(0)), primed[i] + I32v(PRIMES[i]), primed[i]) }
        warpContribution(4, outer, hashPrimes(seed, stepped), d[k + 1], falloff[k + 1], &value)
    }
    far: [4]I32v
    #unroll for i in 0 ..< 4 { far[i] = primed[i] + I32v(PRIMES[i]) }
    warpContribution(4, outer, hashPrimes(seed, far), d[4], falloff[4], &value)

    bounding: f32 = f32(33.653125584827855 / 1.4142135623730951) if outer else 30.88161777516092
    return warpFinish(value, bounding, axis, amp, out)
}

// ---- SuperSimplex: more vertices, each with its own falloff

// The sign bits (the top bit) set where the mask is
@(private = "file")
warpSignBits :: #force_inline proc "contextless" (mask: $M) -> I32v {
    return simd.select(mask, I32v(min(i32)), I32v(0))
}

@(private = "file")
warpSuper2 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [2]F32v, axis: [2]f32, out: ^[2]F32v) -> F32v {
    RADIUS :: 2.0 / 3.0
    skew_delta: F32v = F32v(f32(WARP_SKEW2)) * (p[0] + p[1])
    xs: F32v = p[0] + skew_delta
    ys: F32v = p[1] + skew_delta
    xb: F32v = simd.floor(xs)
    yb: F32v = simd.floor(ys)
    dxs: F32v = xs - xb
    dys: F32v = ys - yb
    xp: I32v = cast(I32v)xb * I32v(PRIME_X)
    yp: I32v = cast(I32v)yb * I32v(PRIME_Y)
    px: I32v = I32v(PRIME_X)
    py: I32v = I32v(PRIME_Y)
    // twice a prime wraps around for the y one
    py_value: i32 = PRIME_Y
    py2: I32v = I32v(py_value + py_value)
    px2: I32v = I32v(PRIME_X * 2)

    forward_xy := simd.lanes_gt(dxs + dys, F32v(1))
    boundary: F32v = simd.select(forward_xy, F32v(-1), F32v(0))
    forward_x := simd.lanes_lt(mad(dxs, F32v(-2), dys), boundary)
    forward_y := simd.lanes_lt(mad(dys, F32v(-2), dxs), boundary)

    unskew_delta: F32v = F32v(f32(WARP_UNSKEW2)) * (dxs + dys)
    dx_base: F32v = dxs + unskew_delta
    dy_base: F32v = dys + unskew_delta

    value: [2]F32v
    falloff_base0: F32v = nmad(dx_base, dx_base, nmad(dy_base, dy_base, F32v(f32(RADIUS))))
    warpContribution(2, outer, hashPrimes(seed, [2]I32v{xp, yp}), [2]F32v{dx_base, dy_base}, warpPow4(falloff_base0), &value)

    {
        f: F32v = mad(unskew_delta, F32v(f32(-4.0 * (WARP_R3 + 2.0) / (WARP_R3 + 3.0))), falloff_base0 - F32v(f32(RADIUS)))
        c: F32v = F32v(f32(2 * WARP_UNSKEW2 + 1))
        warpContribution(2, outer, hashPrimes(seed, [2]I32v{xp + px, yp + py}), [2]F32v{dx_base - c, dy_base - c}, warpPow4(f), &value)
    }

    xy_delta: F32v = simd.select(forward_xy, F32v(f32(WARP_UNSKEW2 + 1)), F32v(f32(-WARP_UNSKEW2)))
    dx_base -= xy_delta
    dy_base -= xy_delta

    // vertex <1, 0> or <-1, 0> or <1, 2>
    {
        xh: I32v = simd.select(forward_x, xp + px2, xp)
        xh = simd.select(forward_xy, xh, xh - px)
        yh: I32v = simd.select(forward_xy, yp + py, yp)
        dx: F32v = dx_base - simd.select(forward_x, F32v(f32(1 + 2 * WARP_UNSKEW2)), F32v(-1))
        dy: F32v = simd.select(forward_x, dy_base - F32v(f32(2 * WARP_UNSKEW2)), dy_base)
        f: F32v = simd.max(nmad(dx, dx, nmad(dy, dy, F32v(f32(RADIUS)))), F32v(0))
        warpContribution(2, outer, hashPrimes(seed, [2]I32v{xh, yh}), [2]F32v{dx, dy}, warpPow4(f), &value)
    }
    // vertex <0, 1> or <0, -1> or <2, 1>
    {
        xh: I32v = simd.select(forward_xy, xp + px, xp)
        yh: I32v = simd.select(forward_y, yp + py2, yp)
        yh = simd.select(forward_xy, yh, yh - py)
        dx: F32v = simd.select(forward_y, dx_base - F32v(f32(2 * WARP_UNSKEW2)), dx_base)
        dy: F32v = dy_base - simd.select(forward_y, F32v(f32(1 + 2 * WARP_UNSKEW2)), F32v(-1))
        f: F32v = simd.max(nmad(dx, dx, nmad(dy, dy, F32v(f32(RADIUS)))), F32v(0))
        warpContribution(2, outer, hashPrimes(seed, [2]I32v{xh, yh}), [2]F32v{dx, dy}, warpPow4(f), &value)
    }

    bounding: f32 = f32(9.28993664146183 / 2.0) if outer else 12.814453124999995
    return warpFinish(value, bounding, axis, amp, out)
}

@(private = "file")
warpConsider :: #force_inline proc "contextless" (max_score: ^F32v, bits: ^I32v, score: F32v, set: i32) {
    bits^ = simd.select(simd.lanes_gt(score, max_score^), I32v(set), bits^)
    max_score^ = simd.max(max_score^, score)
}

@(private = "file")
warpSuper3 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [3]F32v, axis: [3]f32, out: ^[3]F32v) -> F32v {
    REFLECT :: -1.0 / 2.0
    TWICE :: -1.0 / 4.0
    DIST_A :: 3.0 / 4.0
    DIST_B :: 1.0
    skew_delta: F32v = F32v(f32(1.0 / 3.0)) * (p[0] + p[1] + p[2])
    skewed: [3]F32v
    base: [3]F32v
    frac: [3]F32v
    #unroll for i in 0 ..< 3 {
        skewed[i] = p[i] + skew_delta
        base[i] = simd.floor(skewed[i])
        frac[i] = skewed[i] - base[i]
    }

    // from the base of the cell, the vertex that is closest
    {
        twice_delta: F32v = F32v(f32(TWICE)) * (frac[0] + frac[1] + frac[2])
        nx: F32v = frac[0] + twice_delta
        ny: F32v = frac[1] + twice_delta
        nz: F32v = frac[2] + twice_delta
        nxyz: F32v = -twice_delta
        max_score: F32v = F32v(0.375)
        bits: I32v = simd.select(simd.lanes_gt(nxyz, max_score), I32v(-1), I32v(0))
        max_score = simd.max(max_score, nxyz)
        warpConsider(&max_score, &bits, nx, 0b001)
        warpConsider(&max_score, &bits, ny, 0b010)
        warpConsider(&max_score, &bits, nz, 0b100)
        max_score += F32v(0.125) - nxyz
        warpConsider(&max_score, &bits, -nz, 0b011)
        warpConsider(&max_score, &bits, -ny, 0b101)
        warpConsider(&max_score, &bits, -nx, 0b110)
        #unroll for i in 0 ..< 3 {
            move := simd.lanes_ne(bits & I32v(i32(1) << uint(i)), I32v(0))
            base[i] = simd.select(move, base[i] + F32v(1), base[i])
            frac[i] = simd.select(move, frac[i] - F32v(1), frac[i])
        }
    }
    primed: [3]I32v
    #unroll for i in 0 ..< 3 { primed[i] = cast(I32v)base[i] * I32v(PRIMES[i]) }

    skewed_sum: F32v = frac[0] + frac[1] + frac[2]
    twice_delta: F32v = F32v(f32(TWICE)) * skewed_sum
    normal: [3]F32v
    #unroll for i in 0 ..< 3 { normal[i] = frac[i] + twice_delta }
    nxyz: F32v = -twice_delta
    unskew_delta: F32v = F32v(f32(REFLECT)) * skewed_sum
    db: [3]F32v
    #unroll for i in 0 ..< 3 { db[i] = frac[i] + unskew_delta }
    coordinate_sum: F32v = F32v(f32(1 + 3 * REFLECT)) * skewed_sum

    value: [3]F32v
    stem_a, stem_b: F32v
    // vertex <0, 0, 0>
    {
        fb: F32v = nmad(db[2], db[2], nmad(db[1], db[1], nmad(db[0], db[0], F32v(f32(DIST_A))))) * F32v(0.5)
        stem_a = fb - F32v(f32(DIST_A * 0.5))
        stem_b = fb - F32v(f32(DIST_B * 0.5))
        warpContribution(3, outer, hashPrimes(seed, primed), db, (fb * fb) * (fb * fb), &value)
    }
    // vertex <1, 1, 1> or <-1, -1, -1>
    {
        neg := simd.lanes_lt(nxyz, F32v(0))
        sign: I32v = warpSignBits(neg)
        moved: [3]I32v
        #unroll for i in 0 ..< 3 { moved[i] = primed[i] + simd.select(neg, I32v(-PRIMES[i]), I32v(PRIMES[i])) }
        offset: F32v = xorSign(F32v(f32(3 * REFLECT + 1)), sign)
        fb: F32v = simd.max(mad(offset, coordinate_sum, stem_a), F32v(0))
        warpContribution(3, outer, hashPrimes(seed, moved), [3]F32v{db[0] - offset, db[1] - offset, db[2] - offset}, (fb * fb) * (fb * fb), &value)
    }
    // the pairs: <1, 1, 0> and its two turns, or the same negated
    #unroll for q in 0 ..< 3 {
        // q is the axis left alone
        neg := simd.lanes_lt(nxyz, normal[q])
        sign: I32v = warpSignBits(neg)
        moved: [3]I32v = primed
        #unroll for i in 0 ..< 3 {
            if i != q { moved[i] = primed[i] + simd.select(neg, I32v(-PRIMES[i]), I32v(PRIMES[i])) }
        }
        offset0: F32v = xorSign(F32v(f32(2 * REFLECT)), sign)
        fb: F32v = simd.min(xorSign(db[q], sign) - stem_b, F32v(0))
        d: [3]F32v = db
        d[q] = db[q] - offset0
        warpContribution(3, outer, hashPrimes(seed, moved), d, (fb * fb) * (fb * fb), &value)
    }
    // the singles: <1, 0, 0> or <-1, 0, 0> and its two turns
    #unroll for q in 0 ..< 3 {
        neg := simd.lanes_lt(normal[q], F32v(0))
        sign: I32v = warpSignBits(neg)
        moved: [3]I32v = primed
        moved[q] = primed[q] + simd.select(neg, I32v(-PRIMES[q]), I32v(PRIMES[q]))
        offset0: F32v = xorSign(F32v(f32(REFLECT)), sign)
        fb: F32v = simd.max(mad(offset0, coordinate_sum, stem_a) + xorSign(db[q], sign), F32v(0))
        d: [3]F32v
        #unroll for i in 0 ..< 3 { d[i] = db[i] + offset0 if i == q else db[i] - offset0 }
        warpContribution(3, outer, hashPrimes(seed, moved), d, (fb * fb) * (fb * fb), &value)
    }

    if outer {
        delta: F32v = F32v(f32(-2.0 / 3.0)) * (value[0] + value[1] + value[2])
        value[0] += delta
        value[1] += delta
        value[2] += delta
    }
    bounding: f32 = f32(144.736422163332608 / 1.4142135623730951) if outer else 37.63698669623629
    return warpFinish(value, bounding, axis, amp, out)
}

// One vertex of the 4D SuperSimplex: the axes in `moved` step by the sign of `neg`, `count` of them
@(private = "file")
warpSuper4Vertex :: proc "contextless" (outer: bool, seed: I32v, moved: [4]bool, neg: $M, primed: [4]I32v, db: [4]F32v, coordinate_sum, stem_a, stem_b: F32v, value: ^[4]F32v) {
    count: int
    for i in 0 ..< 4 { if moved[i] { count += 1 } }
    sign: I32v = warpSignBits(neg)
    stepped: [4]I32v = primed
    for i in 0 ..< 4 {
        if moved[i] { stepped[i] = primed[i] + simd.select(neg, I32v(-PRIMES[i]), I32v(PRIMES[i])) }
    }
    off1: F32v = xorSign(F32v(f32(f64(count) * WARP_UNSKEW4 + 1)), sign)
    off0: F32v = xorSign(F32v(f32(f64(count) * WARP_UNSKEW4)), sign)
    fb: F32v
    switch count {
    case 4:
        fb = simd.max(mad(off1, coordinate_sum, stem_a), F32v(0))
    case 3:
        unmoved: int
        for i in 0 ..< 4 { if !moved[i] { unmoved = i } }
        fb = simd.max(mad(off1, coordinate_sum, stem_b) - xorSign(db[unmoved], sign), F32v(0))
    case 2:
        sum: F32v
        first: bool = true
        for i in 0 ..< 4 {
            if !moved[i] { continue }
            sum = db[i] if first else sum + db[i]
            first = false
        }
        fb = simd.max(mad(off0, coordinate_sum, stem_b) + xorSign(sum, sign), F32v(0))
    case:
        axis: int
        for i in 0 ..< 4 { if moved[i] { axis = i } }
        fb = simd.max(mad(off0, coordinate_sum, stem_a) + xorSign(db[axis], sign), F32v(0))
    }
    d: [4]F32v
    for i in 0 ..< 4 { d[i] = db[i] - (off1 if moved[i] else off0) }
    if count == 4 { for i in 0 ..< 4 { d[i] = db[i] - off1 } }
    warpContribution(4, outer, hashPrimes(seed, stepped), d, (fb * fb) * (fb * fb), value)
}

@(private = "file")
warpSuper4 :: proc "contextless" (outer: bool, seed: I32v, amp: F32v, p: [4]F32v, axis: [4]f32, out: ^[4]F32v) -> F32v {
    TWICE :: -1.0 / 5.0
    DIST_A :: 4.0 / 5.0
    DIST_B :: 6.0 / 5.0
    skew_delta: F32v = F32v(f32(WARP_SKEW4)) * (p[0] + p[1] + p[2] + p[3])
    skewed: [4]F32v
    base: [4]F32v
    frac: [4]F32v
    #unroll for i in 0 ..< 4 {
        skewed[i] = p[i] + skew_delta
        base[i] = simd.floor(skewed[i])
        frac[i] = skewed[i] - base[i]
    }

    {
        twice_delta: F32v = F32v(f32(TWICE)) * (frac[0] + frac[1] + frac[2] + frac[3])
        nx: F32v = frac[0] + twice_delta
        ny: F32v = frac[1] + twice_delta
        nz: F32v = frac[2] + twice_delta
        nw: F32v = frac[3] + twice_delta
        nxyzw: F32v = -twice_delta
        max_score: F32v = F32v(0.6) - nxyzw
        bits: I32v = simd.select(simd.lanes_gt(F32v(0.2), max_score), I32v(-1), I32v(0))
        max_score = simd.max(max_score, F32v(0.2))
        warpConsider(&max_score, &bits, -nw, 0b0111)
        warpConsider(&max_score, &bits, -nz, 0b1011)
        warpConsider(&max_score, &bits, -ny, 0b1101)
        warpConsider(&max_score, &bits, -nx, 0b1110)
        max_score += nxyzw - F32v(0.2)
        warpConsider(&max_score, &bits, nx, 0b0001)
        warpConsider(&max_score, &bits, ny, 0b0010)
        warpConsider(&max_score, &bits, nz, 0b0100)
        warpConsider(&max_score, &bits, nw, 0b1000)
        max_score += F32v(0.2) - nx
        warpConsider(&max_score, &bits, ny, 0b0011)
        warpConsider(&max_score, &bits, nz, 0b0101)
        warpConsider(&max_score, &bits, nw, 0b1001)
        max_score += nx
        warpConsider(&max_score, &bits, ny + nz, 0b0110)
        max_score -= nw
        warpConsider(&max_score, &bits, ny, 0b1010)
        warpConsider(&max_score, &bits, nz, 0b1100)
        #unroll for i in 0 ..< 4 {
            move := simd.lanes_ne(bits & I32v(i32(1) << uint(i)), I32v(0))
            base[i] = simd.select(move, base[i] + F32v(1), base[i])
            frac[i] = simd.select(move, frac[i] - F32v(1), frac[i])
        }
    }
    primed: [4]I32v
    #unroll for i in 0 ..< 4 { primed[i] = cast(I32v)base[i] * I32v(PRIMES[i]) }

    skewed_sum: F32v = frac[0] + frac[1] + frac[2] + frac[3]
    twice_delta: F32v = F32v(f32(TWICE)) * skewed_sum
    normal: [4]F32v
    #unroll for i in 0 ..< 4 { normal[i] = frac[i] + twice_delta }
    nxyzw: F32v = -twice_delta
    unskew_delta: F32v = F32v(f32(WARP_UNSKEW4)) * skewed_sum
    db: [4]F32v
    #unroll for i in 0 ..< 4 { db[i] = frac[i] + unskew_delta }
    coordinate_sum: F32v = F32v(f32(1 + 4 * WARP_UNSKEW4)) * skewed_sum

    value: [4]F32v
    fb0: F32v = nmad(db[3], db[3], nmad(db[2], db[2], nmad(db[1], db[1], nmad(db[0], db[0], F32v(f32(DIST_A)))))) * F32v(0.5)
    stem_a: F32v = fb0 - F32v(f32(DIST_A * 0.5))
    stem_b: F32v = fb0 - F32v(f32(DIST_B * 0.5))
    warpContribution(4, outer, hashPrimes(seed, primed), db, (fb0 * fb0) * (fb0 * fb0), &value)

    // all four
    warpSuper4Vertex(outer, seed, {true, true, true, true}, simd.lanes_lt(nxyzw, F32v(0)), primed, db, coordinate_sum, stem_a, stem_b, &value)
    // three: the one left out names the normal that is compared
    warpSuper4Vertex(outer, seed, {true, true, true, false}, simd.lanes_lt(nxyzw, normal[3]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {true, true, false, true}, simd.lanes_lt(nxyzw, normal[2]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {true, false, true, true}, simd.lanes_lt(nxyzw, normal[1]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, true, true, true}, simd.lanes_lt(nxyzw, normal[0]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    // one
    warpSuper4Vertex(outer, seed, {true, false, false, false}, simd.lanes_lt(normal[0], F32v(0)), primed, db, coordinate_sum, stem_a, stem_b, &value)
    // two
    warpSuper4Vertex(outer, seed, {true, true, false, false}, simd.lanes_lt(normal[0], -normal[1]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {true, false, true, false}, simd.lanes_lt(normal[0], -normal[2]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {true, false, false, true}, simd.lanes_lt(normal[0], -normal[3]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, true, false, false}, simd.lanes_lt(normal[1], F32v(0)), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, true, true, false}, simd.lanes_lt(normal[1], -normal[2]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, true, false, true}, simd.lanes_lt(normal[1], -normal[3]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, false, true, false}, simd.lanes_lt(normal[2], F32v(0)), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, false, true, true}, simd.lanes_lt(normal[2], -normal[3]), primed, db, coordinate_sum, stem_a, stem_b, &value)
    warpSuper4Vertex(outer, seed, {false, false, false, true}, simd.lanes_lt(normal[3], F32v(0)), primed, db, coordinate_sum, stem_a, stem_b, &value)

    bounding: f32 = f32(115.21625311930542 / 1.4142135623730951) if outer else 48.80058117543753
    return warpFinish(value, bounding, axis, amp, out)
}

// ---- The nodes

// Moves `out` by the warp of the node `warp` at the positions `x` (already multiplied by the warp's frequency) and returns the squared length of the offset
@(private = "file")
warpStepN :: #force_inline proc "contextless" ($N: int, warp: ^Node, seed: I32v, amp: F32v, x: Pos, out: ^Pos) -> F32v {
    xs: [N]F32v
    os: [N]F32v
    axis: [N]f32
    #unroll for i in 0 ..< N {
        xs[i] = x[i]
        os[i] = out[i]
        axis[i] = warp.vars[2 + i].f
    }
    // the seed offset is applied here so the fractal warps get it per octave too
    seeded: I32v = seed + I32v(warp.vars[1].i)
    strength: F32v
    #partial switch warp.kind {
    case .DomainWarpGradient:
        strength = warpGradient(N, seeded, amp, xs, axis, &os)
    case .DomainWarpSimplex:
        outer: bool = warp.vars[6].i == 1
        when N == 2 { strength = warpSimplex2(outer, seeded, amp, xs, axis, &os) } else when N == 3 { strength = warpSimplex3(outer, seeded, amp, xs, axis, &os) } else { strength = warpSimplex4(outer, seeded, amp, xs, axis, &os) }
    case .DomainWarpSuperSimplex:
        outer: bool = warp.vars[6].i == 1
        when N == 2 { strength = warpSuper2(outer, seeded, amp, xs, axis, &os) } else when N == 3 { strength = warpSuper3(outer, seeded, amp, xs, axis, &os) } else { strength = warpSuper4(outer, seeded, amp, xs, axis, &os) }
    }
    #unroll for i in 0 ..< N { out[i] = os[i] }
    return strength
}

@(private = "file")
warpStep :: proc "contextless" (warp: ^Node, seed: I32v, amp: F32v, x: Pos, dims: int, out: ^Pos) -> F32v {
    switch dims {
    case 2: return warpStepN(2, warp, seed, amp, x, out)
    case 3: return warpStepN(3, warp, seed, amp, x, out)
    }
    return warpStepN(4, warp, seed, amp, x, out)
}

genDomainWarp :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    amp: F32v = hybrid(noise, node, 0, seed, p, dims)
    q: Pos = p
    _ = warpStep(node, seed, amp, scaled(node, p), dims, &q)
    return lookup(noise, node, 0, seed, q, dims)
}

// Progressive samples every octave's warp at the position the octaves before moved to, independent always at the input position
@(private = "file")
warpFractal :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int, progressive: bool) -> F32v {
    warp_id: i32 = node.lookups[0]
    if warp_id == NONE { return {} }
    warp: ^Node = &noise.nodes[warp_id]
    amp: F32v = hybrid(noise, warp, 0, seed, p, dims)
    weighted: F32v = hybrid(noise, node, 1, seed, p, dims)
    gain: F32v = hybrid(noise, node, 0, seed, p, dims)
    lacunarity: F32v = F32v(node.vars[1].f)
    freq: F32v = F32v(warp.derived[0])
    seeded: I32v = seed
    q: Pos = p

    strength: F32v
    for octave in 0 ..< int(node.vars[0].i) {
        if octave > 0 {
            strength = simd.sqrt(strength)
            seeded += I32v(1)
            freq *= lacunarity
            amp *= lerp(F32v(1), F32v(1) - strength, weighted)
            amp *= gain
        }
        source: Pos = q if progressive else p
        for i in 0 ..< dims { source[i] *= freq }
        strength = warpStep(warp, seeded, amp, source, dims, &q)
    }
    return lookup(noise, warp, 0, seed, q, dims)
}

genDomainWarpFractalProgressive :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    return warpFractal(noise, node, seed, p, dims, true)
}

genDomainWarpFractalIndependent :: proc(noise: ^Noise, node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    return warpFractal(noise, node, seed, p, dims, false)
}

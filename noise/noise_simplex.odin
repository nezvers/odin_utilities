package noise

import "core:simd"

// Simplex and SuperSimplex noise: exact ports of the reference (Simplex.inl). The constants are computed in f64 and rounded to f32 once, like the reference's `double` constants.

@(private="file") S_ROOT3 :: f64(1.7320508075688772935274463415059)
@(private="file") S_ROOT5 :: f64(2.2360679774997896964091736687313)

@(private="file") S2_SKEW :: S_ROOT3 + 1.0
@(private="file") S2_UNSKEW :: -1.0 / (S_ROOT3 + 3.0)
@(private="file") S4_UNSKEW :: -1.0 / (S_ROOT5 + 5.0)

// The sign bit of the lanes where the mask is set (the reference xors it into a float)
@(private="file")
signBits :: #force_inline proc "contextless" (m: U32v) -> I32v {
    return simd.select(m, I32v(min(i32)), I32v(0))
}

@(private="file")
notMask :: #force_inline proc "contextless" (m: U32v) -> U32v {
    return m ~ U32v(max(u32))
}

// a and not b
@(private="file")
andNot :: #force_inline proc "contextless" (a, b: U32v) -> U32v {
    return a & notMask(b)
}

@(private="file")
incF :: #force_inline proc "contextless" (m: U32v, v: F32v) -> F32v {
    return simd.select(m, v + F32v(1), v)
}

@(private="file")
decF :: #force_inline proc "contextless" (m: U32v, v: F32v) -> F32v {
    return simd.select(m, v - F32v(1), v)
}

@(private="file")
incI :: #force_inline proc "contextless" (m: U32v, v: I32v) -> I32v {
    return simd.select(m, v + I32v(1), v)
}

@(private="file")
subF :: #force_inline proc "contextless" (m: U32v, a, b: F32v) -> F32v {
    return simd.select(m, a - b, a)
}

@(private="file")
addI :: #force_inline proc "contextless" (m: U32v, a: I32v, b: i32) -> I32v {
    return simd.select(m, a + I32v(b), a)
}

@(private="file")
addInvI :: #force_inline proc "contextless" (m: U32v, a: I32v, b: i32) -> I32v {
    return simd.select(m, a, a + I32v(b))
}

@(private="file")
subInvI :: #force_inline proc "contextless" (m: U32v, a: I32v, b: i32) -> I32v {
    return simd.select(m, a, a - I32v(b))
}

// The primed step of a super simplex vertex: forward or backward
@(private="file")
stepI :: #force_inline proc "contextless" (m: U32v, prime: i32) -> I32v {
    return simd.select(m, I32v(-prime), I32v(prime))
}

@(private="file")
fall :: #force_inline proc "contextless" (v: F32v) -> F32v {
    return v * v * (v * v)
}

@(private="file")
vertexAdd :: #force_inline proc "contextless" (value, falloffBase, gradient: F32v) -> F32v {
    return mad(fall(falloffBase), gradient, value)
}

@(private="file")
squared4 :: #force_inline proc "contextless" (v: F32v) -> F32v {
    s: F32v = v * v
    return s * s
}

// ---------------------------------------------------------------- Simplex

@(private="file")
simplex2 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    FALLOFF :: f32(0.5)
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]

    skewDelta: F32v = F32v(f32(1.0 / S2_SKEW)) * (x + y)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase

    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)

    xGeY: U32v = simd.lanes_ge(dxSkewed, dySkewed)

    unskewDelta: F32v = F32v(f32(S2_UNSKEW)) * (dxSkewed + dySkewed)
    dx0: F32v = dxSkewed + unskewDelta
    dy0: F32v = dySkewed + unskewDelta

    dx1: F32v = incF(notMask(xGeY), dx0) - F32v(f32(S2_UNSKEW + 1))
    dy1: F32v = incF(xGeY, dy0) - F32v(f32(S2_UNSKEW + 1))
    dx2: F32v = dx0 - F32v(f32(S2_UNSKEW * 2 + 1))
    dy2: F32v = dy0 - F32v(f32(S2_UNSKEW * 2 + 1))

    falloff0: F32v = nmad(dx0, dx0, nmad(dy0, dy0, F32v(FALLOFF)))
    falloff1: F32v = nmad(dx1, dx1, nmad(dy1, dy1, F32v(FALLOFF)))
    falloff2: F32v = falloff0 + mad(unskewDelta, F32v(f32(-4.0 * (S_ROOT3 + 2.0) / (S_ROOT3 + 3.0))), F32v(f32(-2.0 / 3.0)))

    falloff0 = squared4(simd.max(falloff0, F32v(0)))
    falloff1 = squared4(simd.max(falloff1, F32v(0)))
    falloff2 = squared4(simd.max(falloff2, F32v(0)))

    g0: F32v = gradientDotPerlin2(hashPrimes(seed, [2]I32v{xPrimed, yPrimed}), dx0, dy0)
    g1: F32v = gradientDotPerlin2(hashPrimes(seed, [2]I32v{addI(xGeY, xPrimed, PRIME_X), addInvI(xGeY, yPrimed, PRIME_Y)}), dx1, dy1)
    g2: F32v = gradientDotPerlin2(hashPrimes(seed, [2]I32v{xPrimed + I32v(PRIME_X), yPrimed + I32v(PRIME_Y)}), dx2, dy2)

    value: F32v = mad(g0, falloff0, mad(g1, falloff1, g2 * falloff2))
    return scaleOutput(node, value, -0.0261208079755306243896484375, 0.0261208079755306243896484375)
}

@(private="file")
simplex3 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    SKEW :: f32(1.0 / 3.0)
    REFLECT :: f64(-1.0 / 2.0)
    FALLOFF :: f32(0.6)
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]
    z: F32v = q[2]

    skewDelta: F32v = F32v(SKEW) * (x + y + z)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    zSkewed: F32v = z + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    zBase: F32v = simd.floor(zSkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase
    dzSkewed: F32v = zSkewed - zBase

    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)
    zPrimed: I32v = cast(I32v)zBase * I32v(PRIME_Z)

    xGeY: U32v = simd.lanes_ge(dxSkewed, dySkewed)
    yGeZ: U32v = simd.lanes_ge(dySkewed, dzSkewed)
    xGeZ: U32v = simd.lanes_ge(dxSkewed, dzSkewed)

    unskewDelta: F32v = F32v(f32(REFLECT)) * (dxSkewed + dySkewed + dzSkewed)
    dx0: F32v = dxSkewed + unskewDelta
    dy0: F32v = dySkewed + unskewDelta
    dz0: F32v = dzSkewed + unskewDelta

    maskX1: U32v = xGeY & xGeZ
    maskY1: U32v = andNot(yGeZ, xGeY)
    maskZ1: U32v = xGeZ | yGeZ

    nMaskX2: U32v = xGeY | xGeZ
    nMaskY2: U32v = andNot(xGeY, yGeZ)
    nMaskZ2: U32v = xGeZ & yGeZ

    dx3: F32v = dx0 - F32v(f32(REFLECT * 3 + 1))
    dy3: F32v = dy0 - F32v(f32(REFLECT * 3 + 1))
    dz3: F32v = dz0 - F32v(f32(REFLECT * 3 + 1))
    dx1: F32v = subF(maskX1, dx3, F32v(1))
    dy1: F32v = subF(maskY1, dy3, F32v(1))
    dz1: F32v = simd.select(maskZ1, dz3, dz3 - F32v(1))
    dx2: F32v = incF(notMask(nMaskX2), dx0)
    dy2: F32v = incF(nMaskY2, dy0)
    dz2: F32v = incF(nMaskZ2, dz0)

    falloff0: F32v = nmad(dz0, dz0, nmad(dy0, dy0, nmad(dx0, dx0, F32v(FALLOFF))))
    falloff1: F32v = nmad(dz1, dz1, nmad(dy1, dy1, nmad(dx1, dx1, F32v(FALLOFF))))
    falloff2: F32v = nmad(dz2, dz2, nmad(dy2, dy2, nmad(dx2, dx2, F32v(FALLOFF))))
    falloff3: F32v = falloff0 - (unskewDelta + F32v(f32(3.0 / 4.0)))

    falloff0 = squared4(simd.max(falloff0, F32v(0)))
    falloff1 = squared4(simd.max(falloff1, F32v(0)))
    falloff2 = squared4(simd.max(falloff2, F32v(0)))
    falloff3 = squared4(simd.max(falloff3, F32v(0)))

    g0: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed, yPrimed, zPrimed}), dx0, dy0, dz0)
    g1: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{addI(maskX1, xPrimed, PRIME_X), addI(maskY1, yPrimed, PRIME_Y), addInvI(maskZ1, zPrimed, PRIME_Z)}), dx1, dy1, dz1)
    g2: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{addI(nMaskX2, xPrimed, PRIME_X), addInvI(nMaskY2, yPrimed, PRIME_Y), addInvI(nMaskZ2, zPrimed, PRIME_Z)}), dx2, dy2, dz2)
    g3: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed + I32v(PRIME_X), yPrimed + I32v(PRIME_Y), zPrimed + I32v(PRIME_Z)}), dx3, dy3, dz3)

    value: F32v = mad(g3, falloff3, mad(g2, falloff2, mad(g1, falloff1, g0 * falloff0)))
    return scaleOutput(node, value, -0.030586399137973785400390625, 0.030586399137973785400390625)
}

@(private="file")
simplex4 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    FALLOFF :: f32(0.6)
    UNSKEW :: S4_UNSKEW
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]
    z: F32v = q[2]
    w: F32v = q[3]

    skewDelta: F32v = F32v(f32(1.0 / (S_ROOT5 + 1.0))) * (x + y + z + w)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    zSkewed: F32v = z + skewDelta
    wSkewed: F32v = w + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    zBase: F32v = simd.floor(zSkewed)
    wBase: F32v = simd.floor(wSkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase
    dzSkewed: F32v = zSkewed - zBase
    dwSkewed: F32v = wSkewed - wBase

    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)
    zPrimed: I32v = cast(I32v)zBase * I32v(PRIME_Z)
    wPrimed: I32v = cast(I32v)wBase * I32v(PRIME_W)

    unskewDelta: F32v = F32v(f32(UNSKEW)) * (dxSkewed + dySkewed + dzSkewed + dwSkewed)
    dx0: F32v = dxSkewed + unskewDelta
    dy0: F32v = dySkewed + unskewDelta
    dz0: F32v = dzSkewed + unskewDelta
    dw0: F32v = dwSkewed + unskewDelta

    rankX: I32v
    rankY: I32v
    rankZ: I32v
    rankW: I32v

    xGeY: U32v = simd.lanes_ge(dx0, dy0)
    rankX = incI(xGeY, rankX)
    rankY = incI(notMask(xGeY), rankY)
    xGeZ: U32v = simd.lanes_ge(dx0, dz0)
    rankX = incI(xGeZ, rankX)
    rankZ = incI(notMask(xGeZ), rankZ)
    xGeW: U32v = simd.lanes_ge(dx0, dw0)
    rankX = incI(xGeW, rankX)
    rankW = incI(notMask(xGeW), rankW)
    yGeZ: U32v = simd.lanes_ge(dy0, dz0)
    rankY = incI(yGeZ, rankY)
    rankZ = incI(notMask(yGeZ), rankZ)
    yGeW: U32v = simd.lanes_ge(dy0, dw0)
    rankY = incI(yGeW, rankY)
    rankW = incI(notMask(yGeW), rankW)
    zGeW: U32v = simd.lanes_ge(dz0, dw0)
    rankZ = incI(zGeW, rankZ)
    rankW = incI(notMask(zGeW), rankW)

    maskX1: U32v = simd.lanes_gt(rankX, I32v(2))
    maskY1: U32v = simd.lanes_gt(rankY, I32v(2))
    maskZ1: U32v = simd.lanes_gt(rankZ, I32v(2))
    maskW1: U32v = simd.lanes_gt(rankW, I32v(2))
    maskX2: U32v = simd.lanes_gt(rankX, I32v(1))
    maskY2: U32v = simd.lanes_gt(rankY, I32v(1))
    maskZ2: U32v = simd.lanes_gt(rankZ, I32v(1))
    maskW2: U32v = simd.lanes_gt(rankW, I32v(1))
    maskX3: U32v = simd.lanes_gt(rankX, I32v(0))
    maskY3: U32v = simd.lanes_gt(rankY, I32v(0))
    maskZ3: U32v = simd.lanes_gt(rankZ, I32v(0))
    maskW3: U32v = simd.lanes_gt(rankW, I32v(0))

    u1: F32v = F32v(f32(UNSKEW))
    u2: F32v = F32v(f32(UNSKEW * 2))
    u3: F32v = F32v(f32(UNSKEW * 3))
    dx1: F32v = subF(maskX1, dx0, F32v(1)) - u1
    dy1: F32v = subF(maskY1, dy0, F32v(1)) - u1
    dz1: F32v = subF(maskZ1, dz0, F32v(1)) - u1
    dw1: F32v = subF(maskW1, dw0, F32v(1)) - u1
    dx2: F32v = subF(maskX2, dx0, F32v(1)) - u2
    dy2: F32v = subF(maskY2, dy0, F32v(1)) - u2
    dz2: F32v = subF(maskZ2, dz0, F32v(1)) - u2
    dw2: F32v = subF(maskW2, dw0, F32v(1)) - u2
    dx3: F32v = subF(maskX3, dx0, F32v(1)) - u3
    dy3: F32v = subF(maskY3, dy0, F32v(1)) - u3
    dz3: F32v = subF(maskZ3, dz0, F32v(1)) - u3
    dw3: F32v = subF(maskW3, dw0, F32v(1)) - u3
    u4: F32v = F32v(f32(UNSKEW * 4 + 1))
    dx4: F32v = dx0 - u4
    dy4: F32v = dy0 - u4
    dz4: F32v = dz0 - u4
    dw4: F32v = dw0 - u4

    r: F32v = F32v(FALLOFF)
    falloff0: F32v = nmad(dw0, dw0, nmad(dz0, dz0, nmad(dy0, dy0, nmad(dx0, dx0, r))))
    falloff1: F32v = nmad(dw1, dw1, nmad(dz1, dz1, nmad(dy1, dy1, nmad(dx1, dx1, r))))
    falloff2: F32v = nmad(dw2, dw2, nmad(dz2, dz2, nmad(dy2, dy2, nmad(dx2, dx2, r))))
    falloff3: F32v = nmad(dw3, dw3, nmad(dz3, dz3, nmad(dy3, dy3, nmad(dx3, dx3, r))))
    falloff4: F32v = falloff0 + mad(unskewDelta, F32v(f32(-4.0 * (S_ROOT5 + 3.0) / (S_ROOT5 + 5.0))), F32v(f32(-4.0 / 5.0)))

    falloff0 = squared4(simd.max(falloff0, F32v(0)))
    falloff1 = squared4(simd.max(falloff1, F32v(0)))
    falloff2 = squared4(simd.max(falloff2, F32v(0)))
    falloff3 = squared4(simd.max(falloff3, F32v(0)))
    falloff4 = squared4(simd.max(falloff4, F32v(0)))

    g0: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yPrimed, zPrimed, wPrimed}), dx0, dy0, dz0, dw0)
    g1: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{addI(maskX1, xPrimed, PRIME_X), addI(maskY1, yPrimed, PRIME_Y), addI(maskZ1, zPrimed, PRIME_Z), addI(maskW1, wPrimed, PRIME_W)}), dx1, dy1, dz1, dw1)
    g2: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{addI(maskX2, xPrimed, PRIME_X), addI(maskY2, yPrimed, PRIME_Y), addI(maskZ2, zPrimed, PRIME_Z), addI(maskW2, wPrimed, PRIME_W)}), dx2, dy2, dz2, dw2)
    g3: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{addI(maskX3, xPrimed, PRIME_X), addI(maskY3, yPrimed, PRIME_Y), addI(maskZ3, zPrimed, PRIME_Z), addI(maskW3, wPrimed, PRIME_W)}), dx3, dy3, dz3, dw3)
    g4: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed + I32v(PRIME_X), yPrimed + I32v(PRIME_Y), zPrimed + I32v(PRIME_Z), wPrimed + I32v(PRIME_W)}), dx4, dy4, dz4, dw4)

    value: F32v = mad(g0, falloff0, mad(g1, falloff1, mad(g2, falloff2, mad(g3, falloff3, g4 * falloff4))))
    return scaleOutput(node, value, -0.036730043590068817138671875, 0.036730043590068817138671875)
}

genSimplex :: proc(node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed + I32v(node.vars[1].i)
    switch dims {
    case 2: return simplex2(node, seeded, p)
    case 3: return simplex3(node, seeded, p)
    }
    return simplex4(node, seeded, p)
}

// ---------------------------------------------------------------- SuperSimplex

@(private="file")
superSimplex2 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    FALLOFF :: f32(2.0 / 3.0)
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]

    skewDelta: F32v = F32v(f32(1.0 / S2_SKEW)) * (x + y)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase
    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)

    forwardXY: U32v = simd.lanes_gt(dxSkewed + dySkewed, F32v(1))
    boundaryXY: F32v = simd.select(forwardXY, F32v(-1), F32v(0))
    forwardX: U32v = simd.lanes_lt(mad(dxSkewed, F32v(-2), dySkewed), boundaryXY)
    forwardY: U32v = simd.lanes_lt(mad(dySkewed, F32v(-2), dxSkewed), boundaryXY)

    unskewDelta: F32v = F32v(f32(S2_UNSKEW)) * (dxSkewed + dySkewed)
    dxBase: F32v = dxSkewed + unskewDelta
    dyBase: F32v = dySkewed + unskewDelta

    value: F32v
    falloffBase0: F32v

    {
        hash: I32v = hashPrimes(seed, [2]I32v{xPrimed, yPrimed})
        gradient: F32v = gradientDotPerlin2(hash, dxBase, dyBase)
        falloffBase0 = nmad(dxBase, dxBase, nmad(dyBase, dyBase, F32v(FALLOFF)))
        value = squared4(falloffBase0) * gradient
    }

    {
        hash: I32v = hashPrimes(seed, [2]I32v{xPrimed + I32v(PRIME_X), yPrimed + I32v(PRIME_Y)})
        gradient: F32v = gradientDotPerlin2(hash, dxBase - F32v(f32(2 * S2_UNSKEW + 1)), dyBase - F32v(f32(2 * S2_UNSKEW + 1)))
        falloff: F32v = mad(unskewDelta, F32v(f32(-4.0 * (S_ROOT3 + 2.0) / (S_ROOT3 + 3.0))), falloffBase0 - F32v(FALLOFF))
        value = mad(squared4(falloff), gradient, value)
    }

    xyDelta: F32v = simd.select(forwardXY, F32v(f32(S2_UNSKEW + 1)), F32v(f32(-S2_UNSKEW)))
    dxBase -= xyDelta
    dyBase -= xyDelta

    // Vertex <1, 0> or <-1, 0> or <1, 2>
    {
        px: i32 = PRIME_X
        py: i32 = PRIME_Y
        x2: i32 = px + px
        hash: I32v = hashPrimes(seed, [2]I32v{
            subInvI(forwardXY, addI(forwardX, xPrimed, x2), px),
            addI(forwardXY, yPrimed, py),
        })
        dx: F32v = dxBase - simd.select(forwardX, F32v(f32(1 + 2 * S2_UNSKEW)), F32v(-1))
        dy: F32v = subF(forwardX, dyBase, F32v(f32(2 * S2_UNSKEW)))
        gradient: F32v = gradientDotPerlin2(hash, dx, dy)
        falloff: F32v = simd.max(nmad(dx, dx, nmad(dy, dy, F32v(FALLOFF))), F32v(0))
        value = mad(squared4(falloff), gradient, value)
    }

    // Vertex <0, 1> or <0, -1> or <2, 1>
    {
        px: i32 = PRIME_X
        py: i32 = PRIME_Y
        y2: i32 = py + py
        hash: I32v = hashPrimes(seed, [2]I32v{
            addI(forwardXY, xPrimed, px),
            subInvI(forwardXY, addI(forwardY, yPrimed, y2), py),
        })
        dx: F32v = subF(forwardY, dxBase, F32v(f32(2 * S2_UNSKEW)))
        dy: F32v = dyBase - simd.select(forwardY, F32v(f32(1 + 2 * S2_UNSKEW)), F32v(-1))
        gradient: F32v = gradientDotPerlin2(hash, dx, dy)
        falloff: F32v = simd.max(nmad(dx, dx, nmad(dy, dy, F32v(FALLOFF))), F32v(0))
        value = mad(squared4(falloff), gradient, value)
    }

    return scaleOutput(node, value, -0.14084912836551666259765625, 0.14084912836551666259765625)
}

@(private="file")
considerVertex :: #force_inline proc "contextless" (maxScore: ^F32v, moveMaskBits: ^I32v, score: F32v, bits: i32) {
    moveMaskBits^ = simd.select(simd.lanes_gt(score, maxScore^), I32v(bits), moveMaskBits^)
    maxScore^ = simd.max(maxScore^, score)
}

@(private="file")
superSimplex3 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    SKEW :: f32(1.0 / 3.0)
    REFLECT :: f64(-1.0 / 2.0)
    TWICE :: f32(-1.0 / 4.0)
    DIST_A :: f64(3.0 / 4.0)
    DIST_B :: f64(1.0)
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]
    z: F32v = q[2]

    skewDelta: F32v = F32v(SKEW) * (x + y + z)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    zSkewed: F32v = z + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    zBase: F32v = simd.floor(zSkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase
    dzSkewed: F32v = zSkewed - zBase

    // From the unit cell base, find the closest vertex
    {
        twiceUnskewDelta: F32v = F32v(TWICE) * (dxSkewed + dySkewed + dzSkewed)
        xNormal: F32v = dxSkewed + twiceUnskewDelta
        yNormal: F32v = dySkewed + twiceUnskewDelta
        zNormal: F32v = dzSkewed + twiceUnskewDelta
        xyzNormal: F32v = -twiceUnskewDelta

        maxScore: F32v = F32v(0.375)
        moveMaskBits: I32v = simd.select(simd.lanes_gt(xyzNormal, maxScore), I32v(-1), I32v(0))
        maxScore = simd.max(maxScore, xyzNormal)
        considerVertex(&maxScore, &moveMaskBits, xNormal, 0b001)
        considerVertex(&maxScore, &moveMaskBits, yNormal, 0b010)
        considerVertex(&maxScore, &moveMaskBits, zNormal, 0b100)
        maxScore += F32v(0.125) - xyzNormal
        considerVertex(&maxScore, &moveMaskBits, -zNormal, 0b011)
        considerVertex(&maxScore, &moveMaskBits, -yNormal, 0b101)
        considerVertex(&maxScore, &moveMaskBits, -xNormal, 0b110)

        moveX: U32v = simd.lanes_ne(moveMaskBits & I32v(0b001), I32v(0))
        moveY: U32v = simd.lanes_ne(moveMaskBits & I32v(0b010), I32v(0))
        moveZ: U32v = simd.lanes_ne(moveMaskBits & I32v(0b100), I32v(0))

        xBase = incF(moveX, xBase)
        yBase = incF(moveY, yBase)
        zBase = incF(moveZ, zBase)
        dxSkewed = decF(moveX, dxSkewed)
        dySkewed = decF(moveY, dySkewed)
        dzSkewed = decF(moveZ, dzSkewed)
    }

    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)
    zPrimed: I32v = cast(I32v)zBase * I32v(PRIME_Z)

    skewedSum: F32v = dxSkewed + dySkewed + dzSkewed
    twiceUnskewDelta: F32v = F32v(TWICE) * skewedSum
    xNormal: F32v = dxSkewed + twiceUnskewDelta
    yNormal: F32v = dySkewed + twiceUnskewDelta
    zNormal: F32v = dzSkewed + twiceUnskewDelta
    xyzNormal: F32v = -twiceUnskewDelta

    unskewDelta: F32v = F32v(f32(REFLECT)) * skewedSum
    dxBase: F32v = dxSkewed + unskewDelta
    dyBase: F32v = dySkewed + unskewDelta
    dzBase: F32v = dzSkewed + unskewDelta

    coordinateSum: F32v = F32v(f32(1 + 3 * REFLECT)) * skewedSum

    value: F32v
    stemA: F32v
    stemB: F32v

    // Vertex <0, 0, 0>
    {
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed, yPrimed, zPrimed}), dxBase, dyBase, dzBase)
        falloffBase: F32v = nmad(dzBase, dzBase, nmad(dyBase, dyBase, nmad(dxBase, dxBase, F32v(f32(DIST_A))))) * F32v(0.5)
        stemA = falloffBase - F32v(f32(DIST_A * 0.5))
        stemB = falloffBase - F32v(f32(DIST_B * 0.5))
        value = (falloffBase * falloffBase) * (falloffBase * falloffBase) * gradient
    }

    // Vertex <1, 1, 1> or <-1, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzNormal, F32v(0))
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset: F32v = xorSign(F32v(f32(3 * REFLECT + 1)), signBits(signMask))
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xp, yp, zp}), dxBase - offset, dyBase - offset, dzBase - offset)
        falloffBase: F32v = simd.max(mad(offset, coordinateSum, stemA), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 1, 0> or <-1, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(xyzNormal, zNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        offset0: F32v = xorSign(F32v(f32(2 * REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xp, yp, zPrimed}), dxBase, dyBase, dzBase - offset0)
        falloffBase: F32v = simd.min(xorSign(dzBase, sign) - stemB, F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 1> or <-1, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzNormal, yNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset0: F32v = xorSign(F32v(f32(2 * REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xp, yPrimed, zp}), dxBase, dyBase - offset0, dzBase)
        falloffBase: F32v = simd.min(xorSign(dyBase, sign) - stemB, F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 1> or <0, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzNormal, xNormal)
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset0: F32v = xorSign(F32v(f32(2 * REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed, yp, zp}), dxBase - offset0, dyBase, dzBase)
        falloffBase: F32v = simd.min(xorSign(dxBase, sign) - stemB, F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 0> or <-1, 0, 0>
    {
        signMask: U32v = simd.lanes_lt(xNormal, F32v(0))
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        offset0: F32v = xorSign(F32v(f32(REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xp, yPrimed, zPrimed}), dxBase + offset0, dyBase - offset0, dzBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dxBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 0> or <0, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(yNormal, F32v(0))
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        offset0: F32v = xorSign(F32v(f32(REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed, yp, zPrimed}), dxBase - offset0, dyBase + offset0, dzBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dyBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 0, 1> or <0, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(zNormal, F32v(0))
        sign: I32v = signBits(signMask)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset0: F32v = xorSign(F32v(f32(REFLECT)), sign)
        gradient: F32v = gradientDotCommon3(hashPrimes(seed, [3]I32v{xPrimed, yPrimed, zp}), dxBase - offset0, dyBase - offset0, dzBase + offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dzBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    return scaleOutput(node, value, -0.0069091119803488254547119140625, 0.0069091119803488254547119140625)
}

@(private="file")
superSimplex4 :: proc "contextless" (node: ^Node, seed: I32v, p: Pos) -> F32v {
    SKEW :: f32(1.0 / (S_ROOT5 + 1.0))
    UNSKEW :: S4_UNSKEW
    TWICE :: f32(-1.0 / 5.0)
    DIST_A :: f64(4.0 / 5.0)
    DIST_B :: f64(6.0 / 5.0)
    q: Pos = scaled(node, p)
    x: F32v = q[0]
    y: F32v = q[1]
    z: F32v = q[2]
    w: F32v = q[3]

    skewDelta: F32v = F32v(SKEW) * (x + y + z + w)
    xSkewed: F32v = x + skewDelta
    ySkewed: F32v = y + skewDelta
    zSkewed: F32v = z + skewDelta
    wSkewed: F32v = w + skewDelta
    xBase: F32v = simd.floor(xSkewed)
    yBase: F32v = simd.floor(ySkewed)
    zBase: F32v = simd.floor(zSkewed)
    wBase: F32v = simd.floor(wSkewed)
    dxSkewed: F32v = xSkewed - xBase
    dySkewed: F32v = ySkewed - yBase
    dzSkewed: F32v = zSkewed - zBase
    dwSkewed: F32v = wSkewed - wBase

    // From the unit cell base, find the closest vertex
    {
        twiceUnskewDelta: F32v = F32v(TWICE) * (dxSkewed + dySkewed + dzSkewed + dwSkewed)
        xNormal: F32v = dxSkewed + twiceUnskewDelta
        yNormal: F32v = dySkewed + twiceUnskewDelta
        zNormal: F32v = dzSkewed + twiceUnskewDelta
        wNormal: F32v = dwSkewed + twiceUnskewDelta
        xyzwNormal: F32v = -twiceUnskewDelta

        maxScore: F32v = F32v(0.6) - xyzwNormal
        moveMaskBits: I32v = simd.select(simd.lanes_gt(F32v(0.2), maxScore), I32v(-1), I32v(0))
        maxScore = simd.max(maxScore, F32v(0.2))
        considerVertex(&maxScore, &moveMaskBits, -wNormal, 0b0111)
        considerVertex(&maxScore, &moveMaskBits, -zNormal, 0b1011)
        considerVertex(&maxScore, &moveMaskBits, -yNormal, 0b1101)
        considerVertex(&maxScore, &moveMaskBits, -xNormal, 0b1110)
        maxScore += xyzwNormal - F32v(0.2)
        considerVertex(&maxScore, &moveMaskBits, xNormal, 0b0001)
        considerVertex(&maxScore, &moveMaskBits, yNormal, 0b0010)
        considerVertex(&maxScore, &moveMaskBits, zNormal, 0b0100)
        considerVertex(&maxScore, &moveMaskBits, wNormal, 0b1000)
        maxScore += F32v(0.2) - xNormal
        considerVertex(&maxScore, &moveMaskBits, yNormal, 0b0011)
        considerVertex(&maxScore, &moveMaskBits, zNormal, 0b0101)
        considerVertex(&maxScore, &moveMaskBits, wNormal, 0b1001)
        maxScore += xNormal
        considerVertex(&maxScore, &moveMaskBits, yNormal + zNormal, 0b0110)
        maxScore -= wNormal
        considerVertex(&maxScore, &moveMaskBits, yNormal, 0b1010)
        considerVertex(&maxScore, &moveMaskBits, zNormal, 0b1100)

        moveX: U32v = simd.lanes_ne(moveMaskBits & I32v(0b0001), I32v(0))
        moveY: U32v = simd.lanes_ne(moveMaskBits & I32v(0b0010), I32v(0))
        moveZ: U32v = simd.lanes_ne(moveMaskBits & I32v(0b0100), I32v(0))
        moveW: U32v = simd.lanes_ne(moveMaskBits & I32v(0b1000), I32v(0))

        xBase = incF(moveX, xBase)
        yBase = incF(moveY, yBase)
        zBase = incF(moveZ, zBase)
        wBase = incF(moveW, wBase)
        dxSkewed = decF(moveX, dxSkewed)
        dySkewed = decF(moveY, dySkewed)
        dzSkewed = decF(moveZ, dzSkewed)
        dwSkewed = decF(moveW, dwSkewed)
    }

    xPrimed: I32v = cast(I32v)xBase * I32v(PRIME_X)
    yPrimed: I32v = cast(I32v)yBase * I32v(PRIME_Y)
    zPrimed: I32v = cast(I32v)zBase * I32v(PRIME_Z)
    wPrimed: I32v = cast(I32v)wBase * I32v(PRIME_W)

    skewedSum: F32v = dxSkewed + dySkewed + dzSkewed + dwSkewed
    twiceUnskewDelta: F32v = F32v(TWICE) * skewedSum
    xNormal: F32v = dxSkewed + twiceUnskewDelta
    yNormal: F32v = dySkewed + twiceUnskewDelta
    zNormal: F32v = dzSkewed + twiceUnskewDelta
    wNormal: F32v = dwSkewed + twiceUnskewDelta
    xyzwNormal: F32v = -twiceUnskewDelta

    unskewDelta: F32v = F32v(f32(UNSKEW)) * skewedSum
    dxBase: F32v = dxSkewed + unskewDelta
    dyBase: F32v = dySkewed + unskewDelta
    dzBase: F32v = dzSkewed + unskewDelta
    dwBase: F32v = dwSkewed + unskewDelta

    coordinateSum: F32v = F32v(f32(1 + 4 * UNSKEW)) * skewedSum

    value: F32v
    stemA: F32v
    stemB: F32v

    // Vertex <0, 0, 0, 0>
    {
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yPrimed, zPrimed, wPrimed}), dxBase, dyBase, dzBase, dwBase)
        falloffBase: F32v = nmad(dwBase, dwBase, nmad(dzBase, dzBase, nmad(dyBase, dyBase, nmad(dxBase, dxBase, F32v(f32(DIST_A)))))) * F32v(0.5)
        stemA = falloffBase - F32v(f32(DIST_A * 0.5))
        stemB = falloffBase - F32v(f32(DIST_B * 0.5))
        value = (falloffBase * falloffBase) * (falloffBase * falloffBase) * gradient
    }

    // Vertex <1, 1, 1, 1> or <-1, -1, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzwNormal, F32v(0))
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset: F32v = xorSign(F32v(f32(4 * UNSKEW + 1)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yp, zp, wp}), dxBase - offset, dyBase - offset, dzBase - offset, dwBase - offset)
        falloffBase: F32v = simd.max(mad(offset, coordinateSum, stemA), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 1, 1, 0> or <-1, -1, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(xyzwNormal, wNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset1: F32v = xorSign(F32v(f32(3 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(3 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yp, zp, wPrimed}), dxBase - offset1, dyBase - offset1, dzBase - offset1, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset1, coordinateSum, stemB) - xorSign(dwBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 1, 0, 1> or <-1, -1, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzwNormal, zNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(3 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(3 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yp, zPrimed, wp}), dxBase - offset1, dyBase - offset1, dzBase - offset0, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset1, coordinateSum, stemB) - xorSign(dzBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 1, 1> or <-1, 0, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzwNormal, yNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(3 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(3 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yPrimed, zp, wp}), dxBase - offset1, dyBase - offset0, dzBase - offset1, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset1, coordinateSum, stemB) - xorSign(dyBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 1, 1> or <0, -1, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(xyzwNormal, xNormal)
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(3 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(3 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yp, zp, wp}), dxBase - offset0, dyBase - offset1, dzBase - offset1, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset1, coordinateSum, stemB) - xorSign(dxBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 0, 0> or <-1, 0, 0, 0>
    {
        signMask: U32v = simd.lanes_lt(xNormal, F32v(0))
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        offset1: F32v = xorSign(F32v(f32(UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yPrimed, zPrimed, wPrimed}), dxBase - offset1, dyBase - offset0, dzBase - offset0, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dxBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 1, 0, 0> or <-1, -1, 0, 0>
    {
        signMask: U32v = simd.lanes_lt(xNormal, -yNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yp, zPrimed, wPrimed}), dxBase - offset1, dyBase - offset1, dzBase - offset0, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dxBase + dyBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 1, 0> or <-1, 0, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(xNormal, -zNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yPrimed, zp, wPrimed}), dxBase - offset1, dyBase - offset0, dzBase - offset1, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dxBase + dzBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <1, 0, 0, 1> or <-1, 0, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(xNormal, -wNormal)
        sign: I32v = signBits(signMask)
        xp: I32v = xPrimed + stepI(signMask, PRIME_X)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xp, yPrimed, zPrimed, wp}), dxBase - offset1, dyBase - offset0, dzBase - offset0, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dxBase + dwBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 0, 0> or <0, -1, 0, 0>
    {
        signMask: U32v = simd.lanes_lt(yNormal, F32v(0))
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        offset1: F32v = xorSign(F32v(f32(UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yp, zPrimed, wPrimed}), dxBase - offset0, dyBase - offset1, dzBase - offset0, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dyBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 1, 0> or <0, -1, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(yNormal, -zNormal)
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yp, zp, wPrimed}), dxBase - offset0, dyBase - offset1, dzBase - offset1, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dyBase + dzBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 1, 0, 1> or <0, -1, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(yNormal, -wNormal)
        sign: I32v = signBits(signMask)
        yp: I32v = yPrimed + stepI(signMask, PRIME_Y)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yp, zPrimed, wp}), dxBase - offset0, dyBase - offset1, dzBase - offset0, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dyBase + dwBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 0, 1, 0> or <0, 0, -1, 0>
    {
        signMask: U32v = simd.lanes_lt(zNormal, F32v(0))
        sign: I32v = signBits(signMask)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        offset1: F32v = xorSign(F32v(f32(UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yPrimed, zp, wPrimed}), dxBase - offset0, dyBase - offset0, dzBase - offset1, dwBase - offset0)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dzBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 0, 1, 1> or <0, 0, -1, -1>
    {
        signMask: U32v = simd.lanes_lt(zNormal, -wNormal)
        sign: I32v = signBits(signMask)
        zp: I32v = zPrimed + stepI(signMask, PRIME_Z)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(2 * UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(2 * UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yPrimed, zp, wp}), dxBase - offset0, dyBase - offset0, dzBase - offset1, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemB) + xorSign(dzBase + dwBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    // Vertex <0, 0, 0, 1> or <0, 0, 0, -1>
    {
        signMask: U32v = simd.lanes_lt(wNormal, F32v(0))
        sign: I32v = signBits(signMask)
        wp: I32v = wPrimed + stepI(signMask, PRIME_W)
        offset1: F32v = xorSign(F32v(f32(UNSKEW + 1)), sign)
        offset0: F32v = xorSign(F32v(f32(UNSKEW)), sign)
        gradient: F32v = gradientDotPerlin4(hashPrimes(seed, [4]I32v{xPrimed, yPrimed, zPrimed, wp}), dxBase - offset0, dyBase - offset0, dzBase - offset0, dwBase - offset1)
        falloffBase: F32v = simd.max(mad(offset0, coordinateSum, stemA) + xorSign(dwBase, sign), F32v(0))
        value = vertexAdd(value, falloffBase, gradient)
    }

    return scaleOutput(node, value, -0.011310013942420482635498046875, 0.011310013942420482635498046875)
}

genSuperSimplex :: proc(node: ^Node, seed: I32v, p: Pos, dims: int) -> F32v {
    seeded: I32v = seed + I32v(node.vars[1].i)
    switch dims {
    case 2: return superSimplex2(node, seeded, p)
    case 3: return superSimplex3(node, seeded, p)
    }
    return superSimplex4(node, seeded, p)
}

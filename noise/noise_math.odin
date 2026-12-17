package noise

import "base:intrinsics"
import "core:math"
import "core:simd"

F32v :: #simd[LANES]f32
I32v :: #simd[LANES]i32
U32v :: #simd[LANES]u32

// Positions of up to four axes, as the generators take them (a 2D call uses z and w for nothing)
Pos :: [4]F32v

PRIME_X :: i32(-141048377)  // 0xF797C5C7
PRIME_Y :: i32(1812335753)  // 0x6C060C89
PRIME_Z :: i32(1180684367)  // 0x465FD04F
PRIME_W :: i32(-140107143)  // 0xF7A62279
PRIMES: [4]i32 = {PRIME_X, PRIME_Y, PRIME_Z, PRIME_W}
HASH_MULTIPLIER :: i32(-1210014219)  // 0xB7E0A5F5

ROOT2 :: f32(1.4142135623730950488016887242097)
ROOT3 :: f32(1.7320508075688772935274463415059)
ROOT5 :: f32(2.2360679774997896964091736687313)
SKEW2 :: f32(0.36602540378443864676372317075294)   // 1 / (root 3 + 1)
SKEW4 :: f32(0.30901699437494742410229341718282)   // 1 / (root 5 + 1)
VALUE_BOUNDS :: f32(2147483648)

// A fused multiply add where the processor has one; without it a multiply and an add (a fused operation without hardware support is a call per lane)
when intrinsics.has_target_feature("fma") {
    mad :: #force_inline proc "contextless" (a, b, c: F32v) -> F32v { return simd.fma(a, b, c) }
} else {
    mad :: #force_inline proc "contextless" (a, b, c: F32v) -> F32v { return a * b + c }
}

// c - a * b
nmad :: #force_inline proc "contextless" (a, b, c: F32v) -> F32v {
    return mad(-a, b, c)
}

// The sign bit of an integer lane moved onto a float: the lane's bit `bit` becomes the sign (the gradient tables flip signs this way)
signOf :: #force_inline proc "contextless" (hash: I32v, bit: u32) -> I32v {
    return simd.shl(hash, U32v(31 - bit))
}

xorSign :: #force_inline proc "contextless" (value: F32v, sign: I32v) -> F32v {
    return transmute(F32v)(transmute(I32v)value ~ sign)
}

// The lanes where `mask`'s high bit is set take `a`, the others `b`
selectHighBit :: #force_inline proc "contextless" (mask: I32v, a, b: F32v) -> F32v {
    return simd.select(simd.lanes_lt(mask, I32v(0)), a, b)
}

floorToInt :: #force_inline proc "contextless" (v: F32v) -> I32v {
    return cast(I32v)simd.floor(v)
}

lerp :: #force_inline proc "contextless" (a, b, t: F32v) -> F32v {
    return mad(t, b - a, a)
}

interpHermite :: #force_inline proc "contextless" (t: F32v) -> F32v {
    return t * t * nmad(t, F32v(2), F32v(3))
}

interpQuintic :: #force_inline proc "contextless" (t: F32v) -> F32v {
    return t * t * t * mad(t, mad(t, F32v(6), F32v(-15)), F32v(10))
}

// seed ^ the primed positions, mixed
hashPrimes :: #force_inline proc "contextless" (seed: I32v, primed: [$N]I32v) -> I32v {
    hash: I32v = seed
    #unroll for i in 0 ..< N { hash = hash ~ primed[i] }
    hash *= I32v(HASH_MULTIPLIER)
    return simd.shr(hash, U32v(15)) ~ hash
}

// The same without the final mix; the high bit is the best one
hashPrimesHB :: #force_inline proc "contextless" (seed: I32v, primed: [$N]I32v) -> I32v {
    hash: I32v = seed
    #unroll for i in 0 ..< N { hash = hash ~ primed[i] }
    return hash * I32v(HASH_MULTIPLIER)
}

// A hash as a float over the range of an int (value noise)
valueCoord :: #force_inline proc "contextless" (seed: I32v, primed: [$N]I32v) -> F32v {
    hash: I32v = seed
    #unroll for i in 0 ..< N { hash = hash ~ primed[i] }
    hash *= hash * I32v(HASH_MULTIPLIER)
    return cast(F32v)hash
}

// Simplex gradient dots: the generic (not table) variants of the reference, which give the same values
gradientDotPerlin2 :: #force_inline proc "contextless" (hash: I32v, fx, fy: F32v) -> F32v {
    x: F32v = xorSign(fx, signOf(hash, 0))
    y: F32v = xorSign(fy, signOf(simd.shr(hash, U32v(1)), 0))
    u: F32v = selectHighBit(simd.shl(hash, U32v(29)), y, x)
    v: F32v = selectHighBit(simd.shl(hash, U32v(29)), x, y)
    return mad(F32v(1 + ROOT2), u, v)
}

gradientDotCommon3 :: #force_inline proc "contextless" (hash: I32v, fx, fy, fz: F32v) -> F32v {
    hasha13: I32v = hash & I32v(13)
    gt7 := simd.lanes_gt(hasha13, I32v(7))
    u: F32v = simd.select(gt7, fy, fx)
    v: F32v = simd.select(simd.lanes_eq(hasha13, I32v(12)), fx, fz)
    v = simd.select(simd.lanes_lt(hasha13, I32v(2)), fy, v)
    h1: I32v = signOf(hash, 0)
    h2: I32v = signOf(simd.shr(hash, U32v(1)), 0)
    return xorSign(u, h1) + xorSign(v, h2)
}

gradientDotPerlin4 :: #force_inline proc "contextless" (hash: I32v, fx, fy, fz, fw: F32v) -> F32v {
    p: I32v = hash & I32v(3 << 3)
    a: F32v = simd.select(simd.lanes_gt(p, I32v(0)), fx, fy)
    b: F32v = selectHighBit(simd.shl(hash, U32v(27)), fy, fz)
    c: F32v = simd.select(simd.lanes_gt(p, I32v(2 << 3)), fz, fw)
    a_sign: I32v = signOf(hash, 0)
    b_sign: I32v = signOf(simd.shr(hash, U32v(1)), 0)
    c_sign: I32v = signOf(simd.shr(hash, U32v(2)), 0)
    return xorSign(a, a_sign) + xorSign(b, b_sign) + xorSign(c, c_sign)
}

// Per lane functions that have no SIMD instruction
perLane :: proc "contextless" (v: F32v, f: proc "contextless" (x: f32) -> f32) -> F32v {
    a: [LANES]f32 = simd.to_array(v)
    for i in 0 ..< LANES { a[i] = f(a[i]) }
    return simd.from_array(a)
}

sinv :: proc "contextless" (v: F32v) -> F32v {
    return perLane(v, proc "contextless" (x: f32) -> f32 { return math.sin(x) })
}

cosv :: proc "contextless" (v: F32v) -> F32v {
    return perLane(v, proc "contextless" (x: f32) -> f32 { return math.cos(x) })
}

// value <= 0 gives 0 like the reference (0 to a positive power)
powv :: proc "contextless" (value, power: F32v) -> F32v {
    a: [LANES]f32 = simd.to_array(value)
    b: [LANES]f32 = simd.to_array(power)
    for i in 0 ..< LANES { a[i] = math.pow(a[i], b[i]) if a[i] > 0 else 0 }
    return simd.from_array(a)
}

// A float from its bits and the other way
bitsToFloat :: #force_inline proc "contextless" (v: I32v) -> F32v {
    return transmute(F32v)v
}

absv :: #force_inline proc "contextless" (v: F32v) -> F32v {
    return simd.abs(v)
}

// The reference converts floats to ints by rounding to nearest (even)
nearestToInt :: #force_inline proc "contextless" (v: F32v) -> I32v {
    return cast(I32v)simd.nearest(v)
}

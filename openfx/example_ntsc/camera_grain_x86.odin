#+build amd64
package ntsc

import "core:simd"
import su "../../simd_dispatch"

// The wide kernel of `grainNoise` (the numbers of the sequence of SplitMix four samples at a time); the other targets have `camera_grain_other.odin`, which makes none

grainWideUsable :: proc() -> bool {
    return su.LevelUsable(.AVX2, su.CpuLevel())
}

grainNoiseWide :: proc(state: u64, out: []f32) -> int {
    if !grainWideUsable() { return 0 }
    return grainNoiseAvx2(state, out)
}

// SplitMix steps its state by a constant, so the number n of a row is the mix of `state + n * gamma`: four samples (eight numbers) are mixed at once on 64 bit lanes, and every number is made the
// way the scalar loop makes it (the 53 bit integer is exact as a double, the sum and the scale are the same operations in the same order), so the grain is bit for bit the same. Returns how many
// samples it made (a multiple of four); the scalar loop does the rest.
@(private="file", enable_target_feature = su.FEATURES_AVX2)
grainNoiseAvx2 :: proc "contextless" (state: u64, out: []f32) -> int {
    U :: #simd[4]u64
    F :: #simd[4]f64
    mix :: #force_inline proc "contextless" (s: U) -> U {
        z: U = s
        z = (z ~ simd.shr(z, U(30))) * U(0xBF58476D1CE4E5B9)
        z = (z ~ simd.shr(z, U(27))) * U(0x94D049BB133111EB)
        return z ~ simd.shr(z, U(31))
    }
    unit :: #force_inline proc "contextless" (z: U) -> F {
        v: U = simd.shr(z, U(11))
        // the 53 bit integer as a double: the high 21 bits and the low 32 bits each through the exponent of 2^52 (exact), then added (exact, the whole is under 2^53)
        low: F = transmute(F)((v & U(0xFFFFFFFF)) | U(0x4330000000000000)) - F(4503599627370496.0)
        high: F = transmute(F)(simd.shr(v, U(32)) | U(0x4330000000000000)) - F(4503599627370496.0)
        return (high * F(4294967296.0) + low) * F(1.0 / 9007199254740992.0)
    }
    count: int = len(out) / 4 * 4
    offset: U = {1, 3, 5, 7}                     // the numbers 2x + 1 of the first of each pair, for x = 0 .. 3
    gamma: U = U(SPLIT_GAMMA)
    step: U = U(8) * gamma
    first: U = U(state) + offset * gamma
    second: U = first + gamma
    for x := 0; x < count; x += 4 {
        a: F = unit(mix(first))
        b: F = unit(mix(second))
        r: F = a + b - F(1)
        // narrowed to a float and scaled like the scalar loop
        f: #simd[4]f32 = cast(#simd[4]f32)r
        scale: #simd[4]f32 = 2.449
        f = f * scale
        out[x], out[x + 1], out[x + 2], out[x + 3] = simd.extract(f, 0), simd.extract(f, 1), simd.extract(f, 2), simd.extract(f, 3)
        first += step
        second += step
    }
    return count
}

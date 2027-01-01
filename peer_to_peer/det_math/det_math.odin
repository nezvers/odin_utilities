// Deterministic f32 math for simulations that every client runs on its own from the same inputs. Odin's `core:math` is two kinds: `sin`, `cos`, `pow` and `exp` are
// LLVM intrinsics that call the platform's math library (different bits on Windows and Linux, peer_to_peer/SIMULATION_SYNC.md), while `sincos`, `atan2`, `atan`, `ln`
// are written in Odin (Cephes, FreeBSD) with only + - * / and give the same bits everywhere. So for a simulation: use `math.sincos`, `math.atan2`, `math.ln`,
// `math.sqrt` (IEEE exact) and these two, which Odin does not have in a form that is the same everywhere. `core:math/fixed` has fixed point + - * / but no trig, exp or ln:
// not needed while f32 arithmetic is bit identical (peer_to_peer/float_check). `test_device_det_math_gives_the_pinned_bits` hashes all of them, so a change in the standard library shows.
// Limits: accuracy about 1e-5, inputs are clamped instead of producing NaN or infinity (a simulation must never see them).
package det_math

import "core:math"

@(private) LN2_HI :: f32(0.693359375)
@(private) LN2_LO :: f32(-2.12194440e-4)
@(private) LOG2_E :: f32(1.44269504088896340736)

// e to the x; x is clamped to [-87, 88] (the f32 range), the result is never 0, infinity or NaN
DetExp :: proc "contextless" (x: f32) -> f32 {
    v: f32 = clamp(x, -87, 88)
    scaled: f32 = v * LOG2_E
    k: i32 = i32(scaled + (0.5 if scaled >= 0 else -0.5))
    kf: f32 = f32(k)
    r: f32 = (v - kf * LN2_HI) - kf * LN2_LO
    // |r| <= 0.35: the first term left out is below 6e-9
    p: f32 = 1 + r * (1 + r * (0.5 + r * (1.0 / 6 + r * (1.0 / 24 + r * (1.0 / 120 + r * (1.0 / 720 + r * (1.0 / 5040)))))))
    // 2 to the k, built from its bits: the exponent field is k + 127 (k is -126 .. 127 here)
    return p * transmute(f32)(u32(k + 127) << 23)
}

// a to the power b for a > 0 (exp(b * ln a), the ln of core:math); a <= 0 gives 0. About 1e-5 relative error for results of ordinary size.
DetPow :: proc "contextless" (a: f32, b: f32) -> f32 {
    if a <= 0 { return 0 }
    return DetExp(b * math.ln(a))
}

// The hash of the results over fixed inputs: the same number on every target, which a test of each target compares with GOLDEN_HASH
DetMathHash :: proc() -> u64 {
    hash: u64 = 0xcbf29ce484222325
    mix :: proc "contextless" (hash: ^u64, value: f32) {
        hash^ = (hash^ ~ u64(transmute(u32)value)) * 0x100000001b3
    }
    for i in 0 ..< 4000 {
        // inputs from integers by exact arithmetic only
        x: f32 = (f32(i) - 2000) * 0.0173
        y: f32 = (f32(i % 97) - 48) * 0.37
        sin, cos := math.sincos(x * 3)
        mix(&hash, sin)
        mix(&hash, cos)
        mix(&hash, math.atan2(y, x))
        mix(&hash, DetExp(x * 0.04))
        mix(&hash, math.ln(abs(x) + 0.001))
        mix(&hash, DetPow(abs(x) + 0.01, y * 0.1))
    }
    return hash
}

// Written by the first run on Windows; equal on Linux x86_64 (and everywhere else the test is run)
GOLDEN_HASH :: u64(0x77154b958d7b0cef)

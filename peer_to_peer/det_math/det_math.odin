// Deterministic f32 math for simulations that every client runs on its own from the same inputs. `core:math` calls the platform's math library: sin, cos and pow gave
// different bits on Windows and Linux (peer_to_peer/SIMULATION_SYNC.md). These procs use only + - * / , comparisons and integer conversion, which are IEEE exact on every
// target (checked by peer_to_peer/float_check), so the same input gives the same bits everywhere. No fused multiply-add may be introduced: Odin does not contract a*b+c.
// Limits: accuracy about 1e-6 (f32), inputs are clamped instead of producing NaN or infinity (a simulation must never see them), sin and cos lose precision past |x| 1e4.
package det_math

import "core:math"
import "core:testing"

PI      :: f32(3.14159265358979323846)
HALF_PI :: f32(1.57079632679489661923)

// pi/2 split into three parts, so that k * part is exact for a small k and the subtraction keeps its precision (Cody-Waite)
@(private) PIO2_A :: f32(1.5703125)
@(private) PIO2_B :: f32(4.837512969970703125e-4)
@(private) PIO2_C :: f32(7.54978995489188216e-8)
@(private) LN2_HI :: f32(0.693359375)
@(private) LN2_LO :: f32(-2.12194440e-4)
@(private) LOG2_E :: f32(1.44269504088896340736)

// sin and cos of x in radians, one reduction for both
DetSinCos :: proc "contextless" (x: f32) -> (s: f32, c: f32) {
    v: f32 = clamp(x, -10000, 10000)
    scaled: f32 = v * (2 / PI)
    // round half away from zero with a truncating conversion: the same on every target
    k: i32 = i32(scaled + (0.5 if scaled >= 0 else -0.5))
    kf: f32 = f32(k)
    r: f32 = ((v - kf * PIO2_A) - kf * PIO2_B) - kf * PIO2_C
    r2: f32 = r * r
    // |r| <= pi/4: the terms left out are below 2e-9
    sin_r: f32 = r * (1 + r2 * (-1.0 / 6 + r2 * (1.0 / 120 + r2 * (-1.0 / 5040 + r2 * (1.0 / 362880)))))
    cos_r: f32 = 1 + r2 * (-0.5 + r2 * (1.0 / 24 + r2 * (-1.0 / 720 + r2 * (1.0 / 40320 + r2 * (-1.0 / 3628800)))))
    switch k & 3 {
    case 0: return sin_r, cos_r
    case 1: return cos_r, -sin_r
    case 2: return -sin_r, -cos_r
    }
    return -cos_r, sin_r
}

DetSin :: proc "contextless" (x: f32) -> f32 {
    s, _ := DetSinCos(x)
    return s
}

DetCos :: proc "contextless" (x: f32) -> f32 {
    _, c := DetSinCos(x)
    return c
}

// The angle of the vector (x, y) in (-pi, pi], like atan2; (0, 0) gives 0
DetAtan2 :: proc "contextless" (y: f32, x: f32) -> f32 {
    ax: f32 = abs(x)
    ay: f32 = abs(y)
    if ax == 0 && ay == 0 { return 0 }
    // the ratio into [0, 1]
    swap: bool = ay > ax
    t: f32 = ax / ay if swap else ay / ax
    // then below tan(pi/8), where a short series is enough
    shift: bool = t > 0.41421356
    u: f32 = (t - 1) / (t + 1) if shift else t
    u2: f32 = u * u
    a: f32 = u * (1 + u2 * (-1.0 / 3 + u2 * (1.0 / 5 + u2 * (-1.0 / 7 + u2 * (1.0 / 9 + u2 * (-1.0 / 11 + u2 * (1.0 / 13 + u2 * (-1.0 / 15))))))))
    if shift { a += PI / 4 }
    if swap { a = HALF_PI - a }
    if x < 0 { a = PI - a }
    return -a if y < 0 else a
}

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

// The natural logarithm; x <= 0 gives -87 (the clamp of DetExp) instead of NaN or -infinity
DetLn :: proc "contextless" (x: f32) -> f32 {
    if x <= 1.17549435e-38 { return -87 }
    bits: u32 = transmute(u32)x
    e: i32 = i32((bits >> 23) & 255) - 127
    // the mantissa as a number in [1, 2)
    m: f32 = transmute(f32)((bits & 0x007FFFFF) | 0x3F800000)
    // into [0.707, 1.414], so that the series below converges fast
    if m > 1.41421356 {
        m *= 0.5
        e += 1
    }
    s: f32 = (m - 1) / (m + 1)
    s2: f32 = s * s
    ln_m: f32 = 2 * s * (1 + s2 * (1.0 / 3 + s2 * (1.0 / 5 + s2 * (1.0 / 7 + s2 * (1.0 / 9)))))
    ef: f32 = f32(e)
    return ef * LN2_HI + (ln_m + ef * LN2_LO)
}

// a to the power b for a > 0 (exp(b * ln a)); a <= 0 gives 0. About 1e-5 relative error for results of ordinary size.
DetPow :: proc "contextless" (a: f32, b: f32) -> f32 {
    if a <= 0 { return 0 }
    return DetExp(b * DetLn(a))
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
        mix(&hash, DetSin(x))
        mix(&hash, DetCos(x * 3))
        mix(&hash, DetAtan2(y, x))
        mix(&hash, DetExp(x * 0.04))
        mix(&hash, DetLn(abs(x) + 0.001))
        mix(&hash, DetPow(abs(x) + 0.01, y * 0.1))
    }
    return hash
}

// Written by the first run on Windows; equal on Linux x86_64 (and everywhere else the test is run)
GOLDEN_HASH :: u64(0x4f64186d13194145)

@(test)
DetMathAccuracyTest :: proc(t: ^testing.T) {
    worst_sin: f64
    worst_atan: f64
    worst_exp: f64
    worst_ln: f64
    worst_pow: f64
    for i in -20000 ..= 20000 {
        x: f32 = f32(i) * 0.0031
        worst_sin = max(worst_sin, abs(f64(DetSin(x)) - math.sin(f64(x))), abs(f64(DetCos(x)) - math.cos(f64(x))))
        y: f32 = f32(i % 101 - 50) * 0.13
        worst_atan = max(worst_atan, abs(f64(DetAtan2(y, x)) - math.atan2(f64(y), f64(x))))
        e: f32 = f32(i) * 0.0043
        worst_exp = max(worst_exp, abs(f64(DetExp(e)) / math.exp(f64(e)) - 1))
        l: f32 = abs(f32(i)) * 0.37 + 0.001
        worst_ln = max(worst_ln, abs(f64(DetLn(l)) - math.ln(f64(l))))
        p: f32 = abs(f32(i)) * 0.001 + 0.01
        q: f32 = f32(i % 41 - 20) * 0.07
        worst_pow = max(worst_pow, abs(f64(DetPow(p, q)) / math.pow(f64(p), f64(q)) - 1))
    }
    testing.expectf(t, worst_sin < 2e-6, "sin/cos error %g", worst_sin)
    testing.expectf(t, worst_atan < 2e-6, "atan2 error %g", worst_atan)
    testing.expectf(t, worst_exp < 1e-5, "exp relative error %g", worst_exp)
    testing.expectf(t, worst_ln < 2e-6, "ln error %g", worst_ln)
    testing.expectf(t, worst_pow < 1e-4, "pow relative error %g", worst_pow)
}

@(test)
DetMathEdgeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, DetAtan2(0, 0), 0)
    testing.expect_value(t, DetAtan2(1, 0), HALF_PI)
    testing.expect_value(t, DetLn(0), -87)
    testing.expect_value(t, DetLn(-5), -87)
    testing.expect_value(t, DetPow(0, 2), 0)
    testing.expect(t, DetExp(1000) > 1e37 && DetExp(1000) < 3e38, "clamped high")
    testing.expect(t, DetExp(-1000) > 0, "clamped low is not zero")
    s, c := DetSinCos(1e9)
    testing.expect(t, abs(s * s + c * c - 1) < 1e-4, "huge input stays on the circle")
}

@(test)
DetMathGoldenTest :: proc(t: ^testing.T) {
    hash: u64 = DetMathHash()
    if GOLDEN_HASH == 0 {
        testing.expectf(t, false, "set GOLDEN_HASH :: u64(0x%x)", hash)
        return
    }
    testing.expectf(t, hash == GOLDEN_HASH, "hash 0x%x, golden 0x%x: the math differs on this target", hash, GOLDEN_HASH)
}

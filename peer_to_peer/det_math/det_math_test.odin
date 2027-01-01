#+build !js
package det_math

import "core:math"
import "core:testing"

// Tests of the file of the same name: apart because core:testing does not build for js (the package is also built in a browser)

@(test)
DetMathAccuracyTest :: proc(t: ^testing.T) {
    worst_exp: f64
    worst_pow: f64
    worst_std: f64
    for i in -20000 ..= 20000 {
        e: f32 = f32(i) * 0.0043
        worst_exp = max(worst_exp, abs(f64(DetExp(e)) / math.exp(f64(e)) - 1))
        p: f32 = abs(f32(i)) * 0.001 + 0.01
        q: f32 = f32(i % 41 - 20) * 0.07
        worst_pow = max(worst_pow, abs(f64(DetPow(p, q)) / math.pow(f64(p), f64(q)) - 1))
        // the Odin written functions are the ones a simulation uses: sane over the whole range
        x: f32 = f32(i) * 0.0031
        s, c := math.sincos(x)
        worst_std = max(worst_std, abs(f64(s) - math.sin(f64(x))), abs(f64(c) - math.cos(f64(x))), abs(f64(math.ln(p)) - math.ln(f64(p))))
    }
    testing.expectf(t, worst_exp < 1e-5, "exp relative error %g", worst_exp)
    testing.expectf(t, worst_pow < 1e-4, "pow relative error %g", worst_pow)
    testing.expectf(t, worst_std < 1e-6, "sincos/ln error %g", worst_std)
}

@(test)
DetMathEdgeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, DetPow(0, 2), 0)
    testing.expect_value(t, DetPow(-1, 2), 0)
    testing.expect(t, DetExp(1000) > 1e37 && DetExp(1000) < 3e38, "clamped high")
    testing.expect(t, DetExp(-1000) > 0, "clamped low is not zero")
    testing.expect(t, DetPow(2, 1000) < 3e38, "pow never reaches infinity")
}

@(test)
test_device_det_math_gives_the_pinned_bits :: proc(t: ^testing.T) {
    hash: u64 = DetMathHash()
    if GOLDEN_HASH == 0 {
        testing.expectf(t, false, "set GOLDEN_HASH :: u64(0x%x)", hash)
        return
    }
    testing.expectf(t, hash == GOLDEN_HASH, "hash 0x%x, golden 0x%x: the math differs on this target", hash, GOLDEN_HASH)
}

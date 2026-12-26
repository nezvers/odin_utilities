package float_check

// Does the same float arithmetic give the same bits on every machine and build setting we ship? A synchronised simulation (SIMULATION_SYNC.md) that
// uses f32 needs "yes". Each group below runs a fixed input through one family of operations and hashes the result bits; a run prints one line per
// group, and two machines agree when every line is equal. The inputs come from an integer generator, so nothing here depends on a library for them.

import "core:fmt"
import "core:math"
import "core:testing"

FLOAT_GROUPS :: 5 + 11 + 6

FloatGroup :: struct {
    name: string,
    hash: u64,
}

// FNV-1a over the bits of every result.
@(private)
Mix :: proc(hash: ^u64, bits: u64) {
    value: u64 = bits
    for _ in 0 ..< 8 {
        hash^ = (hash^ ~ (value & 0xff)) * 0x100000001b3
        value >>= 8
    }
}

@(private)
Next :: proc(state: ^u64) -> u64 {
    state^ = state^ * 6364136223846793005 + 1442695040888963407
    return state^ >> 33
}

// A float in about [-8, 8) with a full mantissa.
@(private)
Pick32 :: proc(state: ^u64) -> f32 {
    return f32(i32(Next(state) & 0xffffff) - 0x800000) / f32(1 << 20)
}

@(private)
Pick64 :: proc(state: ^u64) -> f64 {
    return f64(i64(Next(state) & 0xffffffffff) - 0x8000000000) / f64(1 << 36)
}

// Works around a compiler folding a whole chain: values go through a volatile-like barrier.
@(private)
Keep32 :: #force_no_inline proc(value: f32) -> f32 {
    return value
}

FloatChecks :: proc() -> [FLOAT_GROUPS]FloatGroup {
    result: [FLOAT_GROUPS]FloatGroup
    state: u64 = 12345

    // 1. + - * / and sqrt on f32 (what a physics step does)
    hash: u64 = 0xcbf29ce484222325
    x: f32 = 1
    for _ in 0 ..< 20000 {
        a, b, c: f32 = Pick32(&state), Pick32(&state), Pick32(&state)
        x = Keep32(x * 0.9990234 + a * b - c / (abs(b) + 1)) + math.sqrt(abs(a) + 0.25)
        if abs(x) > 1000 { x = x / 1024 }
        Mix(&hash, u64(transmute(u32)x))
    }
    result[0] = {"f32 arithmetic", hash}

    // 2. the shape a compiler may fuse into a multiply-add: a*b+c with the product used once
    hash = 0xcbf29ce484222325
    for _ in 0 ..< 20000 {
        a, b, c: f32 = Pick32(&state), Pick32(&state), Pick32(&state)
        d: f32 = a * b + c
        e: f32 = c - a * b
        Mix(&hash, u64(transmute(u32)d))
        Mix(&hash, u64(transmute(u32)e))
    }
    result[1] = {"f32 a*b+c (fusable)", hash}

    // 3. the same in f64
    hash = 0xcbf29ce484222325
    for _ in 0 ..< 20000 {
        a, b, c: f64 = Pick64(&state), Pick64(&state), Pick64(&state)
        d: f64 = a * b + c
        e: f64 = c - a * b + math.sqrt(abs(a))
        Mix(&hash, transmute(u64)d)
        Mix(&hash, transmute(u64)e)
    }
    result[2] = {"f64 arithmetic + fusable", hash}

    // 4. conversions and rounding
    hash = 0xcbf29ce484222325
    for _ in 0 ..< 20000 {
        a: f32 = Pick32(&state) * 1000
        Mix(&hash, u64(transmute(u32)math.floor(a)))
        Mix(&hash, u64(transmute(u32)math.ceil(a)))
        Mix(&hash, u64(transmute(u32)math.round(a)))
        Mix(&hash, u64(transmute(u32)math.trunc(a)))
        Mix(&hash, u64(i64(a)))
        Mix(&hash, transmute(u64)f64(a))
        Mix(&hash, u64(transmute(u32)min(a, 3.5)))
        Mix(&hash, u64(transmute(u32)clamp(a, -2, 2)))
    }
    result[3] = {"conversions, rounding, min/max", hash}

    // 5. library functions in f32, one hash each: the functions that are the system's math library differ between systems
    F32Function :: struct {
        name:   string,
        single: proc(a: f32) -> f32,
        double: proc(a, b: f32) -> f32,
    }
    f32_functions := [?]F32Function{
        {"sin", proc(a: f32) -> f32 { return math.sin(a) }, nil},
        {"cos", proc(a: f32) -> f32 { return math.cos(a) }, nil},
        {"tan", proc(a: f32) -> f32 { return math.tan(a * 0.1) }, nil},
        {"atan", proc(a: f32) -> f32 { return math.atan(a) }, nil},
        {"asin", proc(a: f32) -> f32 { return math.asin(a * 0.125) }, nil},
        {"exp", proc(a: f32) -> f32 { return math.exp(a) }, nil},
        {"ln", proc(a: f32) -> f32 { return math.ln(abs(a) + 0.001) }, nil},
        {"sqrt", proc(a: f32) -> f32 { return math.sqrt(abs(a)) }, nil},
        {"atan2", nil, proc(a, b: f32) -> f32 { return math.atan2(a, b) }},
        {"pow", nil, proc(a, b: f32) -> f32 { return math.pow(abs(a) + 0.001, b * 0.25) }},
        {"mod", nil, proc(a, b: f32) -> f32 { return math.mod(a * 10, abs(b) + 0.5) }},
    }
    for function, index in f32_functions {
        hash = 0xcbf29ce484222325
        for _ in 0 ..< 5000 {
            a, b: f32 = Pick32(&state), Pick32(&state)
            value: f32 = function.single(a) if function.single != nil else function.double(a, b)
            Mix(&hash, u64(transmute(u32)value))
        }
        result[5 + index] = {fmt.tprintf("f32 %s", function.name), hash}
    }

    // 6. the same in f64
    F64Function :: struct {
        name:   string,
        single: proc(a: f64) -> f64,
        double: proc(a, b: f64) -> f64,
    }
    f64_functions := [?]F64Function{
        {"sin", proc(a: f64) -> f64 { return math.sin(a) }, nil},
        {"cos", proc(a: f64) -> f64 { return math.cos(a) }, nil},
        {"exp", proc(a: f64) -> f64 { return math.exp(a) }, nil},
        {"ln", proc(a: f64) -> f64 { return math.ln(abs(a) + 0.001) }, nil},
        {"atan2", nil, proc(a, b: f64) -> f64 { return math.atan2(a, b) }},
        {"pow", nil, proc(a, b: f64) -> f64 { return math.pow(abs(a) + 0.001, b * 0.25) }},
    }
    for function, index in f64_functions {
        hash = 0xcbf29ce484222325
        for _ in 0 ..< 5000 {
            a, b: f64 = Pick64(&state), Pick64(&state)
            value: f64 = function.single(a) if function.single != nil else function.double(a, b)
            Mix(&hash, transmute(u64)value)
        }
        result[5 + len(f32_functions) + index] = {fmt.tprintf("f64 %s", function.name), hash}
    }

    // 7. a vector step: normalise, dot, cross, a rotation (what movement code does)
    hash = 0xcbf29ce484222325
    px, py, pz: f32 = 1, 0, 0
    for _ in 0 ..< 20000 {
        ax, ay, az: f32 = Pick32(&state), Pick32(&state), Pick32(&state)
        length: f32 = math.sqrt(ax * ax + ay * ay + az * az) + 0.001
        ax, ay, az = ax / length, ay / length, az / length
        dot: f32 = px * ax + py * ay + pz * az
        cx, cy, cz: f32 = py * az - pz * ay, pz * ax - px * az, px * ay - py * ax
        px, py, pz = px + (ax - px) * 0.01 + cx * 0.001, py + (ay - py) * 0.01 + cy * 0.001, pz + (az - pz) * 0.01 + cz * 0.001
        Mix(&hash, u64(transmute(u32)dot))
        Mix(&hash, u64(transmute(u32)px))
        Mix(&hash, u64(transmute(u32)py))
        Mix(&hash, u64(transmute(u32)pz))
    }
    result[4] = {"f32 vector step", hash}
    return result
}

@(test)
FloatCheckTest :: proc(t: ^testing.T) {
    groups := FloatChecks()
    again := FloatChecks()
    for group, index in groups {
        fmt.printfln("FLOAT %-40s %016x", group.name, group.hash)
        testing.expect(t, group.hash == again[index].hash, "the same run twice gives the same bits")
    }
}

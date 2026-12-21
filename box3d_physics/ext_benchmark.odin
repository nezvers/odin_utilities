package box3d_odin

// A random generator whose seed the caller owns. random.odin keeps one private global that the host resets for every sample; the benchmarks
// of shared/benchmarks.c set `g_randomSeed` themselves (and the SAT benchmark saves and restores it), which needs a seed that can be set and read.
// Same XorShift32 and the same mappings as random.odin and shared/utils.h, so the numbers match the C++ samples.

import "core:math"
import b3 "vendor:box3d"

Rng :: struct {
    seed: u32,
}

RngInit :: proc "contextless" (seed: u32 = RAND_SEED) -> Rng {
    return {seed = seed}
}

// Value in range [0, RAND_LIMIT]
RngInt :: proc "contextless" (rng: ^Rng) -> i32 {
    x: u32 = rng.seed
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    rng.seed = x
    return i32(x % (RAND_LIMIT + 1))
}

// Random integer in range [low, high]
RngIntRange :: proc "contextless" (rng: ^Rng, low: i32, high: i32) -> i32 {
    return low + RngInt(rng) % (high - low + 1)
}

// Random number in range [low, high]
RngFloatRange :: proc "contextless" (rng: ^Rng, low: f32, high: f32) -> f32 {
    r: f32 = f32(RngInt(rng) & RAND_LIMIT)
    r /= RAND_LIMIT
    return (high - low) * r + low
}

RngVec3 :: proc "contextless" (rng: ^Rng, low: Vec3, high: Vec3) -> Vec3 {
    x: f32 = RngFloatRange(rng, low.x, high.x)
    y: f32 = RngFloatRange(rng, low.y, high.y)
    z: f32 = RngFloatRange(rng, low.z, high.z)
    return {x, y, z}
}

RngVec3Uniform :: proc "contextless" (rng: ^Rng, low: f32, high: f32) -> Vec3 {
    x: f32 = RngFloatRange(rng, low, high)
    y: f32 = RngFloatRange(rng, low, high)
    z: f32 = RngFloatRange(rng, low, high)
    return {x, y, z}
}

// Shoemake's uniform random rotation, the same as RandomQuat
RngQuat :: proc "contextless" (rng: ^Rng) -> b3.Quat {
    u1: f32 = RngFloatRange(rng, 0, 1)
    u2: f32 = RngFloatRange(rng, 0, 2 * b3.PI)
    u3: f32 = RngFloatRange(rng, 0, 2 * b3.PI)
    sqrt_1_minus_u1: f32 = math.sqrt(1 - u1)
    sqrt_u1: f32 = math.sqrt(u1)
    cs2: b3.CosSin = b3.ComputeCosSin(u2)
    cs3: b3.CosSin = b3.ComputeCosSin(u3)
    return quaternion(x = sqrt_1_minus_u1 * cs2.sine, y = sqrt_1_minus_u1 * cs2.cosine, z = sqrt_u1 * cs3.sine, w = sqrt_u1 * cs3.cosine)
}

package box3d_odin

import "core:math"
import b3 "vendor:box3d"

// Deterministic random numbers for the samples, same generator as the C++ samples (shared/utils.h)

RAND_LIMIT :: 32767
RAND_SEED :: 12345

@(private="file")
random_seed: u32 = RAND_SEED

// The generator state is a global like g_randomSeed of the C++ samples: samples that seed it save and restore it with these
RandomSetSeed :: proc(seed: u32) {
    random_seed = seed
}

RandomGetSeed :: proc() -> u32 {
    return random_seed
}

RandomReset :: proc() {
    random_seed = RAND_SEED
}

// XorShift32, value in range [0, RAND_LIMIT]
RandomInt :: proc() -> i32 {
    x: u32 = random_seed
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    random_seed = x
    return i32(x % (RAND_LIMIT + 1))
}

// Random integer in range [low, high]
RandomIntRange :: proc(low: i32, high: i32) -> i32 {
    return low + RandomInt() % (high - low + 1)
}

// Random number in range [-1, 1]
RandomFloat :: proc() -> f32 {
    r: f32 = f32(RandomInt() & RAND_LIMIT)
    r /= RAND_LIMIT
    return 2 * r - 1
}

// Random number in range [low, high]
RandomFloatRange :: proc(low: f32, high: f32) -> f32 {
    r: f32 = f32(RandomInt() & RAND_LIMIT)
    r /= RAND_LIMIT
    return (high - low) * r + low
}

// Random vector with coordinates in range [low, high]
RandomVec3 :: proc(low: Vec3, high: Vec3) -> Vec3 {
    x: f32 = RandomFloatRange(low.x, high.x)
    y: f32 = RandomFloatRange(low.y, high.y)
    z: f32 = RandomFloatRange(low.z, high.z)
    return {x, y, z}
}

RandomVec3Uniform :: proc(low: f32, high: f32) -> Vec3 {
    x: f32 = RandomFloatRange(low, high)
    y: f32 = RandomFloatRange(low, high)
    z: f32 = RandomFloatRange(low, high)
    return {x, y, z}
}

// Shoemake's uniform random rotation (Graphics Gems III), as in shared/utils.h
RandomQuat :: proc() -> b3.Quat {
    u1: f32 = RandomFloatRange(0, 1)
    u2: f32 = RandomFloatRange(0, 2 * b3.PI)
    u3: f32 = RandomFloatRange(0, 2 * b3.PI)
    sqrt_1_minus_u1: f32 = math.sqrt(1 - u1)
    sqrt_u1: f32 = math.sqrt(u1)
    cs2: b3.CosSin = b3.ComputeCosSin(u2)
    cs3: b3.CosSin = b3.ComputeCosSin(u3)
    return quaternion(x = sqrt_1_minus_u1 * cs2.sine, y = sqrt_1_minus_u1 * cs2.cosine, z = sqrt_u1 * cs3.sine, w = sqrt_u1 * cs3.cosine)
}

RandomUnitVector :: proc() -> Vec3 {
    q: b3.Quat = RandomQuat()
    return {q.x, q.y, q.z}
}

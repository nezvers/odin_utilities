// Port of box3d/shared/utils.c and utils.h: what the framework (random.odin) does not already have.
package box3d_shared

import "core:math"
import b3 "../box3d"

// The shared scenarios (determinism, stability) seed the generator themselves, and the global generator of the framework hides its seed.
// This one has the same XorShift32 and the same mapping, with its state in the caller's hands (the equivalent of g_randomSeed).
Rng :: struct {
    seed: u32,
}

RNG_LIMIT :: 32767

// Random integer in range [0, RNG_LIMIT]
RngInt :: proc(rng: ^Rng) -> i32 {
    x: u32 = rng.seed
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    rng.seed = x
    return i32(x % (RNG_LIMIT + 1))
}

// Random number in range [low, high]
RngFloatRange :: proc(rng: ^Rng, low: f32, high: f32) -> f32 {
    r: f32 = f32(RngInt(rng) & RNG_LIMIT)
    r /= RNG_LIMIT
    return (high - low) * r + low
}

RngVec3Uniform :: proc(rng: ^Rng, low: f32, high: f32) -> b3.Vec3 {
    x: f32 = RngFloatRange(rng, low, high)
    y: f32 = RngFloatRange(rng, low, high)
    z: f32 = RngFloatRange(rng, low, high)
    return {x, y, z}
}

// Random world position with coordinates in range [low, high]
RngPos :: proc(rng: ^Rng, low: b3.Vec3, high: b3.Vec3) -> b3.Pos {
    x: f32 = RngFloatRange(rng, low.x, high.x)
    y: f32 = RngFloatRange(rng, low.y, high.y)
    z: f32 = RngFloatRange(rng, low.z, high.z)
    return {x, y, z}
}

// Shoemake's uniform random rotation (Graphics Gems III)
RngQuat :: proc(rng: ^Rng) -> b3.Quat {
    u1: f32 = RngFloatRange(rng, 0, 1)
    u2: f32 = RngFloatRange(rng, 0, 2 * b3.PI)
    u3: f32 = RngFloatRange(rng, 0, 2 * b3.PI)
    sqrt_1_minus_u1: f32 = math.sqrt(1 - u1)
    sqrt_u1: f32 = math.sqrt(u1)
    cs2: b3.CosSin = b3.ComputeCosSin(u2)
    cs3: b3.CosSin = b3.ComputeCosSin(u3)
    return quaternion(x = sqrt_1_minus_u1 * cs2.sine, y = sqrt_1_minus_u1 * cs2.cosine, z = sqrt_u1 * cs3.sine, w = sqrt_u1 * cs3.cosine)
}

RngUnitVector :: proc(rng: ^Rng) -> b3.Vec3 {
    q: b3.Quat = RngQuat(rng)
    return q.xyz
}

// The hash of the sleeping state: Box3D's own hash over the bytes of a value
HashBytes :: proc(hash: u32, value: ^$T) -> u32 {
    return b3.Hash(hash, cast([^]u8)value, i32(size_of(T)))
}

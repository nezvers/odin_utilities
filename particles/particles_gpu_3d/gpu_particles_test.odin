#+build !js
package gpu_particles

// Tests of gpu_particles.odin (a file of their own: the package builds for the web, where core:testing does not).

import "core:fmt"
import "core:math"
import "core:mem"
import "core:slice"
import "core:testing"

ATLAS :: [2]f32{256, 64}

@(private = "file")
spark :: proc() -> SpawnParams {
    return {
        shape = .POINT, direction = {0, 1, 0}, spread = 0.3, speed = {2, 4}, lifetime = {1, 1},
        color_start = {{1, 1, 1, 1}, {1, 1, 1, 1}}, color_end = {{1, 0, 0, 0}, {1, 0, 0, 0}}, size_start = {0.5, 0.5},
        sprite = {rect = {0, 0, 32, 32}, frame_count = 4, columns = 4},
    }
}

// The shaders read the particle texel by texel: the fields must sit where they say.
@(test)
LayoutTest :: proc(t: ^testing.T) {
    testing.expect_value(t, offset_of(GpuParticle, spawn_time), 12)
    testing.expect_value(t, offset_of(GpuParticle, velocity), 16)
    testing.expect_value(t, offset_of(GpuParticle, lifetime), 28)
    testing.expect_value(t, offset_of(GpuParticle, acceleration), 32)
    testing.expect_value(t, offset_of(GpuParticle, drag), 44)
    testing.expect_value(t, offset_of(GpuParticle, color_start), 48)
    testing.expect_value(t, offset_of(GpuParticle, color_end), 64)
    testing.expect_value(t, offset_of(GpuParticle, size_start), 80)
    testing.expect_value(t, offset_of(GpuParticle, frame_rect), 96)
    testing.expect_value(t, offset_of(GpuParticle, frame_count), 112)
    testing.expect_value(t, offset_of(GpuParticle, flags), 124)
}

// The closed form motion against small steps of the equation it solves (dv/dt = a - drag * v).
@(test)
MotionTest :: proc(t: ^testing.T) {
    for drag in ([]f32{0, 0.8, 3}) {
        p: GpuParticle = {position = {1, 2, 3}, velocity = {4, 5, -1}, acceleration = {0, -9.8, 1}, drag = drag, lifetime = 10, size_start = 1, size_end = 1}
        // in f64: 20 000 steps of f32 drift by more than what is tested
        position: [3]f64 = {1, 2, 3}
        velocity: [3]f64 = {4, 5, -1}
        acceleration: [3]f64 = {0, -9.8, 1}
        k: f64 = f64(drag)
        STEP :: 1e-4
        for _ in 0 ..< 20000 {
            velocity += (acceleration - velocity * k) * STEP * 0.5
            position += velocity * STEP
            velocity += (acceleration - velocity * k) * STEP * 0.5
        }
        state: ParticleState = ParticleEvaluate(p, 2)
        testing.expect(t, state.alive)
        for k in 0 ..< 3 {
            testing.expectf(t, abs(f64(state.position[k]) - position[k]) < 1e-3, "drag %v axis %d: %v against %v", drag, k, state.position[k], position[k])
            testing.expectf(t, abs(f64(state.velocity[k]) - velocity[k]) < 1e-3, "drag %v axis %d velocity", drag, k)
        }
    }
}

// Colour and size are linear over the life; before the spawn and from the end of the life it is dead.
@(test)
LookOverLifeTest :: proc(t: ^testing.T) {
    p: GpuParticle = {spawn_time = 1, lifetime = 2, color_start = {1, 1, 1, 1}, color_end = {0, 0.5, 1, 0}, size_start = 2, size_end = 4, rotation = 1, spin = 0.5}
    testing.expect(t, !ParticleEvaluate(p, 0.5).alive, "not born yet")
    testing.expect(t, !ParticleEvaluate(p, 3).alive, "the end of the life is dead")
    mid: ParticleState = ParticleEvaluate(p, 2)
    testing.expect_value(t, mid.t, 0.5)
    testing.expect_value(t, mid.color, [4]f32{0.5, 0.75, 1, 0.5})
    testing.expect_value(t, mid.size, 3)
    testing.expect_value(t, mid.rotation, 1.5)
}

// Frames: spread over the life, or looping at a rate; frame n is n columns on, wrapping into the next row.
@(test)
FramesTest :: proc(t: ^testing.T) {
    rect: [4]f32 = SpriteUv(ATLAS, {32, 0, 32, 32})
    testing.expect_value(t, rect, [4]f32{0.125, 0, 0.125, 0.5})
    p: GpuParticle = {lifetime = 1, frame_rect = rect, frame_count = 4, frame_columns = 2}
    testing.expect_value(t, ParticleEvaluate(p, 0.1).frame, 0)
    testing.expect_value(t, ParticleEvaluate(p, 0.3).frame, 1)
    last: ParticleState = ParticleEvaluate(p, 0.99)
    testing.expect_value(t, last.frame, 3)
    testing.expect_value(t, last.uv, [4]f32{0.25, 0.5, 0.125, 0.5})
    p.frame_rate, p.lifetime = 10, 5
    testing.expect_value(t, ParticleEvaluate(p, 0.45).frame, 0)
    testing.expect_value(t, ParticleEvaluate(p, 0.65).frame, 2)  // floor(6.5) = 6, 6 mod 4
}

// A ring that is full refuses (or replaces the oldest), and takes particles again once its slots died.
@(test)
RingTest :: proc(t: ^testing.T) {
    buffer: [8]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    params: SpawnParams = spark()
    params.lifetime = {10, 10}
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 5).count, 5)
    ParticleSystemUpdate(&s, 0.1)
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 5).count, 3)
    testing.expect_value(t, s.refused, 2)
    testing.expect_value(t, ParticleSystemAlive(&s), 8)
    testing.expect_value(t, ParticleSystemDrawCount(&s), 8)
    ParticleSystemUpdate(&s, 10)
    testing.expect_value(t, ParticleSystemAlive(&s), 0)
    testing.expect_value(t, ParticleSystemDrawCount(&s), 0, )
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 3).count, 3)

    ParticleSystemInit(&s, buffer[:], ATLAS, when_full = .REPLACE_OLDEST)
    _ = ParticleSystemSpawn(&s, params, 8)
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 3).count, 3)
    testing.expect_value(t, s.replaced, 3)
    testing.expect_value(t, ParticleSystemAlive(&s), 8)
}

// What a frame uploads: only the slots written, as one run or two when the ring wrapped.
@(test)
DirtyTest :: proc(t: ^testing.T) {
    buffer: [8]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    _ = ParticleSystemSpawn(&s, spark(), 6)
    runs, count := ParticleSystemDirty(&s)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, runs[0], [2]int{0, 6})
    testing.expect_value(t, ParticleSystemDirtyBytes(&s), 6 * PARTICLE_BYTES)
    ParticleSystemClean(&s)
    _, count = ParticleSystemDirty(&s)
    testing.expect_value(t, count, 0)
    ParticleSystemUpdate(&s, 2)              // all dead, the ring goes on from slot 6
    _ = ParticleSystemSpawn(&s, spark(), 4)
    runs, count = ParticleSystemDirty(&s)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, runs[0], [2]int{6, 2})
    testing.expect_value(t, runs[1], [2]int{0, 2})
}

// A burst is one thing to move or end; another burst in the same ring is left alone, and so is a slot a later spawn took.
@(test)
BurstTest :: proc(t: ^testing.T) {
    buffer: [16]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    params: SpawnParams = spark()
    params.lifetime = {5, 5}
    a: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    ParticleSystemUpdate(&s, 0.1)
    b: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    ParticleSystemClean(&s)
    before: [3]f32 = buffer[a.first].position
    ParticleBurstMove(&s, a, {10, 0, 0})
    testing.expect_value(t, buffer[a.first].position, before + {10, 0, 0})
    testing.expect_value(t, s.dirty_count, 4)
    ParticleSystemUpdate(&s, 0.1)
    ParticleBurstKill(&s, a)
    testing.expect_value(t, ParticleSystemAlive(&s), 4)
    for i in 0 ..< 4 {
        testing.expect(t, ParticleEvaluate(buffer[b.first + i], s.time).alive, "the other burst lives on")
    }
    // the slots of `a` are taken by a later spawn: killing `a` again leaves them alone
    s.next = a.first
    _ = ParticleSystemSpawn(&s, params, 4)
    ParticleBurstKill(&s, a)
    testing.expect_value(t, ParticleSystemAlive(&s), 8)
}

// A stream gives rate * time particles whatever the frame rate, born spread over each frame.
@(test)
EmitTest :: proc(t: ^testing.T) {
    buffer: [256]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    params: SpawnParams = spark()
    params.lifetime = {5, 5}
    carry: f32
    for _ in 0 ..< 60 {
        ParticleSystemUpdate(&s, 1.0 / 60)
        _ = ParticleSystemEmit(&s, params, 90, 1.0 / 60, &carry)
    }
    testing.expectf(t, abs(ParticleSystemAlive(&s) - 90) <= 1, "%d alive", ParticleSystemAlive(&s))
    for i in 1 ..< ParticleSystemAlive(&s) {
        testing.expect(t, buffer[i].spawn_time < buffer[i - 1].spawn_time || buffer[i].spawn_time > buffer[i - 1].spawn_time, "no two born at once")
    }
    // a burst of a stream frame still knows its particles
    ParticleSystemUpdate(&s, 1.0 / 60)
    burst: ParticleBurst = ParticleSystemEmit(&s, params, 600, 1.0 / 60, &carry)
    testing.expect(t, burst.count >= 9)
    ParticleBurstKill(&s, burst)
    testing.expectf(t, abs(ParticleSystemAlive(&s) - 91) <= 1, "%d alive", ParticleSystemAlive(&s))
}

// After hours the times move back: every living particle stays where it was, and a burst is still found.
@(test)
RebaseTest :: proc(t: ^testing.T) {
    buffer: [32]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    params: SpawnParams = spark()
    params.lifetime = {20, 20}
    params.acceleration = {0, -1, 0}
    ParticleSystemUpdate(&s, REBASE_TIME - 1)
    burst: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    ParticleSystemClean(&s)
    ParticleSystemUpdate(&s, 0.5)
    at: [3]f32 = ParticleEvaluate(buffer[burst.first], s.time + 1).position
    ParticleSystemUpdate(&s, 1)
    testing.expect(t, s.rebased && s.time < 1, "the times moved back")
    testing.expect_value(t, s.dirty_count, 4)
    moved: [3]f32 = ParticleEvaluate(buffer[burst.first], s.time).position
    for k in 0 ..< 3 {
        testing.expect(t, abs(moved[k] - at[k]) < 1e-3)
    }
    ParticleBurstKill(&s, burst)
    testing.expect_value(t, ParticleSystemAlive(&s), 0)
}

// Where spawns put their particles and where they send them.
@(test)
ShapesTest :: proc(t: ^testing.T) {
    buffer: [200]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS, seed = 7)
    for shape in SpawnShape {
        ParticleSystemClear(&s)
        s.next = 0
        params: SpawnParams = spark()
        params.position = {1, 1, 1}
        params.shape = shape
        params.extent = {2, 1, 0.5}
        params.spread = 0.25
        _ = ParticleSystemSpawn(&s, params, 200)
        for p in buffer {
            d: [3]f32 = p.position - params.position
            r: f32 = math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            switch shape {
            case .POINT:  testing.expect(t, r == 0)
            case .SPHERE: testing.expect(t, r <= 2 + 1e-4)
            case .SHELL:  testing.expect(t, abs(r - 2) < 1e-4)
            case .BOX:    testing.expect(t, abs(d.x) <= 2 && abs(d.y) <= 1 && abs(d.z) <= 0.5)
            case .DISC:   testing.expect(t, d.y == 0 && r <= 2 + 1e-4)
            }
            speed: f32 = math.sqrt(p.velocity.x * p.velocity.x + p.velocity.y * p.velocity.y + p.velocity.z * p.velocity.z)
            testing.expect(t, speed >= 2 - 1e-4 && speed <= 4 + 1e-4)
            testing.expect(t, p.velocity.y / speed >= math.cos(f32(0.25)) - 1e-4, "inside the cone")
        }
    }
}

// A random frame is a still picture of one of the frames; the same seed gives the same particles.
@(test)
VarietyTest :: proc(t: ^testing.T) {
    a, b: [64]GpuParticle
    sa, sb: ParticleSystem
    ParticleSystemInit(&sa, a[:], ATLAS, seed = 3)
    ParticleSystemInit(&sb, b[:], ATLAS, seed = 3)
    params: SpawnParams = spark()
    params.sprite.random_frame = true
    params.facing = .GROUND
    params.additive = 0.75
    _ = ParticleSystemSpawn(&sa, params, 64)
    _ = ParticleSystemSpawn(&sb, params, 64)
    testing.expect(t, a == b, "repeatable")
    seen: [4]bool
    for p in a {
        testing.expect_value(t, p.frame_count, 1)
        frame: int = int(p.frame_rect.x / p.frame_rect.z + 0.5)
        testing.expect(t, frame >= 0 && frame < 4)
        seen[frame] = true
        state: ParticleState = ParticleEvaluate(p, 0)
        testing.expect_value(t, state.facing, Facing.GROUND)
        testing.expect_value(t, state.additive, 0.75)
    }
    testing.expect(t, seen == {true, true, true, true}, "every frame is picked")
}

// A curve row is baked from its keys and read back as the shaders read it: the keys land on their pixels, between two pixels the value is
// mixed, a colour curve multiplies the linear tint and a size curve replaces the life in the size; a particle without curves stays linear.
@(test)
CurveTest :: proc(t: ^testing.T) {
    rows: [2][CURVE_WIDTH][4]u8
    // pixel 31 is the end of the life, so a key at 1/31 is exactly pixel 1
    ParticleCurveBake(&rows[0], {{0, {1, 1, 1, 0}}, {1.0 / 31, {1, 0.5, 0, 1}}, {1, {0, 0, 0, 1}}})
    ParticleCurveBake(&rows[1], {{0, {0, 0, 0, 0}}, {0.5, {0.9, 0, 0, 0}}, {1, {1, 0, 0, 0}}})
    testing.expect_value(t, rows[0][0], [4]u8{255, 255, 255, 0})
    testing.expect_value(t, rows[0][1], [4]u8{255, 128, 0, 255})
    testing.expect_value(t, rows[0][31], [4]u8{0, 0, 0, 255})
    curves: ParticleCurves = {origin = {0, 66}, rows = rows[:]}
    half: [4]f32 = ParticleCurveSample(curves, 1, 0.5 / 31)
    testing.expect(t, abs(half.a - 127.5 / 255) < 1e-6 && abs(half.g - (255 + 128) / 510.0) < 1e-6, "half way between pixel 0 and 1 is their mean")
    testing.expect_value(t, ParticleCurveSample(curves, 5, 0.3), [4]f32{1, 1, 1, 1})

    s: ParticleSystem
    ring: [4]GpuParticle
    ParticleSystemInit(&s, ring[:], ATLAS)
    s.curves = curves
    params: SpawnParams = spark()
    params.color_start, params.color_end = {{1, 1, 1, 1}, {1, 1, 1, 1}}, {{0, 0, 0, 1}, {0, 0, 0, 1}}
    params.size_start, params.size_end = {1, 1}, {3, 3}
    params.color_curve, params.size_curve, params.facing, params.additive = 1, 2, .GROUND, 0.25
    _ = ParticleSystemSpawn(&s, params, 1)
    p: GpuParticle = ring[0]
    // at half the life: pixel 15.5 of the colour curve, black at the end, times the tint (1 - 0.5)
    mid: ParticleState = ParticleEvaluate(p, 0.5, s.curves)
    expected: [4]f32 = ParticleCurveSample(curves, 1, 0.5) * [4]f32{0.5, 0.5, 0.5, 1}
    testing.expect_value(t, mid.color, expected)
    testing.expect(t, abs(mid.size - (1 + 2 * ParticleCurveSample(curves, 2, 0.5).r)) < 1e-6, "the size follows the size curve")
    // the key at 0.5 lies between pixels 15 and 16, whose mix rounds its corner off: within a pixel's step of the curve (0.06 of the size share a pixel at most)
    testing.expect(t, abs(mid.size - (1 + 2 * 0.9)) < 0.03, "the size curve's key at half the life")
    testing.expect_value(t, mid.facing, Facing.GROUND)
    testing.expect_value(t, mid.additive, 0.25)
    // the same particle without the rows: linear
    plain: ParticleState = ParticleEvaluate(p, 0.5)
    testing.expect_value(t, plain.color, [4]f32{0.5, 0.5, 0.5, 1})
    testing.expect_value(t, plain.size, 2)
}

// The flags texel carries facing, additive and both curve ids; the largest values must come back exactly (the shaders take it apart the same way).
@(test)
FlagsTest :: proc(t: ^testing.T) {
    for facing in Facing {
        for additive in ([?]f32{0, 0.5, 1}) {
            for curves in ([?][2]int{{0, 0}, {1, 0}, {0, 1}, {CURVES_MAX - 1, CURVES_MAX - 1}}) {
                s: ParticleSystem
                ring: [1]GpuParticle
                ParticleSystemInit(&s, ring[:], ATLAS)
                params: SpawnParams = spark()
                params.facing, params.additive, params.color_curve, params.size_curve = facing, additive, curves[0], curves[1]
                _ = ParticleSystemSpawn(&s, params, 1)
                got_facing, got_additive, colour_curve, size_curve := particleFlags(ring[0].flags)
                testing.expect_value(t, got_facing, facing)
                testing.expect(t, abs(got_additive - additive) < 1e-3, "the additive share comes back")
                testing.expect_value(t, colour_curve, curves[0])
                testing.expect_value(t, size_curve, curves[1])
            }
        }
    }
}

// The three ways a quad is turned.
@(test)
FacingTest :: proc(t: ^testing.T) {
    right: [3]f32 = {1, 0, 0}
    up: [3]f32 = {0, 1, 0}
    eye: [3]f32 = {0, 0, 10}
    state: ParticleState = {alive = true, position = {0, 0, 0}, size = 2, facing = .CAMERA}
    testing.expect_value(t, ParticleCorner(state, {1, 1}, right, up, eye), [3]f32{1, 1, 0})
    state.rotation = math.PI / 2
    c: [3]f32 = ParticleCorner(state, {1, 0}, right, up, eye)
    testing.expect(t, abs(c.x) < 1e-6 && abs(c.y - 1) < 1e-6, "a quarter turn puts the right corner on top")
    state.rotation = 0
    state.facing = .GROUND
    testing.expect_value(t, ParticleCorner(state, {1, 1}, right, up, eye), [3]f32{1, 0, 1})
    // moving sideways at 4 per second with a stretch of 0.5 s: 2 + 2 long along x, 2 wide across the view
    state.facing = .VELOCITY
    state.velocity = {4, 0, 0}
    state.rotation = 0.5
    head: [3]f32 = ParticleCorner(state, {0, 1}, right, up, eye)
    testing.expect(t, abs(head.x - 2) < 1e-5 && abs(head.y) < 1e-5, "the head is half the long side ahead")
    side: [3]f32 = ParticleCorner(state, {1, 0}, right, up, eye)
    testing.expect(t, abs(abs(side.y) - 1) < 1e-5 && abs(side.x) < 1e-5, "the width is across the line of sight")
}

// A particle that lives long (a glow, a decal) must not stop the ring when it comes round to its slot: spawns step over it (found in the
// demo: its ground glow in slot 0 refused every spawn after the first lap).
@(test)
LongLivedTest :: proc(t: ^testing.T) {
    buffer: [8]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:], ATLAS)
    params: SpawnParams = spark()
    params.lifetime = {1e6, 1e6}
    _ = ParticleSystemSpawn(&s, params, 1)
    params.lifetime = {0.5, 0.5}
    for _ in 0 ..< 20 {
        ParticleSystemUpdate(&s, 1)
        burst: ParticleBurst = ParticleSystemSpawn(&s, params, 5)
        testing.expect_value(t, burst.count, 5)
    }
    testing.expect_value(t, s.refused, 0)
    testing.expect(t, ParticleEvaluate(buffer[0], s.time).alive, "the long lived one lives on")
    // a burst laid over the long lived slot covers one slot more than it has particles, and ending it leaves that one alone
    s.next = 6
    ParticleSystemUpdate(&s, 1)
    burst: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    testing.expect_value(t, burst.count, 4)
    testing.expect_value(t, burst.span, 5)
    ParticleBurstKill(&s, burst)
    testing.expect_value(t, ParticleSystemAlive(&s), 1)
}

// The depth of the scene goes through 8 bit channels: what comes back is within one step of 24 bits of `far`, and far is all ones
@(test)
DepthPackTest :: proc(t: ^testing.T) {
    far: f32 = 200
    for depth in ([]f32{0, 0.1, 1, 7.25, 13, 99.9, 150.5}) {
        back: f32 = ParticleDepthUnpack(ParticleDepthPack(depth, far), far)
        testing.expectf(t, abs(back - depth) <= far / 16777215 * 2, "%v came back as %v", depth, back)
    }
    testing.expect_value(t, ParticleDepthPack(far, far), [3]u8{255, 255, 255})
    testing.expect_value(t, ParticleDepthPack(far * 3, far), [3]u8{255, 255, 255})
    testing.expect_value(t, ParticleDepthPack(-1, far), [3]u8{0, 0, 0})
    // a white clear is "nothing in front"
    testing.expect_value(t, ParticleDepthUnpack({255, 255, 255}, far), far)
}

// The three forms of a depth texel, and the sky of the scene drawers' linear depth (Karl2D clears it to 0, raylib to 1e9)
@(test)
SceneDepthFormsTest :: proc(t: ^testing.T) {
    far: f32 = 200
    packed: [3]u8 = ParticleDepthPack(13, far)
    testing.expect(t, abs(ParticleSceneDepth(0, packed, 1, far) - 13) < 0.001)
    testing.expect_value(t, ParticleSceneDepth(0.25, {}, 2, far), f32(50))
    testing.expect_value(t, ParticleSceneDepth(7.5, {}, 3, far), f32(7.5))
    testing.expect_value(t, ParticleSceneDepth(0, {}, 3, far), f32(1e9))
    testing.expect_value(t, ParticleSceneDepth(1e9, {}, 3, far), f32(1e9))
}

// The three modes; a lit particle takes the light, an additive one stays as it shines
@(test)
LightTest :: proc(t: ^testing.T) {
    c: [3]f32 = {0.5, 0.5, 0.5}
    light: [3]f32 = {2, 1, 0.5}
    testing.expect_value(t, ParticleLight(c, 0, light, 0), c)
    testing.expect_value(t, ParticleLight(c, 1, light, 0), ParticleLinear(c))
    lit: [3]f32 = ParticleLight(c, 2, light, 0)
    testing.expect(t, abs(lit.x - ParticleLinear(c).x * 2) < 1e-6 && abs(lit.z - ParticleLinear(c).z * 0.5) < 1e-6, "blended: times the light")
    testing.expect_value(t, ParticleLight(c, 2, light, 1), ParticleLinear(c))
}

// sRGB to linear light: the ends stay, the middle grey of a display is about a fifth of the light, the toe is the straight part
@(test)
LinearTest :: proc(t: ^testing.T) {
    c: [3]f32 = ParticleLinear({0, 0.5, 1})
    testing.expect_value(t, c[0], f32(0))
    testing.expectf(t, abs(c[1] - 0.2140) < 0.0005, "0.5 became %v", c[1])
    testing.expectf(t, abs(c[2] - 1) < 1e-6, "1 became %v", c[2])
    testing.expectf(t, abs(ParticleLinear({0.02, 0, 0})[0] - 0.02 / 12.92) < 1e-7, "the toe is linear")
}

@(test)
SoftFadeTest :: proc(t: ^testing.T) {
    testing.expect_value(t, ParticleSoftFade(10, 9.9, 0, 0), f32(1))
    testing.expect_value(t, ParticleSoftFade(10, 10, 0, 0.5), f32(0))
    testing.expect_value(t, ParticleSoftFade(10, 10.2, 0, 0.5), f32(0))
    testing.expect_value(t, ParticleSoftFade(10, 9.5, 0, 0.5), f32(1))
    testing.expect_value(t, ParticleSoftFade(10, 9.75, 0, 0.5), f32(0.5))
    near: f32 = ParticleSoftFade(10, 9.9, 0, 0.5)
    far: f32 = ParticleSoftFade(10, 9.6, 0, 0.5)
    testing.expectf(t, 0 < near && near < far && far < 1, "the fade grows with the distance to the surface: %v, %v", near, far)
}

// The half pass: a decal on a slanted ground is not cut by the nearest depth of its block, a particle clearly behind is; the composite
// mixes four half pixels of the pixel's surface bilinearly and takes the nearest in depth at an edge (the smoke behind a crate stays off
// the crate, the smoke in front of it stays on).
@(test)
HalfPassTest :: proc(t: ^testing.T) {
    testing.expect(t, !ParticleHalfHidden(10, 10.1), "a decal 1 % behind the nearest depth of its block shows")
    testing.expect(t, ParticleHalfHidden(10, 10.5), "a particle 5 % behind is hidden")
    testing.expect(t, !ParticleHalfHidden(10, 9), "a particle in front shows")
    red: [4]f32 = {1, 0, 0, 1}
    clear: [4]f32 = {}
    colours: [4][4]f32 = {red, clear, red, clear}
    mixed: [4]f32 = ParticleHalfUpsample(20, {20, 20.2, 19.9, 20}, colours, {0.25, 0.5})
    testing.expectf(t, abs(mixed.a - 0.75) < 1e-5, "one surface: bilinear, %v", mixed)
    // a crate at depth 10 (the pixel) in front of a wall at 30: the half pixels of the wall carry smoke, those of the crate none
    edge: [4]f32 = ParticleHalfUpsample(10, {30, 10.1, 30, 30}, {red, clear, red, red}, {0.25, 0.5})
    testing.expect_value(t, edge, clear)
    wall: [4]f32 = ParticleHalfUpsample(30, {30, 10.1, 30, 10}, {red, clear, red, clear}, {0.75, 0.5})
    testing.expect_value(t, wall, red)
    // two half pixels of the wall: mixed between them by their bilinear weights, not one taken whole
    blue: [4]f32 = {0, 0, 1, 1}
    both: [4]f32 = ParticleHalfUpsample(30, {30, 30, 10, 10}, {red, blue, clear, clear}, {0.25, 0.25})
    testing.expectf(t, abs(both.r - 0.75) < 1e-5 && abs(both.b - 0.25) < 1e-5 && abs(both.a - 1) < 1e-5, "the wall's two half pixels mixed: %v", both)
}

// A thick puff fades from its near face over its depth plus the softness: gone where the scene touches the near face, half at the
// middle of that span, whole the softness behind the far face. A big puff whose centre is 1 in front of a wall is still cut where a flat
// card of the same place would be whole; a spark hardly notices its thickness.
@(test)
SoftFadeThicknessTest :: proc(t: ^testing.T) {
    testing.expect_value(t, ParticleSoftFade(10, 11, 1, 0.5), f32(0))
    testing.expect_value(t, ParticleSoftFade(10, 8.5, 1, 0.5), f32(1))
    testing.expect_value(t, ParticleSoftFade(10, 9.75, 1, 0.5), f32(0.5))
    testing.expect_value(t, ParticleSoftFade(10, 11, 1, 0), f32(1))
    card: f32 = ParticleSoftFade(10, 10.5, 0, 0.5)
    puff: f32 = ParticleSoftFade(10, 10.5, ParticleSoftReach(3, 1, {}), 0.5)
    testing.expectf(t, card == 0 && puff > 0.1, "a 3 wide puff whose centre is behind the scene shows its front, the card is gone: %v, %v", card, puff)
    near: f32 = ParticleSoftFade(10, 9, ParticleSoftReach(3, 1, {}), 0.5)
    whole: f32 = ParticleSoftFade(10, 9, 0, 0.5)
    testing.expectf(t, near < 0.9 && whole == 1, "a 3 wide puff whose centre is 1 in front of the scene is still cut, a card is whole: %v, %v", near, whole)
    spark: f32 = ParticleSoftFade(10, 9.6, ParticleSoftReach(0.05, 1, {}), 0.5)
    flat: f32 = ParticleSoftFade(10, 9.6, 0, 0.5)
    testing.expectf(t, abs(spark - flat) < 0.05, "a spark fades almost as a card: %v, %v", spark, flat)
    // the chord: whole radius at the middle, half the height of the ball at 0.6 of the way out, nothing from the inscribed circle on
    testing.expect_value(t, ParticleSoftReach(2, 1, {}), f32(1))
    testing.expect_value(t, ParticleSoftReach(2, 0.5, {}), f32(0.5))
    testing.expect_value(t, ParticleSoftReach(2, 1, {0.6, 0}), f32(0.8))
    testing.expect_value(t, ParticleSoftReach(2, 1, {1, 1}), f32(0))
    testing.expect_value(t, ParticleSoftReach(2, 0, {0, 0}), f32(0))
    // the quad goes to the near face, so the depth test cuts where the fade is 0: a vertex at the middle of a puff that touches the
    // scene is tested at the depth where the fade starts
    w: f32 = 10
    radius: f32 = 1.5
    pushed: f32 = w * ParticleSoftPush(w, radius)
    testing.expect_value(t, pushed, w - radius)
    testing.expect_value(t, ParticleSoftFade(pushed, w, radius, 0.5), f32(0))
    testing.expect_value(t, ParticleSoftPush(1, 4), f32(0.5))
    testing.expect_value(t, ParticleSoftPush(10, 0), f32(1))
}

// The sort hands out the living particles farthest first along the view, leaves the dead out and keeps the ring as it is.
@(test)
SortTest :: proc(t: ^testing.T) {
    ring: [64]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, ring[:], ATLAS, seed = 3)
    still: SpawnParams = spark()
    still.speed = {0, 0}
    still.lifetime = {5, 5}
    // ten particles at depths 1..10 along -z in a shuffled spawn order, then one that dies before the sort
    order: [10]int = {4, 9, 1, 7, 0, 3, 8, 2, 6, 5}
    for k in order {
        still.position = {f32(k % 3) - 1, 0, -f32(k + 1)}
        _ = ParticleSystemSpawn(&s, still, 1)
    }
    short: SpawnParams = still
    short.lifetime = {0.1, 0.1}
    short.position = {0, 0, -20}
    _ = ParticleSystemSpawn(&s, short, 1)
    ParticleSystemUpdate(&s, 0.5)
    dirty_before: int = s.dirty_count

    b: ParticleSortBuffers = ParticleSortBuffersMake(len(ring))
    defer ParticleSortBuffersDelete(&b)
    count: int = ParticleSystemSort(&s, {0, 0, 0}, {0, 0, -1}, &b)
    testing.expect_value(t, count, 10)
    for i in 0 ..< count {
        // farthest first: depth 10, 9, ... 1
        testing.expect_value(t, -b.sorted[i].position.z, f32(10 - i))
    }
    testing.expect_value(t, s.dirty_count, dirty_before)

    // turned around, the order turns around; a particle behind the camera sorts as the nearest
    count = ParticleSystemSort(&s, {0, 0, -11}, {0, 0, 1}, &b)
    testing.expect_value(t, count, 10)
    testing.expect_value(t, -b.sorted[0].position.z, f32(1))
    testing.expect_value(t, -b.sorted[9].position.z, f32(10))

    // the order is the depth's, also for many particles at random places (one bucket is far finer than their spacing here)
    big: [2048]GpuParticle
    ParticleSystemInit(&s, big[:], ATLAS, seed = 9)
    cloud: SpawnParams = still
    cloud.position = {0, 0, -20}
    cloud.shape = .BOX
    cloud.extent = {8, 8, 8}
    _ = ParticleSystemSpawn(&s, cloud, len(big))
    many: ParticleSortBuffers = ParticleSortBuffersMake(len(big))
    defer ParticleSortBuffersDelete(&many)
    forward: [3]f32 = {0.6, 0, -0.8}
    count = ParticleSystemSort(&s, {0, 0, 0}, forward, &many)
    testing.expect_value(t, count, len(big))
    step: f32 = 16 * 1.42 / SORT_BUCKETS   // the range of this cloud along `forward`, one bucket
    for i in 1 ..< count {
        a: [3]f32 = many.sorted[i - 1].position
        c: [3]f32 = many.sorted[i].position
        da: f32 = a.x * forward.x + a.y * forward.y + a.z * forward.z
        dc: f32 = c.x * forward.x + c.y * forward.y + c.z * forward.z
        if !testing.expectf(t, dc <= da + step, "particle %d at depth %v comes after one at %v", i, dc, da) { break }
    }
}

// The sort on threads gives the same bytes as on the caller: a ring above SORT_PARALLEL_MIN with dead slots between the living, at a
// few views. A lane that kept its own slot order but not the lane order, or summed one lane's counts twice, fails it.
@(test)
SortParallelTest :: proc(t: ^testing.T) {
    N :: 3 * SORT_PARALLEL_MIN + 17
    ring: []GpuParticle = make([]GpuParticle, N)
    defer delete(ring)
    s: ParticleSystem
    ParticleSystemInit(&s, ring, ATLAS, seed = 21)
    cloud: SpawnParams = {position = {0, 0, -20}, shape = .BOX, extent = {8, 8, 8}, lifetime = {0.2, 2}, size_start = {0.1, 0.1}}
    _ = ParticleSystemSpawn(&s, cloud, N)
    ParticleSystemUpdate(&s, 0.8)

    pool: ^ParticleSortPool = ParticleSortPoolStart()
    defer ParticleSortPoolStop(pool)
    one: ParticleSortBuffers = ParticleSortBuffersMake(N)
    defer ParticleSortBuffersDelete(&one)
    many: ParticleSortBuffers = ParticleSortBuffersMake(N)
    defer ParticleSortBuffersDelete(&many)
    slots: ParticleSortBuffers = ParticleSortBuffersMake(N, .ORDER)
    defer ParticleSortBuffersDelete(&slots)
    if pool == nil { fmt.println("SKIPPED: one core, the sort has no threads to compare") }
    views: [3][2][3]f32 = {{{0, 0, 0}, {0, 0, -1}}, {{0, 0, -11}, {0, 0, 1}}, {{3, 2, 0}, {0.6, 0, -0.8}}}
    for v in views {
        serial: int = ParticleSystemSort(&s, v[0], v[1], &one)
        threaded: int = ParticleSystemSort(&s, v[0], v[1], &many, pool)
        testing.expectf(t, serial > SORT_PARALLEL_MIN && serial < N, "some died, most live: %d of %d", serial, N)
        testing.expect_value(t, threaded, serial)
        same: bool = mem.compare(slice.to_bytes(one.sorted[:serial]), slice.to_bytes(many.sorted[:serial])) == 0
        testing.expectf(t, same, "the threaded sort gives the bytes of the serial one, view %v", v)
        // the slots only, on the pool and on the caller: the ring read through them is the sorted copy
        for p in ([2]^ParticleSortPool{pool, nil}) {
            ordered: int = ParticleSystemSortOrder(&s, v[0], v[1], &slots, p)
            testing.expect_value(t, ordered, serial)
            for i in 0 ..< ordered {
                if ring[int(slots.order[i])] != one.sorted[i] {
                    testing.expectf(t, false, "slot %d of the order (%v) is not the sorted particle, view %v", i, slots.order[i], v)
                    break
                }
            }
        }
    }
}

// The budget on a simulated scene: every living particle costs the same, so the time follows the spawn scale only after the lifetime.
// Starting at four times the target it settles within the dead band and holds still (no hunting), and it comes back up to 1 when the
// load goes away. Steps the controller would take every frame instead of every interval made this scene swing between the limits.
@(test)
BudgetTest :: proc(t: ^testing.T) {
    LIFETIME :: f32(1.5)
    DT :: f32(1.0 / 60)
    RATE :: f32(4000)    // particles a second at scale 1: 6 000 living
    COST :: f32(0.001)   // ms a living particle
    b: ParticleBudget = ParticleBudgetMake(target_ms = 1.5, interval = LIFETIME)
    ages: [dynamic]f32
    defer delete(ages)
    carry: f32 = 0
    simulate :: proc(b: ^ParticleBudget, ages: ^[dynamic]f32, carry: ^f32, rate: f32, seconds: f32) -> (lowest, highest: f32) {
        lowest, highest = 1, 0
        for _ in 0 ..< int(seconds / DT) {
            #reverse for &age, i in ages {
                age += DT
                if age >= LIFETIME { unordered_remove(ages, i) }
            }
            carry^ += rate * b.scale * DT
            for carry^ >= 1 { append(ages, 0); carry^ -= 1 }
            scale: f32 = ParticleBudgetUpdate(b, 0.2 + f32(len(ages)) * COST, DT)
            lowest, highest = min(lowest, scale), max(highest, scale)
        }
        return
    }
    _, _ = simulate(&b, &ages, &carry, RATE, 20)
    lowest, highest := simulate(&b, &ages, &carry, RATE, 10)
    cost: f32 = 0.2 + f32(len(ages)) * COST
    testing.expectf(t, abs(cost / 1.5 - 1) < 0.1, "settles near the target: %v ms", cost)
    testing.expectf(t, highest - lowest < 0.05, "holds still once settled: scale %v .. %v", lowest, highest)
    // the load goes away (a tenth of the particles): the scale returns to 1
    _, _ = simulate(&b, &ages, &carry, RATE / 10, 15)
    testing.expect_value(t, b.scale, f32(1))
}

// A draw covers every living slot and, after a peak, little else: one long lived particle keeps only its block, a later spawn far away
// opens a second run, and a ring with living slots everywhere is one run up to the high water mark.
@(test)
DrawRangesTest :: proc(t: ^testing.T) {
    CAPACITY :: 65536
    buffer: []GpuParticle = make([]GpuParticle, CAPACITY)
    defer delete(buffer)
    s: ParticleSystem
    ParticleSystemInit(&s, buffer, ATLAS)
    covered :: proc(s: ^ParticleSystem) -> bool {
        ranges, count := ParticleSystemDrawRanges(s)
        for p, slot in s.particles[:s.high_water] {
            if !slotAlive(s, p) { continue }
            inside: bool = false
            for r in ranges[:count] {
                inside ||= slot >= r[0] && slot < r[0] + r[1]
            }
            if !inside { return false }
        }
        for r in 1 ..< count {
            if ranges[r][0] < ranges[r - 1][0] + ranges[r - 1][1] { return false }
        }
        return true
    }
    _, none := ParticleSystemDrawRanges(&s)
    testing.expect_value(t, none, 0)
    short: SpawnParams = spark()
    short.lifetime = {1, 1}
    long: SpawnParams = short
    long.lifetime = {100, 100}
    _ = ParticleSystemSpawn(&s, long, 1)
    _ = ParticleSystemSpawn(&s, short, 50000)
    ranges, count := ParticleSystemDrawRanges(&s)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, ranges[0], [2]int{0, 50001})
    testing.expect(t, covered(&s), "every living slot is drawn")
    // the peak is over: only the long lived particle's block is left
    ParticleSystemUpdate(&s, 2)
    ranges, count = ParticleSystemDrawRanges(&s)
    testing.expect_value(t, count, 1)
    testing.expect_value(t, ranges[0], [2]int{0, s.block_slots})
    testing.expect(t, covered(&s), "the long lived particle is drawn")
    // a spawn far from it is a run of its own
    _ = ParticleSystemSpawn(&s, short, 100)
    ranges, count = ParticleSystemDrawRanges(&s)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, ranges[1][0], 50001 / s.block_slots * s.block_slots)
    testing.expect(t, covered(&s), "both runs are drawn")
    // many scattered runs are closed to DRAW_RANGES_MAX, the smallest gaps first, and still cover everything
    for at in ([4]int{12000, 24000, 36000, 60000}) {
        s.next = at
        _ = ParticleSystemSpawn(&s, long, 1)
    }
    ranges, count = ParticleSystemDrawRanges(&s)
    testing.expect_value(t, count, DRAW_RANGES_MAX)
    testing.expect(t, covered(&s), "closed runs still cover every living slot")
    // a rebase and a clear keep the blocks in step with the times
    ParticleSystemUpdate(&s, REBASE_TIME)
    testing.expect(t, covered(&s), "after a rebase")
    ParticleSystemClear(&s)
    _, count = ParticleSystemDrawRanges(&s)
    testing.expect_value(t, count, 0)
}

// Trim boxes: the texels with alpha, half a texel wider, as shares of the frame rounded outward; an empty frame gets an empty box. A
// particle carries the id in frame_columns, ParticleEvaluate reads the frame's box, ParticleCorner draws over it; a random frame keeps its box.
@(test)
TrimTest :: proc(t: ^testing.T) {
    W :: 8
    pixels: [W * 4 * 4]u8
    // frame 0 (x 0..3): texels (1, 1) and (2, 2) drawn; frame 1 (x 4..7): nothing
    pixels[(1 * W + 1) * 4 + 3] = 255
    pixels[(2 * W + 2) * 4 + 3] = 40
    sprite: Sprite = {rect = {0, 0, 4, 4}, frame_count = 2, columns = 2, trim = 1}
    boxes: [2][4]u8
    ParticleTrimBake(pixels[:], W, sprite, boxes[:])
    // 0.5 / 4 = 0.125 -> 31.875 down to 31; 3.5 / 4 = 0.875 -> 223.125 up to 224
    testing.expect_value(t, boxes[0], [4]u8{31, 31, 224, 224})
    testing.expect_value(t, boxes[1], [4]u8{})

    curves: ParticleCurves = {trims = boxes[:]}
    ring: [4]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, ring[:], {W, 4})
    s.curves = curves
    params: SpawnParams = {lifetime = {1, 1}, size_start = {2, 2}, sprite = sprite}
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 1).count, 1)
    p: GpuParticle = ring[0]
    testing.expect_value(t, p.frame_columns, f32(2 + TRIM_STEP * 1))
    first: ParticleState = ParticleEvaluate(p, p.spawn_time + 0.1, curves)
    testing.expect_value(t, first.frame, 0)
    lo: f32 = f32(31) / 255 * 2 - 1
    hi: f32 = f32(224) / 255 * 2 - 1
    testing.expect_value(t, first.box, [4]f32{lo, -hi, hi, -lo})
    // the top right corner of the quad is the top right of the box (y up), at half the size times the box
    corner: [3]f32 = ParticleCorner(first, {1, 1}, {1, 0, 0}, {0, 1, 0}, {0, 0, 10})
    testing.expect(t, abs(corner.x - (p.position.x + hi)) < 1e-5 && abs(corner.y - (p.position.y - lo)) < 1e-5, "the corner sits on the trim box")
    // the second half of the life shows frame 1, which is empty: no area
    second: ParticleState = ParticleEvaluate(p, p.spawn_time + 0.6, curves)
    testing.expect_value(t, second.frame, 1)
    testing.expect(t, second.box[0] == second.box[2] && second.box[1] == second.box[3], "an empty frame draws a quad of no area")
    // without a trim the quad stays whole
    params.sprite.trim = 0
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 1).count, 1)
    testing.expect_value(t, ParticleEvaluate(ring[1], ring[1].spawn_time, curves).box, [4]f32{-1, -1, 1, 1})
    // a random frame is fixed at the spawn: its trim id moves with it
    params.sprite = {rect = {0, 0, 4, 4}, frame_count = 2, columns = 2, trim = 1, random_frame = true}
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 2).count, 2)
    for k in 2 ..< 4 {
        q: GpuParticle = ring[k]
        frame: int = int(math.round(q.frame_rect.x / q.frame_rect.z))
        testing.expect_value(t, q.frame_columns, f32(1 + TRIM_STEP * (1 + frame)))
    }
}

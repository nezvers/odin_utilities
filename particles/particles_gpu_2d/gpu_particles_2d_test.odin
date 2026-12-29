#+build !js
package gpu_particles_2d

// Tests of gpu_particles_2d.odin (a file of their own: the package builds for the web, where core:testing does not).

import "core:math"
import "core:testing"

@(private = "file")
dust :: proc() -> SpawnParams {
    return {
        shape = .POINT, direction = {0, -1}, spread = 0.3, speed = {20, 40}, lifetime = {1, 1},
        color_start = {{255, 255, 255, 255}, {255, 255, 255, 255}}, color_end = {{255, 0, 0, 0}, {255, 0, 0, 0}}, scale = {4, 4},
        sprite = {rect = {0, 0, 2, 2}, frame_count = 4},
    }
}

// The shaders read the particle field by field: the fields must sit where they say.
@(test)
LayoutTest :: proc(t: ^testing.T) {
    testing.expect_value(t, offset_of(GpuParticle, velocity), 8)
    testing.expect_value(t, offset_of(GpuParticle, acceleration), 16)
    testing.expect_value(t, offset_of(GpuParticle, spawn_time), 28)
    testing.expect_value(t, offset_of(GpuParticle, lifetime), 32)
    testing.expect_value(t, offset_of(GpuParticle, scale_end), 44)
    testing.expect_value(t, offset_of(GpuParticle, scale), 48)
    testing.expect_value(t, offset_of(GpuParticle, origin), 56)
    testing.expect_value(t, offset_of(GpuParticle, frame_rate), 64)
    testing.expect_value(t, offset_of(GpuParticle, frame_layout), 76)
    testing.expect_value(t, offset_of(GpuParticle, color_start), 80)
    testing.expect_value(t, offset_of(GpuParticle, curves), 92)
    testing.expect_value(t, offset_of(GpuParticle, alphas), 88)
}

// The packed whole numbers come back as they went in at their largest, and stay below 2^24 (exact in a float, the shaders' input).
@(test)
PackTest :: proc(t: ^testing.T) {
    p: GpuParticle
    ParticleSetFrames(&p, {4095 - 7, 4088, 7, 8}, 65535, 255, 12)
    rect, count, columns := ParticleFrames(p)
    testing.expect_value(t, rect, [4]f32{4088, 4088, 7, 8})
    testing.expect_value(t, count, 65535)
    testing.expect_value(t, columns, 255)
    ParticleSetColors(&p, {255, 254, 253, 252}, {1, 0, 255, 255}, FLAG_FADE)
    start, end, flags := ParticleColors(p)
    testing.expect_value(t, start, [4]u8{255, 254, 253, 252})
    testing.expect_value(t, end, [4]u8{1, 0, 255, 255})
    testing.expect_value(t, flags, FLAG_FADE)
    for v in ([]f32{p.frame_at, p.frame_size, p.frame_layout, p.color_start, p.color_end, p.alphas}) {
        testing.expect(t, v < 1 << 24 && v == f32(int(v)), "a whole number a float holds exactly")
    }
}

// The closed form motion against small steps of the equation it solves (dv/dt = a - drag * v), in f64.
@(test)
MotionTest :: proc(t: ^testing.T) {
    for drag in ([]f32{0, 0.8, 3}) {
        p: GpuParticle = {position = {100, 200}, velocity = {40, -50}, acceleration = {0, 98}, drag = drag, lifetime = 10, scale = 1, scale_end = 1}
        position: [2]f64 = {100, 200}
        velocity: [2]f64 = {40, -50}
        acceleration: [2]f64 = {0, 98}
        k: f64 = f64(drag)
        STEP :: 1e-4
        for _ in 0 ..< 20000 {
            velocity += (acceleration - velocity * k) * STEP * 0.5
            position += velocity * STEP
            velocity += (acceleration - velocity * k) * STEP * 0.5
        }
        state: ParticleState = ParticleEvaluate(p, 2)
        for i in 0 ..< 2 {
            testing.expectf(t, abs(f64(state.position[i]) - position[i]) < 1e-2, "drag %v axis %d: %v against %v", drag, i, state.position[i], position[i])
        }
    }
}

// Tint and scale over the life; the fade of the CPU dust demo (0 at both ends, full in the middle).
@(test)
LookOverLifeTest :: proc(t: ^testing.T) {
    p: GpuParticle = {lifetime = 2, scale = {2, -2}, scale_end = 3}
    ParticleSetColors(&p, {255, 255, 255, 255}, {0, 0, 255, 255}, 0)
    mid: ParticleState = ParticleEvaluate(p, 1)
    testing.expect_value(t, mid.color, [4]f32{0.5, 0.5, 1, 1})
    testing.expect_value(t, mid.scale, [2]f32{4, -4})
    ParticleSetColors(&p, {255, 255, 255, 255}, {0, 0, 255, 255}, FLAG_FADE)
    testing.expect_value(t, ParticleEvaluate(p, 1).color.a, 1)
    testing.expect(t, ParticleEvaluate(p, 0.01).color.a < 0.05, "faded in")
    testing.expect(t, !ParticleEvaluate(p, 2).alive, "the end of the life is dead")
}

// The frame strip over the life, as UpdateFrames of the CPU library (frame = frame count * life share), and looping at a rate.
@(test)
FramesTest :: proc(t: ^testing.T) {
    p: GpuParticle = {lifetime = 1, scale = 1, scale_end = 1}
    ParticleSetFrames(&p, {0, 0, 2, 2}, 4, 4, 0)
    testing.expect_value(t, ParticleEvaluate(p, 0.1).frame, 0)
    testing.expect_value(t, ParticleEvaluate(p, 0.3).frame, 1)
    testing.expect_value(t, ParticleEvaluate(p, 0.9).rect, [4]f32{6, 0, 2, 2})
    ParticleSetFrames(&p, {0, 0, 2, 2}, 4, 2, 0)
    testing.expect_value(t, ParticleEvaluate(p, 0.9).rect, [4]f32{2, 2, 2, 2})
    ParticleSetFrames(&p, {0, 0, 2, 2}, 4, 2, 10)
    p.lifetime = 5
    testing.expect_value(t, ParticleEvaluate(p, 0.65).frame, 2)
}

// The quad as raylib's DrawTexturePro draws it for the CPU library: frame size times scale, about the origin, flips by a negative scale.
@(test)
CornerTest :: proc(t: ^testing.T) {
    p: GpuParticle = {position = {100, 50}, lifetime = 1, scale = {4, 4}, scale_end = 1, origin = {1, 1}}
    ParticleSetFrames(&p, {8, 0, 2, 2}, 1, 1, 0)
    state: ParticleState = ParticleEvaluate(p, 0)
    world, atlas := ParticleCorner(p, state, {0, 0})
    testing.expect_value(t, world, [2]f32{96, 46})
    testing.expect_value(t, atlas, [2]f32{8, 0})
    world, atlas = ParticleCorner(p, state, {1, 1})
    testing.expect_value(t, world, [2]f32{104, 54})
    testing.expect_value(t, atlas, [2]f32{10, 2})
    // flipped in x: the left corner samples the right edge of the frame, the place stays
    p.scale.x = -4
    world, atlas = ParticleCorner(p, ParticleEvaluate(p, 0), {0, 0})
    testing.expect_value(t, world, [2]f32{96, 46})
    testing.expect_value(t, atlas, [2]f32{10, 0})
    // a quarter turn clockwise (y down) about the origin
    p.scale.x, p.rotation = 4, math.PI / 2
    world, _ = ParticleCorner(p, ParticleEvaluate(p, 0), {1, 0})
    testing.expect(t, abs(world.x - 104) < 1e-4 && abs(world.y - 54) < 1e-4, "the top right corner goes to the bottom right")
    // the CPU demo's rounding: the position on a grid of the scale
    p.rotation, p.position = 0, {101.7, 50.9}
    world, _ = ParticleCorner(p, ParticleEvaluate(p, 0), {0, 0}, snap = 4)
    testing.expect_value(t, world, [2]f32{96, 48})
}

// A ring that is full refuses or replaces; a long lived particle is stepped over, never stops the ring.
@(test)
RingTest :: proc(t: ^testing.T) {
    buffer: [8]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:])
    params: SpawnParams = dust()
    params.lifetime = {10, 10}
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 5).count, 5)
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 5).count, 3)
    testing.expect_value(t, s.refused, 2)
    ParticleSystemUpdate(&s, 10)
    testing.expect_value(t, ParticleSystemDrawCount(&s), 0)

    ParticleSystemInit(&s, buffer[:])
    params.lifetime = {1e6, 1e6}
    _ = ParticleSystemSpawn(&s, params, 1)
    params.lifetime = {0.5, 0.5}
    for _ in 0 ..< 20 {
        ParticleSystemUpdate(&s, 1)
        testing.expect_value(t, ParticleSystemSpawn(&s, params, 5).count, 5)
    }
    testing.expect_value(t, s.refused, 0)

    ParticleSystemInit(&s, buffer[:], when_full = .REPLACE_OLDEST)
    _ = ParticleSystemSpawn(&s, params, 8)
    testing.expect_value(t, ParticleSystemSpawn(&s, params, 3).count, 3)
    testing.expect_value(t, s.replaced, 3)
}

// Uploads: only the slots written, one run or two when the ring wrapped.
@(test)
DirtyTest :: proc(t: ^testing.T) {
    buffer: [8]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:])
    _ = ParticleSystemSpawn(&s, dust(), 6)
    ParticleSystemClean(&s)
    ParticleSystemUpdate(&s, 2)
    _ = ParticleSystemSpawn(&s, dust(), 4)
    runs, count := ParticleSystemDirty(&s)
    testing.expect_value(t, count, 2)
    testing.expect_value(t, runs[0], [2]int{6, 2})
    testing.expect_value(t, runs[1], [2]int{0, 2})
    testing.expect_value(t, ParticleSystemDirtyBytes(&s), 4 * PARTICLE_BYTES)
}

// Bursts: moved and ended as one thing, the other burst and later spawns into its slots left alone; a stream keeps its rate.
@(test)
BurstTest :: proc(t: ^testing.T) {
    buffer: [256]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:])
    params: SpawnParams = dust()
    params.lifetime = {5, 5}
    a: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    ParticleSystemUpdate(&s, 0.1)
    _ = ParticleSystemSpawn(&s, params, 4)
    before: [2]f32 = buffer[a.first].position
    ParticleBurstMove(&s, a, {10, 0})
    testing.expect_value(t, buffer[a.first].position, before + {10, 0})
    ParticleBurstKill(&s, a)
    testing.expect_value(t, ParticleSystemAlive(&s), 4)
    s.next = a.first
    _ = ParticleSystemSpawn(&s, params, 4)
    ParticleBurstKill(&s, a)
    testing.expect_value(t, ParticleSystemAlive(&s), 8)

    ParticleSystemInit(&s, buffer[:])
    carry: f32
    for _ in 0 ..< 60 {
        ParticleSystemUpdate(&s, 1.0 / 60)
        _ = ParticleSystemEmit(&s, params, 90, 1.0 / 60, &carry)
    }
    testing.expectf(t, abs(ParticleSystemAlive(&s) - 90) <= 1, "%d alive", ParticleSystemAlive(&s))
}

// After hours the times move back: a particle stays where it was and its burst is still found.
@(test)
RebaseTest :: proc(t: ^testing.T) {
    buffer: [16]GpuParticle
    s: ParticleSystem
    ParticleSystemInit(&s, buffer[:])
    params: SpawnParams = dust()
    params.lifetime = {20, 20}
    ParticleSystemUpdate(&s, REBASE_TIME - 1)
    burst: ParticleBurst = ParticleSystemSpawn(&s, params, 4)
    at: [2]f32 = ParticleEvaluate(buffer[burst.first], s.time + 1.5).position
    ParticleSystemUpdate(&s, 1.5)
    testing.expect(t, s.rebased && s.time < 1)
    moved: [2]f32 = ParticleEvaluate(buffer[burst.first], s.time).position
    testing.expect(t, abs(moved.x - at.x) < 1e-2 && abs(moved.y - at.y) < 1e-2)
    ParticleBurstKill(&s, burst)
    testing.expect_value(t, ParticleSystemAlive(&s), 0)
}

// Shapes, the cone, steps of rotation (pixel art turned by 90 degrees), random flips and frames; repeatable by seed.
@(test)
VarietyTest :: proc(t: ^testing.T) {
    buffer, again: [200]GpuParticle
    s, s2: ParticleSystem
    ParticleSystemInit(&s, buffer[:], seed = 5)
    ParticleSystemInit(&s2, again[:], seed = 5)
    params: SpawnParams = dust()
    params.position = {50, 50}
    params.shape = .RING
    params.extent = {10, 0}
    params.rotation_steps = 4
    params.random_flip = true
    params.sprite.random_frame = true
    _ = ParticleSystemSpawn(&s, params, 200)
    _ = ParticleSystemSpawn(&s2, params, 200)
    testing.expect(t, buffer == again, "repeatable")
    flipped: int
    for p in buffer {
        d: [2]f32 = p.position - params.position
        testing.expect(t, abs(math.sqrt(d.x * d.x + d.y * d.y) - 10) < 1e-3, "on the ring")
        speed: f32 = math.sqrt(p.velocity.x * p.velocity.x + p.velocity.y * p.velocity.y)
        testing.expect(t, -p.velocity.y / speed >= math.cos(f32(0.3)) - 1e-4, "inside the cone around up")
        quarter: f32 = p.rotation / (math.PI / 2)
        testing.expect(t, abs(quarter - math.round(quarter)) < 1e-5 && quarter < 3.5, "one of four steps")
        _, count, _ := ParticleFrames(p)
        testing.expect_value(t, count, 1)
        if p.scale.x < 0 { flipped += 1 }
    }
    testing.expect(t, flipped > 60 && flipped < 140, "about half mirrored")
}

// A y up world (Karl2D's Camera.flip_y): the frame's bottom left sits at the position with origin 0 and its top texels are higher up,
// so the picture stays upright on the screen; a quarter turn is counter clockwise there (y up), as Karl2D turns a flipped camera's drawing.
@(test)
YUpCornerTest :: proc(t: ^testing.T) {
    p: GpuParticle = {position = {100, 50}, lifetime = 1, scale = {4, 4}, scale_end = 1}
    ParticleSetFrames(&p, {8, 0, 2, 2}, 1, 1, 0)
    state: ParticleState = ParticleEvaluate(p, 0)
    world, atlas := ParticleCorner(p, state, {0, 1}, y_up = true)
    testing.expect_value(t, world, [2]f32{100, 50})
    testing.expect_value(t, atlas, [2]f32{8, 2})
    world, atlas = ParticleCorner(p, state, {0, 0}, y_up = true)
    testing.expect_value(t, world, [2]f32{100, 58})
    testing.expect_value(t, atlas, [2]f32{8, 0})
    // a centred origin is the same picture either way up, mirrored in the world's y only
    p.origin = {1, 1}
    down, _ := ParticleCorner(p, ParticleEvaluate(p, 0), {1, 0})
    up, _ := ParticleCorner(p, ParticleEvaluate(p, 0), {1, 0}, y_up = true)
    testing.expect_value(t, down, [2]f32{104, 46})
    testing.expect_value(t, up, [2]f32{104, 54})
    // a quarter turn in a y up world: the top right corner (right of and above the centre) goes to the top left
    p.rotation = math.PI / 2
    up, _ = ParticleCorner(p, ParticleEvaluate(p, 0), {1, 0}, y_up = true)
    testing.expect(t, abs(up.x - 96) < 1e-4 && abs(up.y - 54) < 1e-4, "counter clockwise with y up")
}

// A curve row is read back as the shaders read it: a colour curve multiplies the tint before the fade, a size curve replaces the life in
// the scale, both ids come back from the record, and without the rows the particle stays linear.
@(test)
CurveTest :: proc(t: ^testing.T) {
    rows: [2][CURVE_WIDTH][4]u8
    ParticleCurveBake(&rows[0], {{0, {1, 1, 1, 1}}, {1, {0, 0.5, 1, 0}}})
    ParticleCurveBake(&rows[1], {{0, {0, 0, 0, 0}}, {0.5, {0.9, 0, 0, 0}}, {1, {1, 0, 0, 0}}})
    testing.expect_value(t, rows[0][31], [4]u8{0, 128, 255, 0})
    curves: ParticleCurves = {origin = {0, 4}, rows = rows[:]}

    s: ParticleSystem
    ring: [4]GpuParticle
    ParticleSystemInit(&s, ring[:])
    s.curves = curves
    params: SpawnParams = dust()
    params.color_end = params.color_start
    params.scale, params.scale_end = {2, 2}, 3
    params.color_curve, params.size_curve = 1, 2
    _ = ParticleSystemSpawn(&s, params, 1)
    p: GpuParticle = ring[0]
    testing.expect_value(t, p.curves, f32(1 + 2 * CURVES_MAX))
    mid: ParticleState = ParticleEvaluate(p, 0.5, s.curves)
    testing.expect_value(t, mid.color, ParticleCurveSample(curves, 1, 0.5))
    share: f32 = ParticleCurveSample(curves, 2, 0.5).r
    testing.expect_value(t, mid.scale, [2]f32{2, 2} * (1 + 2 * share))
    // the key at 0.5 lies between pixels 15 and 16: within a pixel's step
    testing.expect(t, abs(share - 0.9) < 0.03, "the size curve's key at half the life")
    plain: ParticleState = ParticleEvaluate(p, 0.5)
    testing.expect_value(t, plain.color, [4]f32{1, 1, 1, 1})
    testing.expect_value(t, plain.scale, [2]f32{4, 4})
    // the fade of FLAG_FADE comes after the curve
    params.fade = true
    _ = ParticleSystemSpawn(&s, params, 1)
    faded: ParticleState = ParticleEvaluate(ring[1], 0.25, s.curves)
    testing.expect(t, abs(faded.color.a - ParticleCurveSample(curves, 1, 0.25).a * 0.75) < 1e-6, "the fade multiplies the curve's alpha")
}

// Trim boxes: the texels with alpha, half a texel wider, as shares of the frame rounded outward; an empty frame gets an empty box. A
// particle with a trim id draws its quad over the box only and samples the same texels there, a flipped one over the mirrored box.
@(test)
TrimTest :: proc(t: ^testing.T) {
    W :: 8
    pixels: [W * 4 * 4]u8
    // frame 0 (4 x 4 at 0, 0): texels x 1..2, y 1..2 drawn; frame 1 (at 4, 0): nothing
    for y in 1 ..= 2 { for x in 1 ..= 2 { pixels[(y * W + x) * 4 + 3] = 255 } }
    sprite: Sprite = {rect = {0, 0, 4, 4}, frame_count = 2, trim = 1}
    boxes: [2][4]u8
    ParticleTrimBake(pixels[:], W, sprite, boxes[:])
    testing.expect_value(t, boxes[0], [4]u8{31, 31, 224, 224})
    testing.expect_value(t, boxes[1], [4]u8{})

    s: ParticleSystem
    ring: [4]GpuParticle
    ParticleSystemInit(&s, ring[:])
    s.curves = {trims = boxes[:]}
    params: SpawnParams = dust()
    params.sprite = sprite
    params.speed = {0, 0}
    params.color_curve = 1
    _ = ParticleSystemSpawn(&s, params, 1)
    p: GpuParticle = ring[0]
    testing.expect_value(t, p.curves, f32(1 + TRIM_STEP * 1))
    state: ParticleState = ParticleEvaluate(p, 0.25, s.curves)
    testing.expect(t, state.trimmed && state.frame == 0, "frame 0 is trimmed")
    lo: f32 = 31.0 / 255
    hi: f32 = 224.0 / 255
    world, atlas := ParticleCorner(p, state, {0, 0})
    testing.expect(t, abs(atlas.x - lo * 4) < 1e-5 && abs(atlas.y - lo * 4) < 1e-5, "the corner samples the box's top left")
    testing.expect(t, abs(world.x - (p.position.x + lo * 16)) < 1e-4 && abs(world.y - (p.position.y + lo * 16)) < 1e-4, "and sits there")
    // flipped in x: the left corner samples the box's right edge and sits where the mirrored box begins
    p.scale.x = -p.scale.x
    world, atlas = ParticleCorner(p, ParticleEvaluate(p, 0.25, s.curves), {0, 0})
    testing.expect(t, abs(atlas.x - hi * 4) < 1e-5, "the flipped corner samples the box's right edge")
    testing.expect(t, abs(world.x - (p.position.x + (1 - hi) * 16)) < 1e-4, "at the mirrored place")
    // the empty frame draws nothing: all corners in one point
    empty: ParticleState = ParticleEvaluate(ring[0], 0.75, s.curves)
    a, _ := ParticleCorner(ring[0], empty, {0, 0})
    b, _ := ParticleCorner(ring[0], empty, {1, 1})
    testing.expect_value(t, a, b)
    // without the table the quad stays whole; a random frame keeps its own trim id
    whole: ParticleState = ParticleEvaluate(ring[0], 0.25)
    testing.expect(t, !whole.trimmed && whole.box == {0, 0, 1, 1}, "no table, no trim")
    params.sprite.random_frame = true
    for _ in 0 ..< 8 {
        _ = ParticleSystemSpawn(&s, params, 1)
    }
    for q in ring {
        rect, _, _ := ParticleFrames(q)
        testing.expect_value(t, int(q.curves) / TRIM_STEP, 1 + int(rect.x) / 4)
    }
}

// A draw covers every living slot and, after a peak, little else: one long lived particle keeps only its block, a later spawn far away
// opens a second run, and a ring with living slots everywhere is one run up to the high water mark.
@(test)
DrawRangesTest :: proc(t: ^testing.T) {
    CAPACITY :: 65536
    buffer: []GpuParticle = make([]GpuParticle, CAPACITY)
    defer delete(buffer)
    s: ParticleSystem
    ParticleSystemInit(&s, buffer)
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
    short: SpawnParams = dust()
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

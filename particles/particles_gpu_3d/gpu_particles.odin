package gpu_particles

// Particles that live on the graphics card. The CPU writes a particle ONCE, when it is spawned: where it starts, how it moves, how it looks over
// its life. Nothing is written for it again; the vertex shader works out where it is from its age alone (closed form motion), so a frame costs
// no CPU per particle and uploads only what was spawned since the last frame. Every particle carries all of its own look (colours, sizes,
// sprite frames of the atlas, motion, facing), so bursts of different effects share one buffer and ONE draw call per system.
//
// The ring: `ParticleSystem.particles` is the caller's buffer and the order the GPU draws. A spawn takes the next slots; a burst (a chunk)
// is a run of slots spawned by one call with the properties of that call, and can be moved or ended afterwards (`ParticleBurstMove`,
// `ParticleBurstKill`). What a glue uploads is `ParticleSystemDirty`. `ParticleEvaluate` is the shader's arithmetic on the CPU: tests,
// picking, and a CPU draw where there is no GPU path.

import "core:math"

// Bytes of one particle on the GPU: 8 RGBA float texels, the size of an instance of the Karl2D 3D layer
PARTICLE_BYTES :: 128

// Every 4096 s of system time the times are moved back (`ParticleSystemUpdate`): a 32 bit float keeps half a millisecond there.
REBASE_TIME :: 4096

// The ring is cut into PARTICLE_BLOCKS blocks, each keeps the latest death of what was written into it: a draw covers only the blocks that
// can still hold a living particle (`ParticleSystemDrawRanges`), so a ring that stays mostly dead after a peak (a battle, an explosion)
// costs what lives, not what once lived. A long lived particle keeps only its own block in the draw. Fixed: no buffer from the caller.
PARTICLE_BLOCKS :: 256
// At most this many draws a frame; dead stretches shorter than DRAW_GAP_MIN slots are drawn through (a dead slot costs about 0.6 ns on the
// GPU, a draw call more than a few thousand of them)
DRAW_RANGES_MAX :: 4
DRAW_GAP_MIN :: 8192

// How a particle's quad is turned.
Facing :: enum u8 {
    CAMERA,   // a billboard turned to the camera, rotated by `rotation` + `spin` * age around the view direction
    VELOCITY, // stretched along where it moves (sparks, rain, streaks): long side = size + speed * `stretch`, no rotation
    GROUND,   // flat on the horizontal plane (ripples, shock rings, decals), rotated around the up axis
}

// One particle as the shader reads it (texel by texel). Written by `ParticleSystemSpawn`, read only after that.
GpuParticle :: struct {
    position:     [3]f32, // texel 0: where it started
    spawn_time:   f32,    //          system time of the spawn
    velocity:     [3]f32, // texel 1: start velocity, units per second
    lifetime:     f32,    //          seconds; age >= lifetime is dead (drawn as nothing)
    acceleration: [3]f32, // texel 2: constant acceleration (gravity, wind, buoyancy)
    drag:         f32,    //          velocity falls by e^(-drag * age) towards acceleration / drag (0: none)
    color_start:  [4]f32, // texel 3: tint at birth, multiplied with the sprite (linear 0..1)
    color_end:    [4]f32, // texel 4: tint at death, linear in between
    size_start:   f32,    // texel 5: quad width in world units at birth
    size_end:     f32,    //          at death, linear in between
    rotation:     f32,    //          radians at birth; VELOCITY: the stretch in seconds instead
    spin:         f32,    //          radians per second
    frame_rect:   [4]f32, // texel 6: frame 0 of the sprite in the atlas, UV (u, v, width, height); frame n is n columns to the right, wrapping rows
    frame_count:  f32,    // texel 7: frames of the sprite (1: a still picture)
    frame_columns: f32,   //          frames per row of the atlas strip + TRIM_STEP * the trim id of frame 0 (Sprite.trim; whole numbers, exact)
    frame_rate:   f32,    //          frames per second, looping; 0: the frames are spread over the lifetime
    flags:        f32,    //          16 * (colour curve + CURVES_MAX * size curve) + 4 * Facing + additive (0..1, the glow share where the glue blends premultiplied)
}
#assert(size_of(GpuParticle) == PARTICLE_BYTES)

// Curves over the life beyond linear: a curve is a row of CURVE_WIDTH pixels in the system's atlas (still one texture, one draw). The shader
// reads the two pixels around the life with texelFetch and mixes them itself, so the CPU (`ParticleEvaluate`) does the same arithmetic on the
// same bytes. A colour curve multiplies the tint of `color_start`..`color_end`; a size curve's red channel is the share between `size_start` and
// `size_end` (in place of the life). Curve 0 is linear (no curve); 1..CURVES_MAX-1 are the rows below `ParticleCurves.origin`.
CURVE_WIDTH :: 32
CURVES_MAX :: 16

// The curve rows as they are in the atlas: row k-1 is curve k, at pixel (origin.x, origin.y + k - 1). The caller bakes them
// (`ParticleCurveBake`), copies them into the atlas and hands the same bytes to the system (`ParticleSystem.curves`) and the glue (the origin).
ParticleCurves :: struct {
    origin: [2]f32,
    rows:   [][CURVE_WIDTH][4]u8,
    // the trim table (`ParticleTrimBake`): entry k (trim id k + 1) at pixel (trim_origin.x + k, trim_origin.y), the box of a sprite frame's
    // drawn texels as shares of the frame (x0, y0, x1, y1 over 255, rows down). A quad is drawn over that box only: the empty part of a
    // sprite costs fill and nothing else (smoke 12 percent of its quad, a ring or star a quarter, debris shards and the late flame frames
    // two thirds and more). One quad still: an octagon cut more of the round sprites but doubles the vertex work that bounds small ones.
    trim_origin: [2]f32,
    trims:       [][4]u8,
}

// frame_columns holds the columns below this and the trim id above it (columns under 256, trim ids under 65536: under 2^24, exact in a float)
TRIM_STEP :: 256
TRIMS_MAX :: 65535

// A point of a curve: the value at a share of the life (0..1); between two keys the value goes linearly.
CurveKey :: struct {
    at:    f32,
    value: [4]f32,
}

// A value picked per particle, evenly between the two (equal: always that one).
Range :: [2]f32

// Where in a spawn the particles start.
SpawnShape :: enum u8 {
    POINT,
    SPHERE, // inside a ball of `extent.x`
    SHELL,  // on the surface of a ball of `extent.x` (fireworks)
    BOX,    // inside a box of half sizes `extent`
    DISC,   // inside a flat disc of `extent.x` on the ground plane (rain, ground fog)
}

// The sprite a spawn uses, in pixels of the system's atlas. One atlas for every effect of a system is what keeps them in one draw call.
Sprite :: struct {
    rect:         [4]f32, // frame 0: x, y, width, height in pixels
    frame_count:  int,    // 0 or 1: a still picture
    columns:      int,    // frames per row of the strip (0: all in one row)
    trim:         int,    // the trim id of frame 0 (frame n is trim + n, ParticleTrimBake); 0: the quad covers the whole frame
    frame_rate:   f32,    // frames per second, looping; 0: spread over the lifetime
    random_frame: bool,   // each particle shows one frame picked at random, not an animation (debris, leaves, variety for free)
}

// What one spawn call gives its particles: every particle picks its own values from the ranges. Everything here ends up in the particle,
// so two spawns with different params are two different effects in the same draw call.
SpawnParams :: struct {
    position:     [3]f32,     // centre of the shape
    shape:        SpawnShape,
    extent:       [3]f32,     // radius (x) or half sizes of the shape
    direction:    [3]f32,     // main direction of the start velocity (need not be unit length; zero: every direction)
    spread:       f32,        // half angle of the cone around `direction`, radians (PI: every direction)
    speed:        Range,
    velocity_add: [3]f32,     // added to every start velocity (what the emitter itself moves with)
    acceleration: [3]f32,
    drag:         f32,
    lifetime:     Range,
    color_start:  [2][4]f32,  // the birth tint is picked between these two
    color_end:    [2][4]f32,  // the death tint is picked between these two, with the same share as the birth tint
    size_start:   Range,
    size_end:     Range,      // [0, 0]: the same as the start size
    rotation:     Range,
    spin:         Range,
    stretch:      f32,        // VELOCITY facing: seconds of movement the quad is long
    facing:       Facing,
    additive:     f32,        // 0: alpha over, 1: added light (fire, sparks); in between mixes
    sprite:       Sprite,
    color_curve:  int,        // 0: linear; 1..CURVES_MAX-1: that row of ParticleSystem.curves multiplies the tint over the life
    size_curve:   int,        // 0: linear; else the red channel of that row is the share from size_start to size_end
}

// What to do when the next slot of the ring still holds a living particle.
WhenFull :: enum u8 {
    REFUSE,         // the spawn steps over it to the next dead slot; with none left in the whole ring it stops, `ParticleSystem.refused` counts
                    // what was not spawned (size the ring by rate * longest life). A long lived particle never blocks the ring.
    REPLACE_OLDEST, // the living particle is ended and replaced, as most GPU particle systems do (a long lived one too: give those a
                    // system of their own, or use REFUSE)
}

// A run of particles of one spawn call. Move or end it as one thing; a slot reused by a later spawn is left alone.
ParticleBurst :: struct {
    first, count:   int,     // the first slot and the particles spawned
    span:           int,     // slots from `first` the particles lie in (more than `count` where living particles were stepped over)
    born_min, born_max: f32, // the spawn times of its particles lie in this window (a stream spreads them over a frame)
    rebases:        int,     // ParticleSystem.rebases when it was spawned: its window moves back with the system's times
}

ParticleSystem :: struct {
    particles:  []GpuParticle, // the caller's ring, what the GPU draws
    next:       int,           // the slot the next spawn takes
    high_water: int,           // slots ever written: the instance count to draw
    time:       f32,           // seconds, advanced by ParticleSystemUpdate
    atlas_size: [2]f32,        // pixels of the atlas the sprites are in
    rng:        u64,
    when_full:  WhenFull,
    refused:    int,           // particles a full ring did not take (REFUSE)
    replaced:   int,           // living particles ended early to make room (REPLACE_OLDEST)
    last_death: f32,           // the latest time a particle dies: past it nothing is drawn
    block_slots: int,          // slots a block covers (the ring over PARTICLE_BLOCKS, rounded up)
    block_death: [PARTICLE_BLOCKS]f32, // the latest death of a particle written into each block: past it the block holds nothing living
    curves:     ParticleCurves, // the curve rows of the atlas (SpawnParams.color_curve, size_curve), for ParticleEvaluate on the CPU
    // slots written since ParticleSystemClean, as a run that may wrap around the end of the ring
    dirty_first, dirty_count: int,
    rebased:    bool,          // the times moved back: everything living was written again (and is in the dirty run)
    rebases:    int,           // how often the times moved back
}

// The particle at one moment, the arithmetic of the vertex shader.
ParticleState :: struct {
    alive:    bool,
    age, t:   f32,    // seconds, and 0..1 of the life
    position: [3]f32,
    velocity: [3]f32,
    color:    [4]f32,
    size:     f32,
    rotation: f32,    // radians (VELOCITY facing: the stretch)
    frame:    int,
    uv:       [4]f32, // the frame's rect in the atlas: u, v, width, height
    facing:   Facing,
    additive: f32,
    box:      [4]f32, // the part of the quad that is drawn, in corner units (-1..1, y up): x0, y0, x1, y1; the whole quad without a trim
}

// Gets a system ready on `buffer` (the ring: its length is the most particles alive at once). `atlas_size` is the size in pixels of the
// texture the sprites come from; `seed` makes the random picks repeatable.
ParticleSystemInit :: proc(s: ^ParticleSystem, buffer: []GpuParticle, atlas_size: [2]f32, seed: u64 = 1, when_full: WhenFull = .REFUSE) {
    assert(len(buffer) > 0)
    assert(atlas_size.x > 0 && atlas_size.y > 0)
    s^ = {particles = buffer, atlas_size = atlas_size, rng = seed if seed != 0 else 1, when_full = when_full}
    s.block_slots = (len(buffer) + PARTICLE_BLOCKS - 1) / PARTICLE_BLOCKS
    // a slot that was never written must be dead: lifetime 0
    for &p in buffer {
        p = {}
    }
}

// Advances the system time. Nothing per particle happens here; only every REBASE_TIME seconds the spawn times of the living are moved back
// (all of them written again), so the float stays precise however long a game runs.
ParticleSystemUpdate :: proc(s: ^ParticleSystem, delta_time: f32) {
    assert(delta_time >= 0)
    s.time += delta_time
    if s.time < REBASE_TIME {
        return
    }
    s.time -= REBASE_TIME
    s.last_death -= REBASE_TIME
    for &death in s.block_death {
        death -= REBASE_TIME
    }
    for &p in s.particles[:s.high_water] {
        p.spawn_time -= REBASE_TIME
    }
    s.dirty_first, s.dirty_count = 0, s.high_water
    s.rebased = true
    s.rebases += 1
}

// Spawns `count` particles with `params`, at the current time. Answers the burst (count may be less than asked: a full ring with REFUSE).
ParticleSystemSpawn :: proc(s: ^ParticleSystem, params: SpawnParams, count: int) -> ParticleBurst {
    return ParticleSystemSpawnAt(s, params, count, 0, 0)
}

// As ParticleSystemSpawn, the particles born `back` seconds ago and spread evenly over the `spread` seconds before that (continuous emission
// between two frames, so a stream has no clumps at the frame rate). The emitter's motion over that time is not taken back.
ParticleSystemSpawnAt :: proc(s: ^ParticleSystem, params: SpawnParams, count: int, back, spread: f32) -> ParticleBurst {
    burst: ParticleBurst = {first = s.next, born_min = s.time - back - spread, born_max = s.time - back, rebases = s.rebases}
    capacity: int = len(s.particles)
    for i in 0 ..< count {
        // the next dead slot: past living ones with REFUSE (one lap at most), the next slot whatever it holds with REPLACE_OLDEST
        found: bool = false
        for _ in 0 ..< capacity {
            if !slotAlive(s, s.particles[s.next]) {
                found = true
                break
            }
            if s.when_full == .REPLACE_OLDEST {
                s.replaced += 1
                found = true
                break
            }
            s.next = (s.next + 1) % capacity
        }
        if !found {
            s.refused += count - i
            break
        }
        if burst.count == 0 {
            burst.first = s.next
        }
        slot: ^GpuParticle = &s.particles[s.next]
        born: f32 = s.time - back - (spread * (f32(i) + 0.5) / f32(count) if spread > 0 else 0)
        slot^ = particleMake(s, params, born)
        s.last_death = max(s.last_death, born + slot.lifetime)
        block: ^f32 = &s.block_death[s.next / s.block_slots]
        block^ = max(block^, born + slot.lifetime)
        markDirty(s, s.next)
        s.high_water = max(s.high_water, s.next + 1)
        burst.span = (s.next - burst.first + capacity) % capacity + 1
        s.next = (s.next + 1) % capacity
        burst.count += 1
    }
    return burst
}

@(private)
slotAlive :: proc(s: ^ParticleSystem, p: GpuParticle) -> bool {
    return p.lifetime > 0 && s.time - p.spawn_time < p.lifetime
}

// For a stream: how many particles to spawn this frame at `rate` per second, keeping the fraction in `carry` between frames.
ParticleEmitCount :: proc(rate, delta_time: f32, carry: ^f32) -> int {
    carry^ += rate * delta_time
    whole: f32 = math.floor(carry^)
    carry^ -= whole
    return int(whole)
}

// Spawns this frame's share of a stream of `rate` particles per second, spread over the frame; `carry` is the emitter's own (keep it per emitter).
ParticleSystemEmit :: proc(s: ^ParticleSystem, params: SpawnParams, rate, delta_time: f32, carry: ^f32) -> ParticleBurst {
    count: int = ParticleEmitCount(rate, delta_time, carry)
    if count == 0 {
        return {first = s.next, born_min = s.time, born_max = s.time, rebases = s.rebases}
    }
    return ParticleSystemSpawnAt(s, params, count, 0, delta_time)
}

// Moves the living particles of a burst by `offset` (an effect carried by something that moved). Slots a later spawn took are left alone.
ParticleBurstMove :: proc(s: ^ParticleSystem, burst: ParticleBurst, offset: [3]f32) {
    for i in 0 ..< burst.span {
        slot: int = (burst.first + i) % len(s.particles)
        p: ^GpuParticle = &s.particles[slot]
        if burstHolds(s, burst, p^) {
            p.position += offset
            markDirty(s, slot)
        }
    }
}

// Ends the living particles of a burst now (they vanish at once; let them fade with a short lifetime of their own instead when it shows).
ParticleBurstKill :: proc(s: ^ParticleSystem, burst: ParticleBurst) {
    for i in 0 ..< burst.span {
        slot: int = (burst.first + i) % len(s.particles)
        p: ^GpuParticle = &s.particles[slot]
        if burstHolds(s, burst, p^) {
            p.lifetime = max(s.time - p.spawn_time, 0)
            markDirty(s, slot)
        }
    }
}

// Ends every particle (a scene change). The whole ring is dirty.
ParticleSystemClear :: proc(s: ^ParticleSystem) {
    for &p in s.particles[:s.high_water] {
        p.lifetime = 0
    }
    s.dirty_first, s.dirty_count = 0, s.high_water
    s.last_death = s.time
    for &death in s.block_death {
        death = s.time
    }
}

// The slots written since the last ParticleSystemClean, as up to two runs of the ring (first, count): what a glue copies to the GPU buffer.
ParticleSystemDirty :: proc(s: ^ParticleSystem) -> (runs: [2][2]int, run_count: int) {
    if s.dirty_count == 0 {
        return
    }
    capacity: int = len(s.particles)
    if s.dirty_first + s.dirty_count <= capacity {
        return {{s.dirty_first, s.dirty_count}, {}}, 1
    }
    head: int = capacity - s.dirty_first
    return {{s.dirty_first, head}, {0, s.dirty_count - head}}, 2
}

// Bytes of the dirty runs: what one frame uploads.
ParticleSystemDirtyBytes :: proc(s: ^ParticleSystem) -> int {
    return s.dirty_count * PARTICLE_BYTES
}

// After the glue uploaded the dirty runs.
ParticleSystemClean :: proc(s: ^ParticleSystem) {
    s.dirty_first, s.dirty_count = s.next, 0
    s.rebased = false
}

// How many instances a draw needs (slots ever written; the dead ones cost four vertex shader runs each and no pixels). 0: nothing living,
// skip the draw call.
ParticleSystemDrawCount :: proc(s: ^ParticleSystem) -> int {
    return s.high_water if s.time < s.last_death else 0
}

// The runs of slots a draw needs, (first, count) in slot order: the blocks that can still hold a living particle, dead stretches shorter
// than DRAW_GAP_MIN drawn through, at most DRAW_RANGES_MAX runs (the smallest gaps are closed first). Every living slot is in one; the dead
// ones inside cost four vertex shader runs each and no pixels. A glue draws each run with the ring offset by `first`. None: skip the draw.
ParticleSystemDrawRanges :: proc(s: ^ParticleSystem) -> (ranges: [DRAW_RANGES_MAX][2]int, count: int) {
    if s.time >= s.last_death || s.high_water == 0 {
        return
    }
    // runs of living blocks, as [first, end) in slots
    runs: [PARTICLE_BLOCKS][2]int
    run_count: int = 0
    blocks: int = (s.high_water + s.block_slots - 1) / s.block_slots
    for b in 0 ..< blocks {
        if s.time >= s.block_death[b] {
            continue
        }
        first: int = b * s.block_slots
        end: int = min(first + s.block_slots, s.high_water)
        if run_count > 0 && first - runs[run_count - 1][1] < DRAW_GAP_MIN {
            runs[run_count - 1][1] = end
        } else {
            runs[run_count] = {first, end}
            run_count += 1
        }
    }
    for run_count > DRAW_RANGES_MAX {
        smallest: int = 1
        for r in 2 ..< run_count {
            if runs[r][0] - runs[r - 1][1] < runs[smallest][0] - runs[smallest - 1][1] {
                smallest = r
            }
        }
        runs[smallest - 1][1] = runs[smallest][1]
        copy(runs[smallest:run_count - 1], runs[smallest + 1:run_count])
        run_count -= 1
    }
    for r in 0 ..< run_count {
        ranges[r] = {runs[r][0], runs[r][1] - runs[r][0]}
    }
    return ranges, run_count
}

// Living particles, counted on the CPU (one pass over the ring: for a HUD or a test, not per frame in a game).
ParticleSystemAlive :: proc(s: ^ParticleSystem) -> int {
    alive: int = 0
    for p in s.particles[:s.high_water] {
        age: f32 = s.time - p.spawn_time
        if age >= 0 && age < p.lifetime {
            alive += 1
        }
    }
    return alive
}

// The particle at system time `time`: the vertex shader's arithmetic, kept the same line by line (see the glue shaders). `curves`: the rows
// of the atlas a particle's curves are read from (`ParticleSystem.curves`); without them a particle with curves is drawn linear here.
ParticleEvaluate :: proc(p: GpuParticle, time: f32, curves: ParticleCurves = {}) -> (state: ParticleState) {
    age: f32 = time - p.spawn_time
    if age < 0 || age >= p.lifetime {
        return
    }
    state.alive = true
    state.age = age
    state.t = age / p.lifetime
    state.position, state.velocity = particleMotion(p, age)
    facing, additive, color_curve, size_curve := particleFlags(p.flags)
    state.color = p.color_start + (p.color_end - p.color_start) * state.t
    if color_curve > 0 {
        state.color *= ParticleCurveSample(curves, color_curve, state.t)
    }
    size_share: f32 = state.t
    if size_curve > 0 && size_curve <= len(curves.rows) {
        size_share = ParticleCurveSample(curves, size_curve, state.t).r
    }
    state.size = p.size_start + (p.size_end - p.size_start) * size_share
    state.facing = facing
    state.additive = additive
    state.rotation = p.rotation if state.facing == .VELOCITY else p.rotation + p.spin * age
    frames: f32 = max(p.frame_count, 1)
    frame: f32
    if p.frame_rate > 0 {
        frame = math.mod(math.floor(age * p.frame_rate), frames)
    } else {
        frame = min(math.floor(state.t * frames), frames - 1)
    }
    trim: f32 = math.floor(p.frame_columns / TRIM_STEP)
    columns: f32 = max(p.frame_columns - TRIM_STEP * trim, 1)
    row: f32 = math.floor(frame / columns)
    state.frame = int(frame)
    state.uv = {p.frame_rect.x + (frame - row * columns) * p.frame_rect.z, p.frame_rect.y + row * p.frame_rect.w, p.frame_rect.z, p.frame_rect.w}
    state.box = {-1, -1, 1, 1}
    entry: int = int(trim) - 1 + int(frame)
    if trim > 0.5 && entry < len(curves.trims) {
        b: [4]u8 = curves.trims[entry]
        state.box = {f32(b[0]) / 255 * 2 - 1, 1 - f32(b[3]) / 255 * 2, f32(b[2]) / 255 * 2 - 1, 1 - f32(b[1]) / 255 * 2}
    }
    return
}

// The corner of the drawn box for a corner of the quad (-1..1): what the shaders draw at that vertex, for `ParticleCorner` and the UV.
ParticleTrimCorner :: proc(state: ParticleState, corner: [2]f32) -> [2]f32 {
    share: [2]f32 = corner * 0.5 + 0.5
    return {state.box[0] + (state.box[2] - state.box[0]) * share.x, state.box[1] + (state.box[3] - state.box[1]) * share.y}
}

// Writes the trim boxes of a sprite's frames into `out` (one entry a frame, frame_count of them; the sprite's `trim` is the id of the first,
// its index + 1): the box of the texels with alpha, half a texel wider on each side (what bilinear sampling still reaches), as shares of the
// frame rounded outward to 1/255. A frame with nothing drawn gets an empty box (a quad of no area). `pixels` is the RGBA8 atlas, `width` its
// width in pixels.
ParticleTrimBake :: proc(pixels: []u8, width: int, sprite: Sprite, out: [][4]u8) {
    frames: int = max(sprite.frame_count, 1)
    columns: int = sprite.columns if sprite.columns > 0 else frames
    assert(len(out) >= frames)
    w: int = int(sprite.rect.z)
    h: int = int(sprite.rect.w)
    for f in 0 ..< frames {
        x_start: int = int(sprite.rect.x) + (f % columns) * w
        y_start: int = int(sprite.rect.y) + (f / columns) * h
        x0, y0, x1, y1: int = w, h, 0, 0
        for y in 0 ..< h {
            for x in 0 ..< w {
                if pixels[((y_start + y) * width + x_start + x) * 4 + 3] == 0 {
                    continue
                }
                x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x + 1), max(y1, y + 1)
            }
        }
        if x1 <= x0 {
            out[f] = {}
            continue
        }
        lo: [2]f32 = {max((f32(x0) - 0.5) / f32(w), 0), max((f32(y0) - 0.5) / f32(h), 0)}
        hi: [2]f32 = {min((f32(x1) + 0.5) / f32(w), 1), min((f32(y1) + 0.5) / f32(h), 1)}
        out[f] = {u8(math.floor(lo.x * 255)), u8(math.floor(lo.y * 255)), u8(math.ceil(hi.x * 255)), u8(math.ceil(hi.y * 255))}
    }
}

// The value of curve `id` at the share `life` (0..1) of the life: the two pixels around it mixed, as the shaders do with texelFetch (8 bit
// values over 255). A curve that is not in `curves` is white.
ParticleCurveSample :: proc(curves: ParticleCurves, id: int, life: f32) -> [4]f32 {
    if id < 1 || id > len(curves.rows) {
        return {1, 1, 1, 1}
    }
    row: ^[CURVE_WIDTH][4]u8 = &curves.rows[id - 1]
    x: f32 = clamp(life, 0, 1) * (CURVE_WIDTH - 1)
    i0: f32 = math.floor(x)
    f: f32 = x - i0
    i1: f32 = min(i0 + 1, CURVE_WIDTH - 1)
    a: [4]u8 = row[int(i0)]
    b: [4]u8 = row[int(i1)]
    va: [4]f32 = {f32(a.r), f32(a.g), f32(a.b), f32(a.a)} / 255
    vb: [4]f32 = {f32(b.r), f32(b.g), f32(b.b), f32(b.a)} / 255
    return va + (vb - va) * f
}

// Writes a curve row from its keys (sorted by `at`; before the first and after the last the value stays): pixel i is the value at
// i / (CURVE_WIDTH - 1) of the life, rounded to 8 bits.
ParticleCurveBake :: proc(row: ^[CURVE_WIDTH][4]u8, keys: []CurveKey) {
    assert(len(keys) > 0)
    for i in 0 ..< CURVE_WIDTH {
        at: f32 = f32(i) / (CURVE_WIDTH - 1)
        value: [4]f32 = keys[0].value
        for k in 1 ..< len(keys) {
            if at <= keys[k - 1].at {
                break
            }
            if at >= keys[k].at {
                value = keys[k].value
                continue
            }
            share: f32 = (at - keys[k - 1].at) / max(keys[k].at - keys[k - 1].at, 1e-6)
            value = keys[k - 1].value + (keys[k].value - keys[k - 1].value) * share
            break
        }
        for c in 0 ..< 4 {
            row[i][c] = u8(clamp(value[c], 0, 1) * 255 + 0.5)
        }
    }
}

// What the flags texel holds: facing, additive and the two curve ids (see GpuParticle.flags), taken apart as the shaders do.
@(private)
particleFlags :: proc(flags: f32) -> (facing: Facing, additive: f32, color_curve: int, size_curve: int) {
    curve_bits: f32 = math.floor(flags / 16)
    rest: f32 = flags - 16 * curve_bits
    facing_value: f32 = math.floor(rest / 4)
    return Facing(int(facing_value)), rest - 4 * facing_value, int(curve_bits) % CURVES_MAX, int(curve_bits) / CURVES_MAX
}

// Where a particle is `age` seconds after its spawn: the motion part of ParticleEvaluate, shared with the sort.
@(private)
particleMotion :: proc(p: GpuParticle, age: f32) -> (position, velocity: [3]f32) {
    a: [3]f32 = p.acceleration
    if p.drag > 0 {
        k: f32 = p.drag
        e: f32 = math.exp(-k * age)
        terminal: [3]f32 = a / k
        velocity = (p.velocity - terminal) * e + terminal
        position = p.position + terminal * age + (p.velocity - terminal) * ((1 - e) / k)
    } else {
        velocity = p.velocity + a * age
        position = p.position + p.velocity * age + a * (0.5 * age * age)
    }
    return
}

// Back to front order for big alpha sprites (smoke, dust), which show the order where they overlap; added light (fire, sparks) does not
// need it. The ring is drawn as it is otherwise: sorting costs a pass over the ring and an upload of every living particle each frame,
// so only a system that needs it pays (a second system for the smoke keeps the sparks in the cheap path).
//
// A counting sort, after gaussian_splats/sort.odin: O(n), stable, no comparisons, every buffer the caller's. The key is the depth along
// the view, LINEAR over this frame's range of living particles in SORT_BUCKETS steps (the splats sort uses 1/z, even in screen space;
// for particles a sprite near or behind the camera would then squeeze every other one into the first buckets). Two particles closer
// than the range / 4 096 along the view may swap. Nothing is culled: a particle behind the camera sorts as the nearest and draws
// nothing.
SORT_BUCKETS :: 4096

// The sort runs in lanes (ParticleSortPoolStart, on threads where there are any): each lane takes a run of ring slots and counts its own
// buckets, so the order is the same as on one thread, byte for byte. Under SORT_PARALLEL_MIN slots one lane does it all: waking the
// threads costs more than it saves.
SORT_LANES_MAX :: 8
SORT_PARALLEL_MIN :: 20000

// What a sort gives: whole particles (ParticleSystemSort, for a glue that draws a copy) or only their slots (ParticleSystemSortOrder, for a
// glue whose shader reads the ring through them: 4 bytes a particle instead of 128 to move and upload)
ParticleSortOutput :: enum { PARTICLES, ORDER }

// What a sort needs, for a ring of `capacity` slots (ParticleSortBuffersMake), and its result: `sorted[:count]` or `order[:count]`,
// farthest first.
ParticleSortBuffers :: struct {
    sorted: []GpuParticle, // PARTICLES: the living particles in back to front order, what a glue's sorted draw uploads
    order:  []f32,         // ORDER: their ring slots in back to front order, as floats (exact up to 16 777 216) for a float texture
    depth:  []f32,         // per ring slot: the depth along the view, +inf for a dead slot
    keys:   []u16,         // per ring slot: the bucket, SORT_DEAD for a dead slot
    counts: []u32,         // SORT_LANES_MAX * SORT_BUCKETS: each lane's bucket counts, then where its particles of a bucket go
}

ParticleSortBuffersMake :: proc(capacity: int, output: ParticleSortOutput = .PARTICLES, allocator := context.allocator) -> (b: ParticleSortBuffers) {
    assert(capacity <= 1 << 24, "a slot is kept as a float")
    switch output {
    case .PARTICLES: b.sorted = make([]GpuParticle, capacity, allocator)
    case .ORDER:     b.order = make([]f32, capacity, allocator)
    }
    b.depth = make([]f32, capacity, allocator)
    b.keys = make([]u16, capacity, allocator)
    b.counts = make([]u32, SORT_LANES_MAX * SORT_BUCKETS, allocator)
    return
}

ParticleSortBuffersDelete :: proc(b: ^ParticleSortBuffers, allocator := context.allocator) {
    delete(b.sorted, allocator)
    delete(b.order, allocator)
    delete(b.depth, allocator)
    delete(b.keys, allocator)
    delete(b.counts, allocator)
    b^ = {}
}

// Writes the living particles of `s` into `b.sorted`, farthest from `eye` along `forward` (the view direction, unit length) first, and
// answers how many. The ring is not changed (its dirty runs stay for the unsorted path). `pool` (ParticleSortPoolStart) splits the work
// over its threads; nil, on the web, or for a small ring it runs on the caller. The result is the same either way.
ParticleSystemSort :: proc(s: ^ParticleSystem, eye, forward: [3]f32, b: ^ParticleSortBuffers, pool: ^ParticleSortPool = nil) -> (count: int) {
    assert(len(b.sorted) >= s.high_water)
    return sortStart(s, eye, forward, b, pool, false)
}

// The same order as ParticleSystemSort, but only the ring slots of the particles go into `b.order` (made with `.ORDER`): what a shader
// that reads the ring through a list of slots needs (the Karl2D glue's DrawerDrawSorted). At 500 000 particles that is 2 MB to write and
// upload instead of 61 MB, and the ring itself keeps uploading only its spawns.
ParticleSystemSortOrder :: proc(s: ^ParticleSystem, eye, forward: [3]f32, b: ^ParticleSortBuffers, pool: ^ParticleSortPool = nil) -> (count: int) {
    assert(len(b.order) >= s.high_water)
    return sortStart(s, eye, forward, b, pool, true)
}

@(private)
sortStart :: proc(s: ^ParticleSystem, eye, forward: [3]f32, b: ^ParticleSortBuffers, pool: ^ParticleSortPool, order: bool) -> int {
    assert(len(b.depth) >= s.high_water && len(b.keys) >= s.high_water && len(b.counts) >= SORT_LANES_MAX * SORT_BUCKETS)
    if s.time >= s.last_death || s.high_water == 0 {
        return 0
    }
    job: SortJob = {s = s, eye = eye, forward = forward, b = b, lanes = 1, order = order}
    sortRun(&job, pool)
    return job.count
}

SORT_DEAD :: max(u16)

// One sort, shared by its lanes: each lane writes only its own slots, its own row of `b.counts` and its own entry of near/far, so the
// steps need no lock, only a barrier between them (sortRun)
@(private)
SortJob :: struct {
    s:           ^ParticleSystem,
    eye:         [3]f32,
    forward:     [3]f32,
    b:           ^ParticleSortBuffers,
    lanes:       int,
    lane_near:   [SORT_LANES_MAX]f32,
    lane_far:    [SORT_LANES_MAX]f32,
    order:       bool, // slots into b.order, else whole particles into b.sorted
    count:       int,
}

// The slots of lane `lane`: contiguous runs in lane order, so counting per lane keeps the slot order within a bucket
@(private)
sortSlots :: proc(job: ^SortJob, lane: int) -> (first, last: int) {
    n: int = job.s.high_water
    base: int = n / job.lanes
    extra: int = n % job.lanes
    first = lane * base + min(lane, extra)
    last = first + base + (1 if lane < extra else 0)
    return
}

// Step 1: the depth of every living particle of the lane's slots, and the lane's range
@(private)
sortDepths :: proc(job: ^SortJob, lane: int) {
    s: ^ParticleSystem = job.s
    b: ^ParticleSortBuffers = job.b
    eye: [3]f32 = job.eye
    forward: [3]f32 = job.forward
    near, far: f32 = math.F32_MAX, -math.F32_MAX
    first, last := sortSlots(job, lane)
    for slot in first ..< last {
        p: ^GpuParticle = &s.particles[slot]
        age: f32 = s.time - p.spawn_time
        if age < 0 || age >= p.lifetime {
            b.depth[slot] = math.INF_F32
            continue
        }
        position, _ := particleMotion(p^, age)
        d: f32 = (position.x - eye.x) * forward.x + (position.y - eye.y) * forward.y + (position.z - eye.z) * forward.z
        b.depth[slot] = d
        near, far = min(near, d), max(far, d)
    }
    job.lane_near[lane], job.lane_far[lane] = near, far
}

// Step 2 (after every lane's step 1): the keys of the lane's slots and its bucket counts; bucket 0 is the farthest, so the prefix sums
// hand out the first places to it
@(private)
sortKeys :: proc(job: ^SortJob, lane: int) {
    b: ^ParticleSortBuffers = job.b
    near, far: f32 = math.F32_MAX, -math.F32_MAX
    for l in 0 ..< job.lanes {
        near, far = min(near, job.lane_near[l]), max(far, job.lane_far[l])
    }
    scale: f32 = f32(SORT_BUCKETS - 1) / max(far - near, 1e-6)
    counts: []u32 = b.counts[lane * SORT_BUCKETS:][:SORT_BUCKETS]
    for &c in counts { c = 0 }
    first, last := sortSlots(job, lane)
    for slot in first ..< last {
        d: f32 = b.depth[slot]
        if d == math.INF_F32 {
            b.keys[slot] = SORT_DEAD
            continue
        }
        key: u16 = u16((far - d) * scale)
        b.keys[slot] = key
        counts[key] += 1
    }
}

// Step 3 (one lane, after every lane's step 2): where each lane's particles of a bucket start, bucket after bucket, lane after lane
@(private)
sortOffsets :: proc(job: ^SortJob) {
    b: ^ParticleSortBuffers = job.b
    total: u32 = 0
    for k in 0 ..< SORT_BUCKETS {
        for l in 0 ..< job.lanes {
            c: u32 = b.counts[l * SORT_BUCKETS + k]
            b.counts[l * SORT_BUCKETS + k] = total
            total += c
        }
    }
    job.count = int(total)
}

// Step 4 (after step 3): every living particle of the lane's slots to its place
@(private)
sortScatter :: proc(job: ^SortJob, lane: int) {
    b: ^ParticleSortBuffers = job.b
    particles: []GpuParticle = job.s.particles
    offsets: []u32 = b.counts[lane * SORT_BUCKETS:][:SORT_BUCKETS]
    first, last := sortSlots(job, lane)
    if job.order {
        for slot in first ..< last {
            key: u16 = b.keys[slot]
            if key == SORT_DEAD { continue }
            b.order[offsets[key]] = f32(slot)
            offsets[key] += 1
        }
        return
    }
    for slot in first ..< last {
        key: u16 = b.keys[slot]
        if key == SORT_DEAD { continue }
        b.sorted[offsets[key]] = particles[slot]
        offsets[key] += 1
    }
}

// The four steps on the caller, as one lane
@(private)
sortSerial :: proc(job: ^SortJob) {
    job.lanes = 1
    sortDepths(job, 0)
    sortKeys(job, 0)
    sortOffsets(job)
    sortScatter(job, 0)
}

// Frame time budget, after gaussian_splats/budget.odin: a scale for the spawn rates of the emitters (multiply each `rate` of
// ParticleSystemEmit and each burst count by it), so that a scene of many fires keeps its frame time. It sees only the time you give it,
// one number a frame (the GPU time of the particle draws, or the whole frame): the caller decides what goes in. A fixed part of that
// number that is already over the target (a scene the particles cannot make cheaper) sends the scale to `minimum`: feed it the
// particles' share where you can, or a target above that part.
//
// A particle costs for its whole life, so the time follows a change of the scale only after the lifetime of what is spawned: a correction
// every frame would keep shrinking while the old particles are still there, then overshoot back. The budget averages the time over
// `interval` seconds and corrects once per interval, by the square root of target / measured (the time is about proportional to the
// count), at most PARTICLE_BUDGET_GROW up and PARTICLE_BUDGET_SHRINK down, nothing inside PARTICLE_BUDGET_DEADBAND of the target.
// Give it an interval near the lifetime of the particles that cost the most (BudgetTest: steady at a third of the lifetime and at the
// whole of it; corrected every frame the same scene swung between the minimum and 1).
PARTICLE_BUDGET_GROW :: 1.25
PARTICLE_BUDGET_SHRINK :: 0.5
PARTICLE_BUDGET_DEADBAND :: 0.04

ParticleBudget :: struct {
    scale:     f32, // the spawn scale for this frame, minimum ..= 1
    minimum:   f32,
    target_ms: f32,
    interval:  f32, // seconds of measurements behind one correction
    elapsed:   f32,
    sum_ms:    f32,
    frames:    int,
    mean_ms:   f32, // the mean time of the last full interval (0 before the first), what the last correction was made from
}

ParticleBudgetMake :: proc(target_ms: f32, interval: f32 = 0.5, minimum: f32 = 0.05) -> ParticleBudget {
    assert(target_ms > 0 && interval > 0 && minimum > 0 && minimum <= 1)
    return {scale = 1, minimum = minimum, target_ms = target_ms, interval = interval}
}

// Takes the time of the last frame (`measured_ms`, whatever the caller measures) and its length (`delta_time`, seconds) and answers the
// spawn scale for the next one.
ParticleBudgetUpdate :: proc(b: ^ParticleBudget, measured_ms: f32, delta_time: f32) -> f32 {
    b.elapsed += delta_time
    b.sum_ms += measured_ms
    b.frames += 1
    if b.elapsed < b.interval {
        return b.scale
    }
    mean: f32 = b.sum_ms / f32(b.frames)
    b.elapsed, b.sum_ms, b.frames, b.mean_ms = 0, 0, 0, mean
    if abs(mean / b.target_ms - 1) <= PARTICLE_BUDGET_DEADBAND {
        return b.scale
    }
    ratio: f32 = PARTICLE_BUDGET_GROW
    if mean > 1e-6 {
        ratio = clamp(math.sqrt(b.target_ms / mean), PARTICLE_BUDGET_SHRINK, PARTICLE_BUDGET_GROW)
    }
    b.scale = clamp(b.scale * ratio, b.minimum, 1)
    return b.scale
}

// The GLSL of the vertex arithmetic (`particle_vertex`), for a glue's shader to include
PARTICLE_GLSL :: #load("shaders/particle.glsl", string)

// Soft particles: the depth packing and the fade of the fragment shaders (shaders/particle_depth.glsl, the same line by line below)
PARTICLE_DEPTH_GLSL :: #load("shaders/particle_depth.glsl", string)

// Depth along the view direction as the 24 bits of rgb that the depth shaders of the glues write (`far` is 1, cleared white)
ParticleDepthPack :: proc(depth: f32, far: f32) -> [3]u8 {
    assert(far > 0)
    v: f32 = math.floor(clamp(depth / far, 0, 1) * 16777215)
    r: f32 = math.floor(v / 65536)
    g: f32 = math.floor((v - r * 65536) / 256)
    b: f32 = v - r * 65536 - g * 256
    return {u8(r), u8(g), u8(b)}
}

ParticleDepthUnpack :: proc(texel: [3]u8, far: f32) -> f32 {
    return (f32(texel.r) * 65536 + f32(texel.g) * 256 + f32(texel.b)) / 16777215 * far
}

// The scene's depth from the red channel and the rgb of a depth texel, by its form (`particle_scene_depth`): 1 packed (`ParticleDepthUnpack`),
// 2 red as a share of `far`, 3 red is the view depth (rendering's scene drawers), 0 or less the sky (1e9)
ParticleSceneDepth :: proc(red: f32, packed: [3]u8, form: int, far: f32) -> f32 {
    switch form {
    case 3: return red if red > 0 else 1e9
    case 2: return red * far
    }
    return ParticleDepthUnpack(packed, far)
}

// The colour a fragment writes before its alpha (`particle_light`): `mode` 0 the display colour, 1 linear light, 2 linear and lit by
// `light` (render_scene.FrameDiffuseLight), the `additive` share left as emitted light
ParticleLight :: proc(c: [3]f32, mode: int, light: [3]f32, additive: f32) -> [3]f32 {
    if mode == 0 { return c }
    lin: [3]f32 = ParticleLinear(c)
    if mode == 1 { return lin }
    return lin * (light + (1 - light) * additive)
}

// A display colour (sRGB) as linear light (`particle_linear`): the particle colours are display colours, a float target tone mapped after
// the draw takes linear light
ParticleLinear :: proc(c: [3]f32) -> [3]f32 {
    out: [3]f32
    for v, i in c {
        out[i] = v / 12.92 if v < 0.04045 else math.pow((v + 0.055) / 1.055, 2.4)
    }
    return out
}

// How much of a fragment at view depth `depth` is left where the scene is at `scene_depth`. The sprite stands for a puff that reaches
// `reach` in front of and behind its quad along the pixel's ray (`ParticleSoftReach`): the soft edge starts at the puff's near face and
// is `softness + 2 * reach` long, so a big smoke puff is cut by the part of it in front of the scene, not by its centre, and a small spark
// is hardly faded at all. A reach of 0 is the flat card (0 at the quad, 1 from `softness` in front). A softness of 0 is off (the depth test
// alone, a hard edge). GROUND facing particles are left out by the shaders: they lie on the surface.
ParticleSoftFade :: proc(scene_depth: f32, depth: f32, reach: f32, softness: f32) -> f32 {
    if softness <= 0 { return 1 }
    t: f32 = clamp((scene_depth - (depth - reach)) / (softness + 2 * reach), 0, 1)
    return t * t * (3 - 2 * t)
}

// Half the depth of a sprite's puff along the ray through quad position `corner` (-1..1, the quad's corners are (+-1, +-1)): a ball whose
// radius is `thickness` times half the sprite's `size`, so the chord is longest at the middle and 0 from the inscribed circle outward.
// `thickness` 0 is a flat card; 1 a puff as deep as it is wide.
ParticleSoftReach :: proc(size: f32, thickness: f32, corner: [2]f32) -> f32 {
    return thickness * 0.5 * size * math.sqrt(max(1 - corner.x * corner.x - corner.y * corner.y, 0))
}

// The vertex shaders draw a thick sprite's quad at the near face of its puff: each vertex at view depth `w` is moved toward the eye by this
// factor along its own ray, so the quad covers the same pixels, and the depth test cuts the puff where `ParticleSoftFade` is 0 (at its
// centre the test would cut a puff that touches the scene at half strength: a hard edge). At most half way to the eye, for a camera inside.
ParticleSoftPush :: proc(w: f32, radius: f32) -> f32 {
    return max(w - radius, 0.5 * w) / max(w, 1e-6)
}

// The half resolution pass: the GLSL of its depth test and upsample (shaders/particle_half.glsl, the same line by line below), for a glue's shaders to include
PARTICLE_HALF_GLSL :: #load("shaders/particle_half.glsl", string)

// Depths within this share of a pixel's depth are one surface to the half pass (a 2 x 2 block of a slanted ground spans about 1.5 % at a grazing view)
PARTICLE_HALF_SAME :: f32(0.03)

// The depth test of the half pass, which has no depth buffer of the scene at its size: a fragment at view depth `depth` is behind the scene
// when it lies past `scene_depth`, the NEAREST depth of its 2 x 2 block, by more than PARTICLE_HALF_SAME of it (the bias keeps a decal on a
// slanted ground). Only for what the soft fade does not hide: GROUND facing particles, and every particle at softness 0.
ParticleHalfHidden :: proc(scene_depth: f32, depth: f32) -> bool {
    return depth > scene_depth * (1 + PARTICLE_HALF_SAME)
}

// The composite of the half pass at a full pixel of view depth `depth`: `depths` and `colours` are the four half pixels around it (x0 y0,
// x1 y0, x0 y1, x1 y1), `f` the bilinear weights between them. Where all four are the pixel's surface the colours are mixed bilinearly,
// at an edge only those of the surface nearest to the pixel's depth (nearest depth upsampling: the smoke behind a crate does not bleed onto
// the crate; one half pixel alone showed thin sparks as 2 x 2 blocks along the ground's far edge).
ParticleHalfUpsample :: proc(depth: f32, depths: [4]f32, colours: [4][4]f32, f: [2]f32) -> [4]f32 {
    diff: [4]f32 = {abs(depths[0] - depth), abs(depths[1] - depth), abs(depths[2] - depth), abs(depths[3] - depth)}
    most: f32 = max(max(diff[0], diff[1]), max(diff[2], diff[3]))
    if most <= PARTICLE_HALF_SAME * depth {
        top: [4]f32 = colours[0] + (colours[1] - colours[0]) * f.x
        bottom: [4]f32 = colours[2] + (colours[3] - colours[2]) * f.x
        return top + (bottom - top) * f.y
    }
    least: f32 = min(min(diff[0], diff[1]), min(diff[2], diff[3]))
    bilinear: [4]f32 = {(1 - f.x) * (1 - f.y), f.x * (1 - f.y), (1 - f.x) * f.y, f.x * f.y}
    sum: [4]f32
    total: f32 = 0
    for d, i in diff {
        if d > least + PARTICLE_HALF_SAME * depth { continue }
        sum += colours[i] * bilinear[i]
        total += bilinear[i]
    }
    return sum / max(total, 1e-6)
}

// Where corner (-1..1, y up) of a living particle's quad is in the world: the placement of the vertex shader. `cam_right` and `cam_up` are
// the camera's unit axes, `cam_pos` its position.
ParticleCorner :: proc(state: ParticleState, quad_corner: [2]f32, cam_right, cam_up, cam_pos: [3]f32) -> [3]f32 {
    corner: [2]f32 = ParticleTrimCorner(state, quad_corner) if state.box != {} else quad_corner
    switch state.facing {
    case .GROUND:
        right: [3]f32 = {math.cos(state.rotation), 0, -math.sin(state.rotation)}
        forward: [3]f32 = {math.sin(state.rotation), 0, math.cos(state.rotation)}
        return state.position + (right * corner.x + forward * corner.y) * (state.size * 0.5)
    case .VELOCITY:
        v: [3]f32 = state.velocity
        speed: f32 = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
        axis: [3]f32 = v / speed if speed > 1e-5 else cam_up
        side: [3]f32 = cross3(axis, state.position - cam_pos)
        side_length: f32 = math.sqrt(side.x * side.x + side.y * side.y + side.z * side.z)
        side = side / side_length if side_length > 1e-6 else cam_right
        long_side: f32 = state.size + speed * state.rotation
        return state.position + side * (corner.x * state.size * 0.5) + axis * (corner.y * long_side * 0.5)
    case .CAMERA:
    }
    c: f32 = math.cos(state.rotation)
    s: f32 = math.sin(state.rotation)
    turned: [2]f32 = {corner.x * c - corner.y * s, corner.x * s + corner.y * c}
    return state.position + (cam_right * turned.x + cam_up * turned.y) * (state.size * 0.5)
}

// The UV rect of frame 0 of a sprite (pixels to 0..1 of the atlas).
SpriteUv :: proc(atlas_size: [2]f32, rect: [4]f32) -> [4]f32 {
    return {rect.x / atlas_size.x, rect.y / atlas_size.y, rect.z / atlas_size.x, rect.w / atlas_size.y}
}

@(private)
markDirty :: proc(s: ^ParticleSystem, slot: int) {
    capacity: int = len(s.particles)
    if s.dirty_count == 0 {
        s.dirty_first, s.dirty_count = slot, 1
        return
    }
    // grow the run to take the slot in, the short way round the ring
    end: int = (s.dirty_first + s.dirty_count) % capacity
    after: int = (slot - s.dirty_first + capacity) % capacity
    if after < s.dirty_count {
        return
    }
    grow_end: int = (slot - end + capacity) % capacity + 1
    grow_start: int = (s.dirty_first - slot + capacity) % capacity
    if grow_end <= grow_start {
        s.dirty_count += grow_end
    } else {
        s.dirty_first = slot
        s.dirty_count += grow_start
    }
    s.dirty_count = min(s.dirty_count, capacity)
}

// The slot still holds a living particle of the burst: its spawn time is in the burst's window (moved by the rebases since), so a later
// spawn into the slot is not taken for it.
@(private)
burstHolds :: proc(s: ^ParticleSystem, burst: ParticleBurst, p: GpuParticle) -> bool {
    shift: f32 = f32(s.rebases - burst.rebases) * REBASE_TIME
    age: f32 = s.time - p.spawn_time
    return p.spawn_time >= burst.born_min - shift - 1e-3 && p.spawn_time <= burst.born_max - shift + 1e-3 && age < p.lifetime
}

@(private)
random01 :: proc(s: ^ParticleSystem) -> f32 {
    // xorshift64*: repeatable per system, no global state
    s.rng ~= s.rng >> 12
    s.rng ~= s.rng << 25
    s.rng ~= s.rng >> 27
    return f32((s.rng * 0x2545F4914F6CDD1D) >> 40) / f32(1 << 24)
}

@(private)
pick :: proc(s: ^ParticleSystem, r: Range) -> f32 {
    return r[0] + (r[1] - r[0]) * random01(s)
}

@(private)
particleMake :: proc(s: ^ParticleSystem, params: SpawnParams, born: f32) -> GpuParticle {
    p: GpuParticle
    offset: [3]f32
    switch params.shape {
    case .POINT:
    case .SPHERE:
        offset = randomUnit(s) * (params.extent.x * math.cbrt(random01(s)))
    case .SHELL:
        offset = randomUnit(s) * params.extent.x
    case .BOX:
        offset = {(random01(s) * 2 - 1) * params.extent.x, (random01(s) * 2 - 1) * params.extent.y, (random01(s) * 2 - 1) * params.extent.z}
    case .DISC:
        angle: f32 = random01(s) * math.TAU
        radius: f32 = params.extent.x * math.sqrt(random01(s))
        offset = {math.cos(angle) * radius, 0, math.sin(angle) * radius}
    }
    p.position = params.position + offset
    p.spawn_time = born
    p.velocity = randomCone(s, params.direction, params.spread) * pick(s, params.speed) + params.velocity_add
    p.lifetime = max(pick(s, params.lifetime), 1e-4)
    p.acceleration = params.acceleration
    p.drag = params.drag
    share: f32 = random01(s)
    p.color_start = params.color_start[0] + (params.color_start[1] - params.color_start[0]) * share
    p.color_end = params.color_end[0] + (params.color_end[1] - params.color_end[0]) * share
    p.size_start = pick(s, params.size_start)
    p.size_end = pick(s, params.size_end) if params.size_end != {} else p.size_start
    if params.facing == .VELOCITY {
        p.rotation = params.stretch
    } else {
        p.rotation = pick(s, params.rotation)
        p.spin = pick(s, params.spin)
    }
    sprite: Sprite = params.sprite
    frames: int = max(sprite.frame_count, 1)
    columns: int = sprite.columns if sprite.columns > 0 else frames
    p.frame_rect = SpriteUv(s.atlas_size, sprite.rect)
    p.frame_count = f32(frames)
    assert(columns < TRIM_STEP && sprite.trim >= 0 && sprite.trim + frames - 1 <= TRIMS_MAX)
    p.frame_columns = f32(columns + TRIM_STEP * sprite.trim)
    p.frame_rate = sprite.frame_rate
    if sprite.random_frame && frames > 1 {
        frame: int = min(int(random01(s) * f32(frames)), frames - 1)
        p.frame_rect.x += f32(frame % columns) * p.frame_rect.z
        p.frame_rect.y += f32(frame / columns) * p.frame_rect.w
        p.frame_count, p.frame_rate = 1, 0
        // the frame is fixed at the spawn, so is its trim box
        p.frame_columns = f32(1 + TRIM_STEP * (sprite.trim + frame if sprite.trim > 0 else 0))
    }
    assert(params.color_curve >= 0 && params.color_curve < CURVES_MAX && params.size_curve >= 0 && params.size_curve < CURVES_MAX)
    // the flags stay under 4096, so the additive share keeps 1/2048 in the float
    p.flags = 16 * f32(params.color_curve + CURVES_MAX * params.size_curve) + 4 * f32(params.facing) + clamp(params.additive, 0, 1)
    return p
}

@(private)
randomUnit :: proc(s: ^ParticleSystem) -> [3]f32 {
    z: f32 = random01(s) * 2 - 1
    angle: f32 = random01(s) * math.TAU
    r: f32 = math.sqrt(max(1 - z * z, 0))
    return {r * math.cos(angle), r * math.sin(angle), z}
}

// A direction in the cone of half angle `spread` around `direction`, evenly over the cone's cap.
@(private)
randomCone :: proc(s: ^ParticleSystem, direction: [3]f32, spread: f32) -> [3]f32 {
    length: f32 = math.sqrt(direction.x * direction.x + direction.y * direction.y + direction.z * direction.z)
    if length < 1e-6 {
        return randomUnit(s)
    }
    axis: [3]f32 = direction / length
    cos_max: f32 = math.cos(clamp(spread, 0, math.PI))
    z: f32 = 1 - random01(s) * (1 - cos_max)
    angle: f32 = random01(s) * math.TAU
    r: f32 = math.sqrt(max(1 - z * z, 0))
    // a frame around the axis
    helper: [3]f32 = {0, 1, 0} if abs(axis.y) < 0.9 else {1, 0, 0}
    side: [3]f32 = normalize3(cross3(helper, axis))
    up: [3]f32 = cross3(axis, side)
    return axis * z + side * (r * math.cos(angle)) + up * (r * math.sin(angle))
}

@(private)
cross3 :: proc(a, b: [3]f32) -> [3]f32 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

@(private)
normalize3 :: proc(v: [3]f32) -> [3]f32 {
    length: f32 = math.sqrt(v.x * v.x + v.y * v.y + v.z * v.z)
    return v / length if length > 0 else v
}

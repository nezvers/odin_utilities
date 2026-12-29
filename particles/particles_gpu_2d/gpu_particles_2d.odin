package gpu_particles_2d

// 2D particles that live on the graphics card: what `particles_cpu_2d` does (a frame strip over the life, position, velocity, rotation,
// scale with flips, origin, a tint) with the work moved into the vertex shader. The CPU writes a particle ONCE, when it is spawned; the shader
// works out where it is and which frame it shows from its age alone, so a frame costs no CPU per particle, uploads only what was spawned, and
// every particle of a system is ONE draw call however different the bursts in it are (each particle carries its own look).
//
// Coordinates are pixels of the 2D world, y down, as the 2D drawing of raylib and Karl2D. The ring, the bursts and the dirty runs work as in
// `particles_gpu_3d` (keep the two the same: a fix in one belongs in the other). `ParticleEvaluate` is the shader's arithmetic on the CPU.

import "core:math"

// Bytes of one particle on the GPU: six 16 byte rows of floats
PARTICLE_BYTES :: 96

// The frame rect, the strip and the tints are whole numbers packed into floats, each below 2^24 so a float holds it exactly: the record
// reaches the shader through float textures as well (the Karl2D layer), where bit patterns of bytes (NaN, denormals) need not survive.
// A frame rect is therefore whole pixels below ATLAS_LIMIT.
ATLAS_LIMIT :: 4096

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

// `GpuParticle.flags`
FLAG_FADE :: 1 // the alpha rises and falls over the life (4t(1-t) times the tint's alpha), the curve of the CPU dust demo

// One particle as the shader reads it. Written by `ParticleSystemSpawn`, read only after that.
GpuParticle :: struct {
    position:      [2]f32, // row 0: where it started, pixels
    velocity:      [2]f32, //        pixels per second
    acceleration:  [2]f32, // row 1: constant acceleration (gravity, wind)
    drag:          f32,    //        velocity falls by e^(-drag * age) towards acceleration / drag (0: none)
    spawn_time:    f32,    //        system time of the spawn
    lifetime:      f32,    // row 2: seconds; age >= lifetime is dead (drawn as nothing)
    rotation:      f32,    //        radians at birth, clockwise on the screen (y down)
    spin:          f32,    //        radians per second
    scale_end:     f32,    //        the scale at death is scale * scale_end, linear in between
    scale:         [2]f32, // row 3: frame size times this on the screen; negative flips that axis (as the CPU library)
    origin:        [2]f32, //        the pivot inside the frame, pixels of the frame from its top left (rotation and position are about it)
    frame_rate:    f32,    // row 4: frames per second, looping; 0: the frames are spread over the lifetime (the CPU library's way)
    frame_at:      f32,    //        frame 0's top left in the atlas: x + y * ATLAS_LIMIT (pixels); frame n is n frames on, wrapping rows
    frame_size:    f32,    //        width + height * ATLAS_LIMIT
    frame_layout:  f32,    //        frame count + frames per row * 65536
    color_start:   f32,    // row 5: tint at birth, r + g * 256 + b * 65536
    color_end:     f32,    //        tint at death, linear in between
    alphas:        f32,    //        alpha at birth + alpha at death * 256 + flags * 65536
    curves:        f32,    //        colour curve + size curve * CURVES_MAX + TRIM_STEP * the trim id of frame 0 (0: linear, untrimmed; ParticleCurves)
}
#assert(size_of(GpuParticle) == PARTICLE_BYTES)

// Curves over the life beyond linear (as particles_gpu_3d has them): a curve is a row of CURVE_WIDTH pixels in the system's atlas (still one
// texture, one draw). The shader reads the two pixels around the life with texelFetch and mixes them itself, so the CPU (`ParticleEvaluate`)
// does the same arithmetic on the same bytes. A colour curve multiplies the tint of `color_start`..`color_end` (before the fade of FLAG_FADE);
// a size curve's red channel is the share from the scale to `scale * scale_end` (in place of the life). Curve 0 is linear; 1..CURVES_MAX-1
// are the rows below `ParticleCurves.origin`.
CURVE_WIDTH :: 32
CURVES_MAX :: 16

// The curve rows as they are in the atlas: row k-1 is curve k, at pixel (origin.x, origin.y + k - 1). The caller bakes them
// (`ParticleCurveBake`), copies them into the atlas and hands the same bytes to the system (`ParticleSystem.curves`) and the glue (the origin).
ParticleCurves :: struct {
    origin: [2]f32,
    rows:   [][CURVE_WIDTH][4]u8,
    // the trim table (`ParticleTrimBake`, as particles_gpu_3d has it): entry k (trim id k + 1) at pixel (trim_origin.x + k, trim_origin.y),
    // the box of a sprite frame's drawn texels as shares of the frame (x0, y0, x1, y1 over 255, rows down). A quad is drawn over that box
    // only, so the empty part of a sprite costs no fill (a round puff a fifth of its quad, a spark or shard most of it).
    trim_origin: [2]f32,
    trims:       [][4]u8,
}

// `GpuParticle.curves` holds the curve ids below this and the trim id above it (trim ids under 65536: under 2^24, exact in a float)
TRIM_STEP :: CURVES_MAX * CURVES_MAX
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
    CIRCLE, // inside a circle of `extent.x`
    RING,   // on a circle of `extent.x`
    RECT,   // inside a rectangle of half sizes `extent`
}

// The frame strip a spawn uses, in pixels of the system's atlas (the CPU library's `tex_pos` as a strip). One atlas for every effect of a
// system is what keeps them in one draw call.
Sprite :: struct {
    rect:         [4]f32, // frame 0: x, y, width, height in pixels
    frame_count:  int,    // 0 or 1: a still picture
    columns:      int,    // frames per row of the strip (0: all in one row)
    trim:         int,    // the trim id of frame 0 (frame n is trim + n, ParticleTrimBake); 0: the quad covers the whole frame
    frame_rate:   f32,    // frames per second, looping; 0: spread over the lifetime
    random_frame: bool,   // each particle shows one frame picked at random, not an animation
}

// What one spawn call gives its particles: every particle picks its own values from the ranges, so two spawns with different params are two
// different effects in the same draw call.
SpawnParams :: struct {
    position:       [2]f32,
    shape:          SpawnShape,
    extent:         [2]f32,
    direction:      [2]f32,    // main direction of the start velocity (zero: every direction)
    spread:         f32,       // half angle around `direction`, radians (PI: every direction)
    speed:          Range,     // pixels per second
    velocity_add:   [2]f32,    // added to every start velocity (what the emitter itself moves with)
    acceleration:   [2]f32,
    drag:           f32,
    lifetime:       Range,
    color_start:    [2][4]u8,  // the birth tint is picked between these two
    color_end:      [2][4]u8,  // the death tint, with the same share as the birth tint
    fade:           bool,      // FLAG_FADE: alpha 0 at both ends, the tint's alpha in the middle
    scale:          Range,     // the same for both axes
    scale_end:      f32,       // scale at death = scale * scale_end (0: no change)
    flip_x, flip_y: bool,      // mirror the frame (a negative scale)
    random_flip:    bool,      // each particle mirrors x and y at random (variety from one frame)
    rotation:       Range,     // radians
    rotation_steps: int,       // 0: any rotation of the range; N: one of N even steps of a turn (4: pixel art that only turns by 90 degrees)
    spin:           Range,     // radians per second
    origin:         [2]f32,    // pivot inside the frame, pixels of the frame
    sprite:         Sprite,
    color_curve:    int,       // 0: linear; 1..CURVES_MAX-1: that row of ParticleSystem.curves multiplies the tint over the life
    size_curve:     int,       // 0: linear; else the red channel of that row is the share from the scale to scale * scale_end
}

// What to do when the next slot of the ring still holds a living particle.
WhenFull :: enum u8 {
    REFUSE,         // step over it to the next dead slot; with none in the whole ring the spawn stops (`refused` counts)
    REPLACE_OLDEST, // the living particle is ended and replaced
}

// A run of particles of one spawn call. Move or end it as one thing; a slot reused by a later spawn is left alone.
ParticleBurst :: struct {
    first, count:       int,
    span:               int,     // slots from `first` the particles lie in (more than `count` where living particles were stepped over)
    born_min, born_max: f32,     // the spawn times of its particles lie in this window
    rebases:            int,
}

ParticleSystem :: struct {
    particles:  []GpuParticle, // the caller's ring, what the GPU draws
    next:       int,
    high_water: int,           // slots ever written: the instance count to draw
    time:       f32,
    rng:        u64,
    when_full:  WhenFull,
    refused:    int,
    replaced:   int,
    last_death: f32,
    block_slots: int,          // slots a block covers (the ring over PARTICLE_BLOCKS, rounded up)
    block_death: [PARTICLE_BLOCKS]f32, // the latest death of a particle written into each block: past it the block holds nothing living
    curves:     ParticleCurves, // the curve rows of the atlas (SpawnParams.color_curve, size_curve), for ParticleEvaluate on the CPU
    dirty_first, dirty_count: int,
    rebased:    bool,
    rebases:    int,
}

// Writes the frame strip of a particle (rect in whole pixels below ATLAS_LIMIT, count 1..65535, columns 1..255).
ParticleSetFrames :: proc(p: ^GpuParticle, rect: [4]f32, count, columns: int, rate: f32) {
    assert(rect.x >= 0 && rect.y >= 0 && rect.z >= 1 && rect.w >= 1, "a frame rect lies in the atlas")
    assert(rect.x + rect.z <= ATLAS_LIMIT && rect.y + rect.w <= ATLAS_LIMIT, "the atlas is at most ATLAS_LIMIT pixels")
    assert(count >= 1 && count <= 65535 && columns >= 1 && columns <= 255)
    r: [4]f32 = {math.round(rect.x), math.round(rect.y), math.round(rect.z), math.round(rect.w)}
    p.frame_at = r.x + r.y * ATLAS_LIMIT
    p.frame_size = r.z + r.w * ATLAS_LIMIT
    p.frame_layout = f32(count + columns * 65536)
    p.frame_rate = rate
}

// The frame strip of a particle as ParticleSetFrames was given it.
ParticleFrames :: proc(p: GpuParticle) -> (rect: [4]f32, count, columns: int) {
    y: f32 = math.floor(p.frame_at / ATLAS_LIMIT)
    h: f32 = math.floor(p.frame_size / ATLAS_LIMIT)
    rect = {p.frame_at - y * ATLAS_LIMIT, y, p.frame_size - h * ATLAS_LIMIT, h}
    layout: int = int(p.frame_layout)
    return rect, layout % 65536, layout / 65536
}

// Writes the tints and the flags (FLAG_FADE) of a particle.
ParticleSetColors :: proc(p: ^GpuParticle, start, end: [4]u8, flags: u8) {
    p.color_start = f32(int(start.r) + int(start.g) * 256 + int(start.b) * 65536)
    p.color_end = f32(int(end.r) + int(end.g) * 256 + int(end.b) * 65536)
    p.alphas = f32(int(start.a) + int(end.a) * 256 + int(flags) * 65536)
}

// The tints and flags of a particle as ParticleSetColors was given them.
ParticleColors :: proc(p: GpuParticle) -> (start, end: [4]u8, flags: u8) {
    unpack :: proc(v: f32) -> [3]u8 {
        n: int = int(v)
        return {u8(n % 256), u8(n / 256 % 256), u8(n / 65536)}
    }
    alphas: int = int(p.alphas)
    s: [3]u8 = unpack(p.color_start)
    e: [3]u8 = unpack(p.color_end)
    return {s.r, s.g, s.b, u8(alphas % 256)}, {e.r, e.g, e.b, u8(alphas / 256 % 256)}, u8(alphas / 65536)
}

// The particle at one moment, the arithmetic of the vertex shader.
ParticleState :: struct {
    alive:    bool,
    age, t:   f32,
    position: [2]f32,
    velocity: [2]f32,
    color:    [4]f32, // 0..1
    scale:    [2]f32,
    rotation: f32,
    frame:    int,
    rect:     [4]f32, // the frame's rect in the atlas, pixels
    box:      [4]f32, // the part of the frame that is drawn, shares of it (x0, y0, x1, y1, rows down); the whole frame without a trim
    trimmed:  bool,   // the box came from the trim table (an empty frame's box is all zero: a quad of no area)
}

// Gets a system ready on `buffer` (the ring: its length is the most particles alive at once); `seed` makes the random picks repeatable.
ParticleSystemInit :: proc(s: ^ParticleSystem, buffer: []GpuParticle, seed: u64 = 1, when_full: WhenFull = .REFUSE) {
    assert(len(buffer) > 0)
    s^ = {particles = buffer, rng = seed if seed != 0 else 1, when_full = when_full}
    s.block_slots = (len(buffer) + PARTICLE_BLOCKS - 1) / PARTICLE_BLOCKS
    for &p in buffer {
        p = {}
    }
}

// Advances the system time; every REBASE_TIME seconds the living particles' spawn times move back (all of them are written again).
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

ParticleSystemSpawn :: proc(s: ^ParticleSystem, params: SpawnParams, count: int) -> ParticleBurst {
    return ParticleSystemSpawnAt(s, params, count, 0, 0)
}

// As ParticleSystemSpawn, the particles born `back` seconds ago and spread evenly over the `spread` seconds before that (a stream between
// two frames, so it has no clumps at the frame rate).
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

// For a stream: how many particles to spawn this frame at `rate` per second, keeping the fraction in `carry` between frames.
ParticleEmitCount :: proc(rate, delta_time: f32, carry: ^f32) -> int {
    carry^ += rate * delta_time
    whole: f32 = math.floor(carry^)
    carry^ -= whole
    return int(whole)
}

// Spawns this frame's share of a stream of `rate` particles per second, spread over the frame; `carry` is the emitter's own.
ParticleSystemEmit :: proc(s: ^ParticleSystem, params: SpawnParams, rate, delta_time: f32, carry: ^f32) -> ParticleBurst {
    count: int = ParticleEmitCount(rate, delta_time, carry)
    if count == 0 {
        return {first = s.next, born_min = s.time, born_max = s.time, rebases = s.rebases}
    }
    return ParticleSystemSpawnAt(s, params, count, 0, delta_time)
}

// Moves the living particles of a burst by `offset`. Slots a later spawn took are left alone.
ParticleBurstMove :: proc(s: ^ParticleSystem, burst: ParticleBurst, offset: [2]f32) {
    for i in 0 ..< burst.span {
        slot: int = (burst.first + i) % len(s.particles)
        p: ^GpuParticle = &s.particles[slot]
        if burstHolds(s, burst, p^) {
            p.position += offset
            markDirty(s, slot)
        }
    }
}

// Ends the living particles of a burst now.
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

// Ends every particle. The whole ring is dirty.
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

// The slots written since the last ParticleSystemClean, as up to two runs of the ring (first, count).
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

ParticleSystemDirtyBytes :: proc(s: ^ParticleSystem) -> int {
    return s.dirty_count * PARTICLE_BYTES
}

// After the glue uploaded the dirty runs.
ParticleSystemClean :: proc(s: ^ParticleSystem) {
    s.dirty_first, s.dirty_count = s.next, 0
    s.rebased = false
}

// How many instances a draw needs; 0: nothing living, skip the draw call.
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

// Living particles, counted on the CPU (for a HUD or a test).
ParticleSystemAlive :: proc(s: ^ParticleSystem) -> int {
    alive: int = 0
    for p in s.particles[:s.high_water] {
        if slotAlive(s, p) {
            alive += 1
        }
    }
    return alive
}

// The particle at system time `time`: the vertex shader's arithmetic, kept the same line by line (shaders/particle_2d.glsl).
// `curves`: the rows of the atlas a particle's curves are read from (`ParticleSystem.curves`); without them a particle with curves is linear here.
ParticleEvaluate :: proc(p: GpuParticle, time: f32, curves: ParticleCurves = {}) -> (state: ParticleState) {
    age: f32 = time - p.spawn_time
    if age < 0 || age >= p.lifetime {
        return
    }
    state.alive = true
    state.age = age
    state.t = age / p.lifetime
    a: [2]f32 = p.acceleration
    if p.drag > 0 {
        k: f32 = p.drag
        e: f32 = math.exp(-k * age)
        terminal: [2]f32 = a / k
        state.velocity = (p.velocity - terminal) * e + terminal
        state.position = p.position + terminal * age + (p.velocity - terminal) * ((1 - e) / k)
    } else {
        state.velocity = p.velocity + a * age
        state.position = p.position + p.velocity * age + a * (0.5 * age * age)
    }
    start8, end8, flags := ParticleColors(p)
    start: [4]f32 = {f32(start8.r), f32(start8.g), f32(start8.b), f32(start8.a)} / 255
    end: [4]f32 = {f32(end8.r), f32(end8.g), f32(end8.b), f32(end8.a)} / 255
    trim: int = int(p.curves) / TRIM_STEP
    color_curve: int = int(p.curves) % CURVES_MAX
    size_curve: int = int(p.curves) / CURVES_MAX % CURVES_MAX
    state.color = start + (end - start) * state.t
    if color_curve > 0 {
        state.color *= ParticleCurveSample(curves, color_curve, state.t)
    }
    if flags & FLAG_FADE != 0 {
        state.color.a *= clamp(4 * state.t * (1 - state.t), 0, 1)
    }
    size_share: f32 = state.t
    if size_curve > 0 && size_curve <= len(curves.rows) {
        size_share = ParticleCurveSample(curves, size_curve, state.t).r
    }
    state.scale = p.scale * (1 + (p.scale_end - 1) * size_share)
    state.rotation = p.rotation + p.spin * age
    rect, count, columns_n := ParticleFrames(p)
    frames: f32 = max(f32(count), 1)
    frame: f32
    if p.frame_rate > 0 {
        frame = math.mod(math.floor(age * p.frame_rate), frames)
    } else {
        frame = min(math.floor(state.t * frames), frames - 1)
    }
    columns: f32 = max(f32(columns_n), 1)
    row: f32 = math.floor(frame / columns)
    state.frame = int(frame)
    state.rect = {rect.x + (frame - row * columns) * rect.z, rect.y + row * rect.w, rect.z, rect.w}
    state.box = {0, 0, 1, 1}
    entry: int = trim - 1 + int(frame)
    if trim > 0 && entry < len(curves.trims) {
        b: [4]u8 = curves.trims[entry]
        state.box = {f32(b[0]), f32(b[1]), f32(b[2]), f32(b[3])} / 255
        state.trimmed = true
    }
    return
}

// Writes the trim boxes of a sprite's frames into `out` (one entry a frame, frame_count of them; the sprite's `trim` is the id of the first,
// its index + 1): the box of the texels with alpha, half a texel wider on each side (what bilinear sampling still reaches), as shares of the
// frame rounded outward to 1/255. A frame with nothing drawn gets an empty box (a quad of no area). `pixels` is the RGBA8 atlas, `width` its
// width in pixels. The same as particles_gpu_3d's.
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

// The GLSL of the vertex arithmetic (`particle_vertex_2d`), for a glue's shader to include
PARTICLE_2D_GLSL :: #load("shaders/particle_2d.glsl", string)

// Where corner (0..1, 0 = the frame's top left) of a living particle's quad is, and which atlas pixel it samples: the placement of the vertex
// shader (raylib's DrawTexturePro with the CPU library's flips). `snap` > 0 rounds the position to a grid of that many pixels first. With a
// trim box (`ParticleState.box`) the corner is moved into it first: the box is in the frame's texels, so a flipped particle mirrors it.
//
// `y_up`: the world's y grows upwards (Karl2D's `Camera.flip_y`): the origin is measured from the frame's bottom left, so with origin 0 the
// bottom left corner is at the position as Karl2D draws a texture, the picture stays upright and a rotation turns counter clockwise.
ParticleCorner :: proc(p: GpuParticle, state: ParticleState, quad_corner: [2]f32, snap: f32 = 0, y_up: bool = false) -> (world: [2]f32, atlas: [2]f32) {
    corner: [2]f32 = quad_corner
    sample: [2]f32 = {1 - corner.x if state.scale.x < 0 else corner.x, 1 - corner.y if state.scale.y < 0 else corner.y}
    if state.trimmed {
        sample = state.box.xy + (state.box.zw - state.box.xy) * sample
        corner = {1 - sample.x if state.scale.x < 0 else sample.x, 1 - sample.y if state.scale.y < 0 else sample.y}
    }
    position: [2]f32 = state.position
    if snap > 0 {
        position = {math.floor(position.x / snap + 0.5), math.floor(position.y / snap + 0.5)} * snap
    }
    size: [2]f32 = {state.rect.z, state.rect.w}
    magnitude: [2]f32 = {abs(state.scale.x), abs(state.scale.y)}
    frame_corner: [2]f32 = {corner.x, 1 - corner.y} if y_up else corner
    local: [2]f32 = (frame_corner * size - p.origin) * magnitude
    c: f32 = math.cos(state.rotation)
    s: f32 = math.sin(state.rotation)
    world = position + {local.x * c - local.y * s, local.x * s + local.y * c}
    atlas = state.rect.xy + sample * size
    return
}

@(private)
slotAlive :: proc(s: ^ParticleSystem, p: GpuParticle) -> bool {
    return p.lifetime > 0 && s.time - p.spawn_time < p.lifetime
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

// The slot still holds a living particle of the burst: its spawn time is in the burst's window (moved by the rebases since).
@(private)
burstHolds :: proc(s: ^ParticleSystem, burst: ParticleBurst, p: GpuParticle) -> bool {
    shift: f32 = f32(s.rebases - burst.rebases) * REBASE_TIME
    return p.spawn_time >= burst.born_min - shift - 1e-3 && p.spawn_time <= burst.born_max - shift + 1e-3 && slotAlive(s, p)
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
mixColor :: proc(a, b: [4]u8, share: f32) -> [4]u8 {
    out: [4]u8
    for k in 0 ..< 4 {
        out[k] = u8(f32(a[k]) + (f32(b[k]) - f32(a[k])) * share + 0.5)
    }
    return out
}

@(private)
particleMake :: proc(s: ^ParticleSystem, params: SpawnParams, born: f32) -> GpuParticle {
    p: GpuParticle
    offset: [2]f32
    switch params.shape {
    case .POINT:
    case .CIRCLE:
        angle: f32 = random01(s) * math.TAU
        offset = {math.cos(angle), math.sin(angle)} * (params.extent.x * math.sqrt(random01(s)))
    case .RING:
        angle: f32 = random01(s) * math.TAU
        offset = {math.cos(angle), math.sin(angle)} * params.extent.x
    case .RECT:
        offset = {(random01(s) * 2 - 1) * params.extent.x, (random01(s) * 2 - 1) * params.extent.y}
    }
    p.position = params.position + offset
    p.spawn_time = born
    // the start direction: a turn of the main direction by up to `spread` either way
    heading: f32
    if params.direction == {} {
        heading = random01(s) * math.TAU
    } else {
        heading = math.atan2(params.direction.y, params.direction.x) + (random01(s) * 2 - 1) * clamp(params.spread, 0, math.PI)
    }
    p.velocity = [2]f32{math.cos(heading), math.sin(heading)} * pick(s, params.speed) + params.velocity_add
    p.lifetime = max(pick(s, params.lifetime), 1e-4)
    p.acceleration = params.acceleration
    p.drag = params.drag
    share: f32 = random01(s)
    color_start: [4]u8 = mixColor(params.color_start[0], params.color_start[1], share)
    color_end: [4]u8 = mixColor(params.color_end[0], params.color_end[1], share)
    scale: f32 = pick(s, params.scale)
    p.scale = {scale, scale}
    p.scale_end = params.scale_end if params.scale_end != 0 else 1
    flip_x, flip_y: bool = params.flip_x, params.flip_y
    if params.random_flip {
        flip_x = flip_x != (random01(s) < 0.5)
        flip_y = flip_y != (random01(s) < 0.5)
    }
    if flip_x { p.scale.x = -p.scale.x }
    if flip_y { p.scale.y = -p.scale.y }
    p.rotation = pick(s, params.rotation)
    if params.rotation_steps > 0 {
        steps: int = params.rotation_steps
        p.rotation = f32(min(int(random01(s) * f32(steps)), steps - 1)) * math.TAU / f32(steps)
    }
    p.spin = pick(s, params.spin)
    p.origin = params.origin
    sprite: Sprite = params.sprite
    frames: int = clamp(sprite.frame_count, 1, 65535)
    columns: int = clamp(sprite.columns if sprite.columns > 0 else frames, 1, 255)
    assert(sprite.trim >= 0 && sprite.trim + frames - 1 <= TRIMS_MAX)
    trim: int = sprite.trim
    if sprite.random_frame && frames > 1 {
        frame: int = min(int(random01(s) * f32(frames)), frames - 1)
        rect: [4]f32 = sprite.rect
        rect.x += f32(frame % columns) * rect.z
        rect.y += f32(frame / columns) * rect.w
        ParticleSetFrames(&p, rect, 1, 1, 0)
        // the frame is fixed at the spawn, so is its trim box
        trim = trim + frame if trim > 0 else 0
    } else {
        ParticleSetFrames(&p, sprite.rect, frames, columns, sprite.frame_rate)
    }
    ParticleSetColors(&p, color_start, color_end, FLAG_FADE if params.fade else 0)
    assert(params.color_curve >= 0 && params.color_curve < CURVES_MAX && params.size_curve >= 0 && params.size_curve < CURVES_MAX)
    p.curves = f32(params.color_curve + CURVES_MAX * params.size_curve + TRIM_STEP * trim)
    return p
}

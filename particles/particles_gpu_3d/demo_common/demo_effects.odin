#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:time"
import gp ".."
import kit "../../../demo_kit"

@(private = "package")
demo_effects: kit.Demo = {
    name = "effects",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

// The same demo with a script that times the smoke's pass (PARTICLES_SMOKE_MEASURE in demos.odin)
@(private = "package")
demo_smoke_measure: kit.Demo = {
    name = "effects",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = smoke_measure_script,
}

// One system, one atlas, one draw call: a fountain, fire, fireworks, ripples and a ground glow. Every spawn hands its own properties to
// its particles (SpawnParams), so the effects differ only in data. The smoke is a second system with the same atlas, drawn in the glue's
// half resolution pass (key H: at full size): big soft sprites cost their area, and a quarter of it looks the same, while the sparks would
// lose their sharpness there. A system per kind, not a split inside one ring: that would draw the whole ring twice.
// DEMO_SHORT: half the ring, so the lap that a check waits for takes half the frames (a lap is about 10 s of spawns then). A page does it too: its
// software renderer plays about 12 frames a second, and the lap was most of the 240 s the page scripts get.
SHORT :: kit.DEMO_SHORT || ODIN_OS == .JS
CAPACITY :: 8192 when SHORT else 16384
SMOKE_CAPACITY :: 2048    // 16 fires x 22 a second x 4 s of life, and room
BACKGROUND :: [3]u8{12, 14, 22}
VIEW_W :: 1280
VIEW_H :: 720

ring: [CAPACITY]gp.GpuParticle
system: gp.ParticleSystem
smoke_ring: [SMOKE_CAPACITY]gp.GpuParticle
smoke_system: gp.ParticleSystem
smoke_half: bool          // H: the smoke in the half resolution pass (the default), else at full size
drawer_ready: bool
view_texture: kit.Texture
angle: f32
fountain_carry: f32
fire_carry, smoke_carry: [FIRES_MAX]f32  // one carry per fire: each is an emitter of its own
fires: int                // F: how many fires burn (1, 2, 4 ... FIRES_MAX), a scene that can outgrow its frame time
FIRES_MAX :: 16
budget_on: bool           // B: the spawn rates follow ParticleBudget, fed with the GPU time of the particle draw (the drawer's gpu_ms), else
                          // with the time of the whole render and its GPU work (sync + render + sync)
budget: gp.ParticleBudget
BUDGET_SHARE :: 0.6       // B with timer queries: the target is this share of what the draw costs at that moment, so the budget has work on
                          // any GPU and framework (sixteen fires: 0.3 to 0.6 ms on raylib, 0.3 to 0.5 ms on Karl2D; 1.8 to 2.7 there while
                          // its render textures were float, four times the bytes to blend). Part of the draw is not lowered by fewer spawns (the glow, ripples and
                          // fireworks are not scaled; the dead slots are about 0.015 ms, the DEAD row of the measurement): a target under
                          // that sends the scale to its minimum
BUDGET_RENDER_MS :: 1.0
budget_target: f32 = 1    // the slider: the target of that time, ms. The whole render holds the scene, the depth pass and the syncs too
                          // (about 3 ms with Karl2D here), and a target under that fixed part sends the scale to its minimum
render_ms: f32            // the last measured time, 0 while the budget is off (the whole render waits for the GPU)
budget_gpu: bool          // render_ms is the particle draw alone (timer queries): the drawer has a timer AND it has given a time (WebGL
                          // has the hook but no queries, the page then measures with the syncs)
gpu_ms_last: f32          // the timer's newest time, read every frame
gpu_ms_seen: bool
next_firework, next_ripple: f32
last_burst: gp.ParticleBurst
bursts: int
dirty_bytes: int          // what the core marked for upload in the last frame (raylib uploads that; Karl2D's layer the drawn part)
alive: int               // both systems
pixels: [VIEW_W * VIEW_H * 4]u8
lit_pixels: int           // pixels that differ from the background in the last read picture
full_pixels: [VIEW_W * VIEW_H * 4]u8 // the picture before H (smoke in the half pass), against the one with the smoke at full size
half_difference: f32      // mean difference per channel of those two pictures (0..255)
soft: bool                // S: soft particles against the scene's depth, else the hard edge of the depth test
SOFTNESS :: 0.3           // how far in front of the ground and the crate (world units) a sprite starts to fade
thick: bool               // T: a sprite fades as a puff as deep as it is wide (from its near face), else as a flat card
THICKNESS :: 1.0
view: ParticlesView
depth_error: f32
sort: bool                // O: back to front every frame (ParticleSystemSort or ParticleSystemSortOrder, as the drawer takes it), else the ring as it is
sort_sorted: [CAPACITY]gp.GpuParticle
sort_order: [CAPACITY]f32
sort_depth: [CAPACITY]f32
sort_keys: [CAPACITY]u16
sort_counts: [gp.SORT_LANES_MAX * gp.SORT_BUCKETS]u32
sort_buffers: gp.ParticleSortBuffers
smoke_sorted: [SMOKE_CAPACITY]gp.GpuParticle
smoke_order: [SMOKE_CAPACITY]f32
smoke_depth: [SMOKE_CAPACITY]f32
smoke_keys: [SMOKE_CAPACITY]u16
smoke_counts: [gp.SORT_LANES_MAX * gp.SORT_BUCKETS]u32
smoke_sort_buffers: gp.ParticleSortBuffers
sort_pool: ^gp.ParticleSortPool  // threads for the sort (nil on the web)
sorted_count: int
was_sorted: bool          // the last drawn frame was sorted
after_sort_upload: int    // bytes the first ring frame after a sorted one copied, and what it should have copied
after_sort_expected: int
sorted_upload: int        // bytes the last sorted frame copied, and what it should have: every living particle, or the spawns and the slots
sorted_expected: int          // the worst relative miss of the depth texture against the ground at a few pixels

init :: proc(ctx: ^kit.Context) {
    atlas_make()
    gp.ParticleSystemInit(&system, ring[:], {ATLAS_W, ATLAS_H}, seed = 11)
    system.curves = atlas_curves()
    gp.ParticleSystemInit(&smoke_system, smoke_ring[:], {ATLAS_W, ATLAS_H}, seed = 12)
    smoke_system.curves = system.curves
    drawer_ready = particles_drawer.init != nil && particles_drawer.init(atlas_pixels[:], ATLAS_W, ATLAS_H, CAPACITY, SMOKE_CAPACITY)
    angle = 0.6
    fountain_carry, fire_carry, smoke_carry = 0, {}, {}
    fires, budget_on, render_ms = 1, false, 0
    gpu_ms_last, gpu_ms_seen, budget_gpu = 0, false, false
    // the whole render's target: whether the drawer's timer gives times is known only after a few frames (WebGL has the hook but no
    // queries), and B with a timer sets its own target
    budget_target = BUDGET_RENDER_MS
    // the interval is about the life of a flame; the smoke lives longer but costs less a pixel
    budget = gp.ParticleBudgetMake(budget_target, interval = 0.8)
    next_firework, next_ripple = 0.5, 0
    bursts, dirty_bytes, alive, lit_pixels = 0, 0, 0, 0
    soft = true
    thick = true
    sort, was_sorted = false, false
    particles_half = false
    smoke_half = true
    sorted_count, after_sort_upload, after_sort_expected, sorted_upload, sorted_expected = 0, 0, 0, 0, 0
    sort_buffers = {sorted = sort_sorted[:], order = sort_order[:], depth = sort_depth[:], keys = sort_keys[:], counts = sort_counts[:]}
    smoke_sort_buffers = {sorted = smoke_sorted[:], order = smoke_order[:], depth = smoke_depth[:], keys = smoke_keys[:], counts = smoke_counts[:]}
    sort_pool = gp.ParticleSortPoolStart()
    effects_on = {.FOUNTAIN = true, .FIRE = true, .RIPPLES = true, .FIREWORKS = true}
    glow()
}

// a glow on the ground that lives as long as the demo: one particle, GROUND facing, a chunk of its own (spawns step over its slot)
glow :: proc() {
    _ = gp.ParticleSystemSpawn(&system, {
        position = {0, 0.01, 0}, lifetime = {1e6, 1e6}, facing = .GROUND,
        color_start = {{0.15, 0.2, 0.35, 0.8}, {0.15, 0.2, 0.35, 0.8}}, color_end = {{0.15, 0.2, 0.35, 0.8}, {0.15, 0.2, 0.35, 0.8}},
        size_start = {18, 18}, sprite = {rect = DOT_RECT, trim = DOT_TRIM},
    }, 1)
}

// keys 1 to 4 turn these on and off
Effect :: enum { FOUNTAIN, FIRE, RIPPLES, FIREWORKS }
effect_keys := [Effect]kit.Key{.FOUNTAIN = .N1, .FIRE = .N2, .RIPPLES = .N3, .FIREWORKS = .N4}
effect_names := [Effect]string{.FOUNTAIN = "fountain", .FIRE = "fire and smoke", .RIPPLES = "ripples", .FIREWORKS = "fireworks by themselves"}
effects_on: [Effect]bool
alive_after_clear: int

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
    if drawer_ready { particles_drawer.unload() }
    drawer_ready = false
    gp.ParticleSortPoolStop(sort_pool)
    sort_pool = nil
}

@(private = "package")
FOUNTAIN :: gp.SpawnParams{
    position = {-3.5, 0.2, 0}, shape = .DISC, extent = {0.15, 0, 0}, direction = {0, 1, 0}, spread = 0.18, speed = {7, 8.5},
    acceleration = {0, -9.8, 0}, lifetime = {1.5, 1.8},
    color_start = {{0.55, 0.8, 1, 0.9}, {0.9, 0.97, 1, 0.9}}, color_end = {{0.3, 0.5, 1, 0}, {0.5, 0.7, 1, 0}},
    size_start = {0.09, 0.12}, facing = .VELOCITY, stretch = 0.05, additive = 0.4, sprite = {rect = STREAK_RECT, trim = STREAK_TRIM},
}

@(private = "package")
FIRE :: gp.SpawnParams{
    position = {3.5, 0.3, 0}, shape = .SPHERE, extent = {0.35, 0, 0}, direction = {0, 1, 0}, spread = 0.5, speed = {0.4, 1.1},
    acceleration = {0, 2.5, 0}, drag = 1, lifetime = {0.6, 1.0},
    // added light piles up where flames overlap: a low alpha keeps the middle orange instead of white. The colour over the life is the
    // curve (white hot, yellow, orange, dark red; in at once, out at the end), the tint only varies it per particle
    color_start = {{1, 0.85, 0.6, 0.35}, {1, 0.7, 0.45, 0.35}}, color_end = {{1, 0.85, 0.6, 0.35}, {1, 0.7, 0.45, 0.35}},
    size_start = {0.9, 1.2}, size_end = {0.3, 0.4}, rotation = {0, math.TAU}, spin = {-1.5, 1.5}, additive = 1,
    sprite = {rect = FLAME_RECT, frame_count = 8, columns = 8, trim = FLAME_TRIM},   // frame_rate 0: the 8 frames over each particle's life
    color_curve = CURVE_FLAME,
}

@(private = "package")
SMOKE :: gp.SpawnParams{
    position = {3.5, 1.3, 0}, shape = .SPHERE, extent = {0.3, 0, 0}, direction = {0, 1, 0}, spread = 0.4, speed = {0.4, 0.7},
    acceleration = {0.35, 0.5, 0}, drag = 0.6, lifetime = {3, 4},
    // alpha from the curve: fades in over a fifth of the life (no pop at the top of the fire), then out; grows fast, then settles
    color_start = {{0.3, 0.3, 0.33, 0.55}, {0.4, 0.38, 0.36, 0.55}}, color_end = {{0.55, 0.55, 0.58, 0.55}, {0.5, 0.5, 0.5, 0.55}},
    size_start = {0.6, 0.8}, size_end = {2.5, 3.2}, rotation = {0, math.TAU}, spin = {-0.3, 0.3}, sprite = {rect = SMOKE_RECT, trim = SMOKE_TRIM},
    color_curve = CURVE_SMOKE, size_curve = CURVE_SMOKE_SIZE,
}

RIPPLE :: gp.SpawnParams{
    position = {-3.5, 0.03, 0}, lifetime = {1.4, 1.4}, facing = .GROUND,
    color_start = {{0.6, 0.85, 1, 0.7}, {0.6, 0.85, 1, 0.7}}, color_end = {{0.6, 0.85, 1, 0}, {0.6, 0.85, 1, 0}},
    size_start = {0.4, 0.4}, size_end = {3.5, 3.5}, additive = 0.5, sprite = {rect = RING_RECT, trim = RING_TRIM},
}

HUES :: [6][4]f32{{1, 0.35, 0.3, 1}, {0.4, 1, 0.45, 1}, {0.45, 0.6, 1, 1}, {1, 0.85, 0.3, 1}, {0.95, 0.4, 1, 1}, {0.4, 1, 1, 1}}

// A firework: two spawns with their own colour picked for this burst, sparks on a shell and shards of random frames (delegated per spawn)
firework :: proc() {
    hues: [6][4]f32 = HUES
    hue: [4]f32 = hues[bursts % 6]
    at: [3]f32 = {f32(bursts % 5) * 2.6 - 5.2, 5 + f32(bursts % 3) * 0.8, f32(bursts % 4) * 1.2 - 1.8}
    spark: gp.SpawnParams = {
        position = at, shape = .SHELL, extent = {0.1, 0, 0}, speed = {4, 5.5}, acceleration = {0, -3, 0}, drag = 1.3, lifetime = {1.2, 1.8},
        color_start = {hue, {1, 1, 1, 1}}, color_end = {{hue.r, hue.g, hue.b, 0}, {hue.r, hue.g, hue.b, 0}},
        size_start = {0.18, 0.22}, size_end = {0.05, 0.05}, additive = 1, sprite = {rect = STAR_RECT, trim = STAR_TRIM},
    }
    last_burst = gp.ParticleSystemSpawn(&system, spark, 260)
    shards: gp.SpawnParams = spark
    shards.speed = {1.5, 3}
    shards.acceleration = {0, -6, 0}
    shards.drag = 0.4
    shards.size_start, shards.size_end = {0.12, 0.2}, {}
    shards.spin = {-8, 8}
    shards.additive = 0
    shards.sprite = {rect = SHARD_RECT, frame_count = 3, columns = 3, random_frame = true, trim = SHARD_TRIM}
    _ = gp.ParticleSystemSpawn(&system, shards, 40)
    bursts += 1
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = ctx.delta_time
    gp.ParticleSystemUpdate(&system, dt)
    gp.ParticleSystemUpdate(&smoke_system, dt)
    keys: [Effect]kit.Key = effect_keys
    for effect in Effect {
        if kit.KeyPressed(&ctx.input, keys[effect]) { effects_on[effect] = !effects_on[effect] }
    }
    // C ends every particle at once (the glow comes back); the streams go on if they are on
    if kit.KeyPressed(&ctx.input, .C) {
        gp.ParticleSystemClear(&system)
        gp.ParticleSystemClear(&smoke_system)
        glow()
        alive_after_clear = gp.ParticleSystemAlive(&system) + gp.ParticleSystemAlive(&smoke_system)
    }
    if kit.KeyPressed(&ctx.input, .F) { fires = fires * 2 if fires < FIRES_MAX else 1 }
    if kit.KeyPressed(&ctx.input, .B) {
        budget_on = !budget_on
        if budget_on && budget_gpu && render_ms > 0 { budget_target = max(render_ms * BUDGET_SHARE, 0.05) }
        budget = gp.ParticleBudgetMake(budget_target, interval = 0.8)
        if !budget_gpu { render_ms = 0 }
    }
    // the spawn rates of every stream times the budget's scale (1 while it is off)
    scale: f32 = gp.ParticleBudgetUpdate(&budget, render_ms, dt) if budget_on && drawer_ready else 1
    if effects_on[.FOUNTAIN] { _ = gp.ParticleSystemEmit(&system, FOUNTAIN, 450 * scale, dt, &fountain_carry) }
    if effects_on[.FIRE] {
        for i in 0 ..< fires {
            fire: gp.SpawnParams = FIRE
            smoke: gp.SpawnParams = SMOKE
            // the first fire by the crate, the others in rows behind it
            offset: [3]f32 = {-2 * f32((i - 1) % 4), 0, -2.5 * f32(1 + (i - 1) / 4)} if i > 0 else {}
            fire.position += offset
            smoke.position += offset
            _ = gp.ParticleSystemEmit(&system, fire, 140 * scale, dt, &fire_carry[i])
            _ = gp.ParticleSystemEmit(&smoke_system, smoke, 22 * scale, dt, &smoke_carry[i])
        }
    }
    if effects_on[.RIPPLES] && system.time >= next_ripple {
        _ = gp.ParticleSystemSpawn(&system, RIPPLE, 1)
        next_ripple = system.time + 0.45
    }
    if (effects_on[.FIREWORKS] && system.time >= next_firework) || kit.KeyPressed(&ctx.input, .SPACE) {
        firework()
        next_firework = system.time + 1.3
    }
    // the last firework is a chunk: K ends it, M carries it sideways
    if kit.KeyPressed(&ctx.input, .K) { gp.ParticleBurstKill(&system, last_burst) }
    if kit.KeyPressed(&ctx.input, .M) { gp.ParticleBurstMove(&system, last_burst, {1.5, 0, 0}) }
    if kit.KeyPressed(&ctx.input, .S) { soft = !soft }
    if kit.KeyPressed(&ctx.input, .O) { sort = !sort }
    if kit.KeyPressed(&ctx.input, .T) { thick = !thick }
    if kit.KeyPressed(&ctx.input, .H) { smoke_half = !smoke_half }
    if kit.KeyDown(&ctx.input, .LEFT) { angle -= dt }
    if kit.KeyDown(&ctx.input, .RIGHT) { angle += dt }
    angle += dt * 0.12
    dirty_bytes = gp.ParticleSystemDirtyBytes(&system)
    alive = gp.ParticleSystemAlive(&system) + gp.ParticleSystemAlive(&smoke_system)
    // the drawer's upload marks the ring clean; without one (headless) nobody else would
    if !drawer_ready {
        gp.ParticleSystemClean(&system)
        gp.ParticleSystemClean(&smoke_system)
    }
}

draw :: proc(ctx: ^kit.Context) {
    if drawer_ready {
        view = {eye = {math.sin(angle) * 13, 4.5, math.cos(angle) * 13}, target = {0, 2.5, 0}, fov_degrees = 55, near = 0.1, far = 200}
        sorted: []gp.GpuParticle = nil
        order: []f32 = nil
        whole: bool = particles_drawer.sort_output == .PARTICLES
        forward: [3]f32 = linalg.normalize(view.target - view.eye)
        layer: ParticlesLayer = {system = &smoke_system, half = smoke_half}
        if sort && whole {
            sorted_count = gp.ParticleSystemSort(&system, view.eye, forward, &sort_buffers, sort_pool)
            sorted = sort_sorted[:sorted_count]
            layer.sorted = smoke_sorted[:gp.ParticleSystemSort(&smoke_system, view.eye, forward, &smoke_sort_buffers, sort_pool)]
        } else if sort {
            sorted_count = gp.ParticleSystemSortOrder(&system, view.eye, forward, &sort_buffers, sort_pool)
            order = sort_order[:sorted_count]
            layer.order = smoke_order[:gp.ParticleSystemSortOrder(&smoke_system, view.eye, forward, &smoke_sort_buffers, sort_pool)]
        }
        spawned: int = gp.ParticleSystemDirtyBytes(&system)
        // the budget's measurement: the render and the GPU work it started. A sync first empties the queue (else the time holds the
        // last frame and its present, with vsync up to a refresh), a sync after waits for the work: two stalls, so only while it is on.
        // With timer queries none of that: the draw's own GPU time, a few frames late.
        if budget_on && !budget_gpu { particles_drawer.sync() }
        if measure_on { particles_drawer.sync() }
        render_start: time.Tick = time.tick_now()
        native, flipped := particles_drawer.render(&system, view, VIEW_W, VIEW_H, BACKGROUND, SOFTNESS if soft else 0, THICKNESS if thick else 0, sorted, order, layer)
        if measure_on {
            particles_drawer.sync()
            mode: int = 1 if smoke_half else 0
            if measure_count[mode] < MEASURE_FRAMES {
                measure_times[mode][measure_count[mode]] = time.duration_milliseconds(time.tick_since(render_start))
                measure_count[mode] += 1
            }
        }
        // read every frame, budget or not: unread queries fill the timer's ring and hold the first frames' times
        if particles_drawer.gpu_ms != nil {
            if ms, ok := particles_drawer.gpu_ms(); ok { gpu_ms_last, gpu_ms_seen = ms, true }
        }
        // the source changes only while the budget is off: a switch inside an interval would mix the two times in its mean
        if !budget_on { budget_gpu = gpu_ms_seen }
        if budget_gpu {
            render_ms = gpu_ms_last
        } else if budget_on {
            particles_drawer.sync()
            render_ms = f32(time.duration_milliseconds(time.tick_since(render_start)))
        }
        if sort {
            sorted_upload = particles_drawer.uploaded()
            sorted_expected = sorted_count * gp.PARTICLE_BYTES if whole else spawned + sorted_count * size_of(f32)
        }
        if was_sorted && !sort {
            // the whole-particle draw overwrote the buffer, so the ring goes up once more; the slot draw left the ring as it was
            after_sort_upload = particles_drawer.uploaded()
            after_sort_expected = gp.ParticleSystemDrawCount(&system) * gp.PARTICLE_BYTES if whole else spawned
        }
        was_sorted = sort
        kit.TextureUnload(ctx, view_texture)
        view_texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, view_texture, {0, 0, VIEW_W, VIEW_H})
    } else {
        kit.DrawRect(ctx, {0, 0, VIEW_W, VIEW_H}, {BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255})
    }
    uploaded: int = particles_drawer.uploaded() if drawer_ready else 0
    kit.DrawText(ctx, fmt.tprintf("%d particles alive of %d, 2 draw calls (%s). Spawned this frame: %d bytes; copied to the GPU: %.1f KB", alive, CAPACITY + SMOKE_CAPACITY,
        particles_drawer.name if drawer_ready else "no GPU drawer", dirty_bytes, f32(uploaded) / 1024), {10, 10}, 18, kit.WHITE)
    names: [Effect]string = effect_names
    toggles: string = fmt.tprintf("1 %s: %s   2 %s: %s   3 %s: %s   4 %s: %s", names[.FOUNTAIN], on_off(effects_on[.FOUNTAIN]), names[.FIRE], on_off(effects_on[.FIRE]),
        names[.RIPPLES], on_off(effects_on[.RIPPLES]), names[.FIREWORKS], on_off(effects_on[.FIREWORKS]))
    kit.DrawText(ctx, toggles, {10, 34}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("SPACE one firework now   K ends the last firework   M moves it   C clears every particle   LEFT/RIGHT turn the camera"), {10, 54}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("S soft particles: %s   T as thick as wide: %s   O back to front, %s copied each frame: %s", on_off(soft), on_off(thick), "every living particle" if !drawer_ready || particles_drawer.sort_output == .PARTICLES else "4 bytes a particle", on_off(sort)), {10, 74}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("H smoke at half resolution (a quarter of the fill, depth aware upsample): %s", on_off(smoke_half)), {10, 114}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("F fires: %d   B frame time budget: %s, %s %.2f ms, spawn rates x %.2f", fires, on_off(budget_on),
        "GPU time of the particle draw" if budget_gpu else "whole render with two syncs", budget.mean_ms if budget_on else render_ms, budget.scale if budget_on else 1), {10, 94}, 18, kit.GRAY)
    kit.DrawRect(ctx, {6, 682, 368, 32}, {220, 220, 220, 230})
    if kit.Slider(ctx, {10, 688, 360, 20}, fmt.tprintf("budget %.2f ms", budget_target), &budget_target, 0.05, 4) {
        budget.target_ms = budget_target
    }
}

on_off :: proc(on: bool) -> string {
    return "on" if on else "off"
}

read_lit :: proc(ctx: ^kit.Context) -> bool {
    if !drawer_ready { return true }
    particles_drawer.pixels(VIEW_W, VIEW_H, pixels[:])
    lit_pixels = 0
    for i in 0 ..< VIEW_W * VIEW_H {
        at: int = i * 4
        d: int = abs(int(pixels[at]) - int(BACKGROUND.r)) + abs(int(pixels[at + 1]) - int(BACKGROUND.g)) + abs(int(pixels[at + 2]) - int(BACKGROUND.b))
        if d > 30 { lit_pixels += 1 }
    }
    return true
}

alive_before_kill: int

compare_half :: proc(ctx: ^kit.Context) -> bool {
    if !drawer_ready { return true }
    particles_drawer.pixels(VIEW_W, VIEW_H, pixels[:])
    sum: int = 0
    for i in 0 ..< VIEW_W * VIEW_H * 4 { sum += abs(int(pixels[i]) - int(full_pixels[i])) }
    half_difference = f32(sum) / f32(VIEW_W * VIEW_H * 4)
    return true
}

// The depth that the drawer packed for soft particles, against the distance along the view to the ground (y = 0) through the same pixel,
// computed here from the camera: at the bottom of the picture, where only the ground is
check_depth :: proc(ctx: ^kit.Context) -> bool {
    if !drawer_ready { return true }
    forward: [3]f32 = linalg.normalize(view.target - view.eye)
    right: [3]f32 = linalg.normalize(linalg.cross(forward, [3]f32{0, 1, 0}))
    up: [3]f32 = linalg.cross(right, forward)
    half: f32 = math.tan(view.fov_degrees * math.RAD_PER_DEG / 2)
    depth_error = 0
    for x in ([]int{200, 640, 1080}) {
        y: int = 700
        ndc: [2]f32 = {(f32(x) + 0.5) / VIEW_W * 2 - 1, 1 - (f32(y) + 0.5) / VIEW_H * 2}
        direction: [3]f32 = forward + right * (ndc.x * half * VIEW_W / VIEW_H) + up * (ndc.y * half)
        expected: f32 = -view.eye.y / direction.y   // the forward part of `direction` is 1: this is the depth along the view
        got: f32 = particles_drawer.depth(x, y)
        depth_error = max(depth_error, abs(got - expected) / expected)
    }
    return true
}

// The smoke measurement: sixteen fires (their smoke covers much of the picture), the smoke settled, then blocks of frames that switch
// between the half resolution pass and full size, so a slow drift of the scene (the camera turns) falls on both alike. Each frame is the
// render and the GPU work it started, between two syncs (Karl2D's timer leaves the smoke layer out, so the timer queries cannot tell);
// the first frames of a block are left out (a switch makes targets). Prints `[MEASURE]` lines: medians of each.
MEASURE_FRAMES :: 512
MEASURE_BLOCK :: 40
MEASURE_SKIP :: 5
measure_on: bool
measure_times: [2][MEASURE_FRAMES]f64
measure_count: [2]int
measure_block_frame: int

measure_block :: proc(ctx: ^kit.Context) -> bool {
    // the frames already in this mode's list before the block, so its first MEASURE_SKIP can be taken out at its end
    if measure_on {
        mode: int = 1 if smoke_half else 0
        start: int = measure_block_frame
        skip: int = min(MEASURE_SKIP, measure_count[mode] - start)
        copy(measure_times[mode][start:], measure_times[mode][start + skip:measure_count[mode]])
        measure_count[mode] -= skip
        smoke_half = !smoke_half
    }
    measure_on = true
    measure_block_frame = measure_count[1 if smoke_half else 0]
    return true
}

measure_report :: proc(ctx: ^kit.Context) -> bool {
    measure_on = false
    median :: proc(times: []f64) -> f64 {
        if len(times) == 0 { return 0 }
        slice.sort(times)
        return times[len(times) / 2]
    }
    full: f64 = median(measure_times[0][:measure_count[0]])
    half: f64 = median(measure_times[1][:measure_count[1]])
    fmt.printfln("[MEASURE] %s, effects with %d fires, %d particles alive (smoke %d), picture %d x %d", particles_drawer.name if drawer_ready else "no drawer", fires, alive, gp.ParticleSystemAlive(&smoke_system), VIEW_W, VIEW_H)
    fmt.printfln("[MEASURE] render + GPU, median: smoke at full size %.2f ms (%d frames), in the half pass %.2f ms (%d frames), saved %.2f ms", full, measure_count[0], half, measure_count[1], full - half)
    return !drawer_ready || (measure_count[0] > 0 && measure_count[1] > 0)
}

LAP_FRAMES :: 750 when SHORT else 1500

smoke_measure_script: []kit.Step = {
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { fires = FIRES_MAX; smoke_half = false; return true }, "sixteen fires"),
    kit.Wait(420),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "the last block"),
    kit.Check(measure_report, "the smoke was timed both ways"),
}

script: []kit.Step = {
    kit.Wait(120),
    // a window installs a drawer; the other checks skip without one, so a shader that does not compile would pass them all
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_drawer.init == nil || drawer_ready }, "the GPU drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 800 }, "the effects fill the ring"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return system.refused + smoke_system.refused == 0 }, "the ring is big enough for what lives"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return dirty_bytes < 64 * 1024 }, "a frame marks only what was spawned for upload, not the ring"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || particles_drawer.uploaded() > 0 }, "the drawer copied something to the GPU"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 5000 }, "the GPU drew the particles"),
    kit.Tap(.SPACE),
    kit.Wait(10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { alive_before_kill = alive; return bursts >= 3 }, "SPACE sends a firework"),
    kit.Tap(.K),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive < alive_before_kill - 150 }, "K ends the sparks of the last firework at once"),
    kit.Tap(.M),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return system.refused + smoke_system.refused == 0 }, "still nothing refused"),
    // the keys: all four off, the ring empties down to the glow; one on, it fills again; C clears, the streams go on
    kit.Tap(.N1), kit.Tap(.N2), kit.Tap(.N3), kit.Tap(.N4),
    kit.Wait(300),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive == 1 }, "with every effect off only the glow is left"),
    kit.Tap(.N1),
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 300 }, "1 starts the fountain again"),
    kit.Tap(.N2), kit.Tap(.N3), kit.Tap(.N4),
    kit.Wait(30),
    kit.Tap(.C),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive_after_clear == 1 }, "C clears the particles, the glow comes back"),
    // past a whole lap of the ring (about 20 s of spawns): the glow's slot must not stop the spawns
    kit.Wait(LAP_FRAMES),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return gp.ParticleSystemDrawCount(&system) == CAPACITY }, "the ring went round"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 800 && system.refused + smoke_system.refused == 0 }, "after a lap the effects still spawn"),
    // the capture below then shows draws that start past slot 0 (the offset of each glue) and leave dead blocks out
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        ranges, count := gp.ParticleSystemDrawRanges(&system)
        drawn: int = 0
        late: bool = false
        for r in ranges[:count] {
            drawn += r[1]
            late ||= r[0] > 0
        }
        return late && drawn < CAPACITY
    }, "the draw covers the living blocks only, from past slot 0"),
    kit.Capture("particles_gpu_3d_effects"),
    kit.Wait(1),
    kit.Check(check_depth, "read the depth texture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return depth_error < 0.01 }, "the depth texture holds the distance to the ground along the view"),
    kit.Tap(.S),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !soft }, "S turns soft particles off"),
    kit.Capture("particles_gpu_3d_effects_hard"),
    kit.Wait(1),
    // O: the living particles back to front, copied whole every frame or (Karl2D) only their slots (the smoke over the fire shows the order most)
    kit.Tap(.S),
    kit.Tap(.O),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return sort && soft }, "O turns the sort on"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || (sorted_count > 800 && sorted_upload == sorted_expected) }, "a sorted frame copies every living particle, or the spawns and the slots"),
    kit.Capture("particles_gpu_3d_effects_sorted"),
    kit.Wait(1),
    // back to the ring: the first frame copies the whole ring once where the buffer held the sorted copy, then the spawns again
    kit.Tap(.O),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || (after_sort_upload > 0 && after_sort_upload == after_sort_expected) }, "the first ring frame after a sorted one copies what it should"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || particles_drawer.uploaded() < 64 * 1024 }, "then only the spawns again"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 5000 }, "the ring draws again"),
    // T: flat cards again (the fade by the sprite's centre alone), the picture still draws
    kit.Tap(.T),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !thick && soft }, "T turns the thickness off"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 5000 }, "flat cards draw"),
    // H: the smoke at full size shows what the half pass does, sharper (a frame later: the particles moved a little); before the budget,
    // whose spawn rates follow the measured time, so the picture repeats
    kit.Check(proc(ctx: ^kit.Context) -> bool { if drawer_ready { particles_drawer.pixels(VIEW_W, VIEW_H, full_pixels[:]) }; return true }, "read the picture"),
    kit.Tap(.H),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !smoke_half }, "H draws the smoke at full size"),
    kit.Check(compare_half, "read the full size smoke's picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { fmt.printfln("half pass smoke against full size: %.2f of 255", half_difference); return half_difference < 2 }, "the half pass's smoke is close to the full size one"),
    kit.Capture("particles_gpu_3d_effects_smoke_full"),
    kit.Wait(1),
    kit.Tap(.H),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return smoke_half }, "H puts the smoke back into the half pass"),
    // F: sixteen fires; B: the budget measures the render and keeps the scale in its range
    kit.Tap(.F), kit.Tap(.F), kit.Tap(.F), kit.Tap(.F),
    kit.Wait(120),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fires == FIRES_MAX && system.refused + smoke_system.refused == 0 }, "F lights sixteen fires, the ring holds them"),
    kit.Tap(.B),
    kit.Wait(300),
    // what sixteen fires cost depends on the machine, so not whether the rates went down but that the measured time reached the budget and
    // a mean over the target lowered them
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        over: bool = budget.mean_ms > budget.target_ms * (1 + gp.PARTICLE_BUDGET_DEADBAND)
        measured: bool = render_ms > 0 && budget.mean_ms > 0
        return budget_on && budget.scale >= budget.minimum && budget.scale <= 1 && (!drawer_ready || (measured && (!over || budget.scale < 1)))
    }, "B turns the budget on: it measures and lowers the spawn rates over the target"),
    kit.Tap(.B),
    kit.Tap(.F),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !budget_on && fires == 1 && (budget_gpu || render_ms == 0) }, "B turns it off, F goes round to one fire"),
}

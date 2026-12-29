#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:math/linalg"
import "core:slice"
import "core:time"
import gp ".."
import kit "../../../demo_kit"

// The cost of a frame at high particle counts, split the way gaussian_splats split its draw: the CPU part of the render (scene, depth pass,
// upload of the dirty runs, submit), and what the GPU needs beyond it, seen through the drawer's sync (a read of a 1 x 1 render texture; its own
// cost is the baseline stage, subtracted). Medians of the frames, as one slow frame of the system moves a mean. Listed instead of the effects with `-define:PARTICLES_MEASURE=true` (with `-define:DEMO_VSYNC=false`, else a sync can wait for the refresh); prints `[MEASURE]` lines.
//
// Each count runs these variants: DRAW (soft particles, sprites of a spark's size: about 8 pixels across at the middle of the cloud), HARD
// (the same without the depth texture), TINY (sprites under a pixel: the vertex work without the fill) and UPLOAD (the whole ring marked
// dirty every frame: the worst case of the copy), and SORTED (ParticleSystemSort on the CPU every frame, its own column, then the sorted
// draw, which copies every living particle on raylib and only the slots on Karl2D), THREADS (the same sort on a ParticleSortPool), DEAD
// (all but one slot dead: what the slots up to the high water mark cost a draw when nothing is there to see), SMOKE (soft smoke sprites that
// together cover the picture many times at every count, drawn over their trim box: what the fill of big blended quads costs), UNTRIMMED
// (the same over the whole quad), HALF (SMOKE in the drawer's half resolution pass, `particles_half`: depth downsample, a quarter of the
// fill, composite).
@(private = "package")
demo_measure: kit.Demo = {
    name = "measure",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

CAPACITY :: 524288
COUNTS :: [3]int{10_000, 100_000, 500_000}
WARM :: 4
FRAMES :: 16
VIEW_W :: 1280
VIEW_H :: 720
BACKGROUND :: [3]u8{12, 14, 22}

Variant :: enum { DRAW, HARD, TINY, UPLOAD, SORTED, THREADS, DEAD, SMOKE, UNTRIMMED, HALF }

Stage :: struct {
    count:   int,
    variant: Variant,
}

ring: []gp.GpuParticle
system: gp.ParticleSystem
drawer_ready: bool
view_texture: kit.Texture
stages: [1 + len(COUNTS) * len(Variant)]Stage
stage, frame: int
render_times, sync_times, sort_times: [FRAMES]f64
sort_buffers: gp.ParticleSortBuffers
sort_pool: ^gp.ParticleSortPool
uploaded: int
spawn_ns: f64
baseline_sync: f64
done: bool

init :: proc(ctx: ^kit.Context) {
    atlas_make()
    ring = make([]gp.GpuParticle, CAPACITY)
    // init runs after the framework's main installed the drawer, so the sort writes what its sorted draw takes
    sort_buffers = gp.ParticleSortBuffersMake(CAPACITY, particles_drawer.sort_output)
    sort_pool = gp.ParticleSortPoolStart()
    gp.ParticleSystemInit(&system, ring, {ATLAS_W, ATLAS_H}, seed = 5)
    system.curves = atlas_curves() // the trim table of the SMOKE stage
    drawer_ready = particles_drawer.init != nil && particles_drawer.init(atlas_pixels[:], ATLAS_W, ATLAS_H, CAPACITY)
    // the baseline: one particle, so the read of the picture is all the sync waits for
    stages[0] = {count = 1, variant = .HARD}
    counts: [len(COUNTS)]int = COUNTS
    at: int = 1
    for count in counts {
        for variant in Variant {
            stages[at] = {count = count, variant = variant}
            at += 1
        }
    }
    stage, frame, done = 0, 0, false
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
    if drawer_ready { particles_drawer.unload() }
    drawer_ready = false
    delete(ring)
    ring = nil
    gp.ParticleSortBuffersDelete(&sort_buffers)
    gp.ParticleSortPoolStop(sort_pool)
    sort_pool = nil
}

update :: proc(ctx: ^kit.Context) {
    gp.ParticleSystemUpdate(&system, ctx.delta_time)
    if !drawer_ready { gp.ParticleSystemClean(&system) }
}

// a cloud in front of the camera, still and living for the whole run: the picture stays the same, so the frames are alike
fill :: proc(count: int, variant: Variant) {
    // a new system each stage: Clear keeps the high water mark, so the counts before would still be drawn and uploaded
    gp.ParticleSystemInit(&system, ring, {ATLAS_W, ATLAS_H}, seed = 5)
    system.curves = atlas_curves() // the trim table of the SMOKE stage
    size: f32 = 0.002 if variant == .TINY else 0.06
    if variant == .SMOKE || variant == .UNTRIMMED || variant == .HALF { size = 1.2 * math.sqrt(f32(10_000) / f32(count)) }
    params: gp.SpawnParams = {
        position = {0, 2.5, 0}, shape = .SPHERE, extent = {6, 0, 0}, lifetime = {1e6, 1e6},
        color_start = {{1, 0.7, 0.3, 0.25}, {0.4, 0.7, 1, 0.25}}, color_end = {{1, 0.7, 0.3, 0.25}, {0.4, 0.7, 1, 0.25}},
        size_start = {size, size}, additive = 1, sprite = {rect = SMOKE_RECT if variant == .SMOKE || variant == .UNTRIMMED || variant == .HALF else DOT_RECT},
    }
    if variant == .SMOKE || variant == .UNTRIMMED || variant == .HALF { params.additive = 0 }
    if variant == .SMOKE || variant == .HALF { params.sprite.trim = SMOKE_TRIM }
    if variant == .DEAD {
        // dead before the first frame is drawn (update advances the time first); the last one lives: before the draw ranges it kept every slot in the draw, now only its block (ParticleSystemDrawRanges)
        short: gp.SpawnParams = params
        short.lifetime = {1e-6, 1e-6}
        _ = gp.ParticleSystemSpawn(&system, short, count - 1)
        _ = gp.ParticleSystemSpawn(&system, params, 1)
        spawn_ns = 0
        return
    }
    start: time.Tick = time.tick_now()
    _ = gp.ParticleSystemSpawn(&system, params, count)
    spawn_ns = f64(time.tick_since(start)) / f64(max(count, 1))
}

draw :: proc(ctx: ^kit.Context) {
    if !drawer_ready || done {
        kit.DrawRect(ctx, {0, 0, VIEW_W, VIEW_H}, {BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255})
        kit.DrawText(ctx, "measured" if done else "no GPU drawer", {10, 10}, 18, kit.WHITE)
        return
    }
    current: Stage = stages[stage]
    if frame == 0 {
        fill(current.count, current.variant)
        uploaded = 0
    }
    if current.variant == .UPLOAD {
        system.dirty_first, system.dirty_count = 0, system.high_water
    }
    view: ParticlesView = {eye = {math.sin(f32(0.6)) * 13, 4.5, math.cos(f32(0.6)) * 13}, target = {0, 2.5, 0}, fov_degrees = 55, near = 0.1, far = 200}
    softness: f32 = 0 if current.variant == .HARD else 0.6
    // an empty queue first: else the timed sync also waits for the kit's last frame and its present (raylib moved 2.7 to 5.4 ms between launches)
    particles_drawer.sync()
    particles_half = current.variant == .HALF
    defer particles_half = false
    sorted: []gp.GpuParticle = nil
    order: []f32 = nil
    sort_start: time.Tick = time.tick_now()
    if current.variant == .SORTED || current.variant == .THREADS {
        pool: ^gp.ParticleSortPool = sort_pool if current.variant == .THREADS else nil
        forward: [3]f32 = linalg.normalize(view.target - view.eye)
        if particles_drawer.sort_output == .PARTICLES {
            count: int = gp.ParticleSystemSort(&system, view.eye, forward, &sort_buffers, pool)
            sorted = sort_buffers.sorted[:count]
        } else {
            count: int = gp.ParticleSystemSortOrder(&system, view.eye, forward, &sort_buffers, pool)
            order = sort_buffers.order[:count]
        }
    }
    sort_ms: f64 = time.duration_milliseconds(time.tick_since(sort_start))
    start: time.Tick = time.tick_now()
    native, flipped := particles_drawer.render(&system, view, VIEW_W, VIEW_H, BACKGROUND, softness, 1, sorted, order)
    rendered: time.Tick = time.tick_now()
    particles_drawer.sync()
    synced: time.Tick = time.tick_now()
    if frame >= WARM {
        sort_times[frame - WARM] = sort_ms
        render_times[frame - WARM] = time.duration_milliseconds(time.tick_diff(start, rendered))
        sync_times[frame - WARM] = time.duration_milliseconds(time.tick_diff(rendered, synced))
        uploaded = particles_drawer.uploaded()
    }
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TextureWrap(ctx, native, flipped)
    kit.DrawTexture(ctx, view_texture, {0, 0, VIEW_W, VIEW_H})
    kit.DrawText(ctx, fmt.tprintf("measuring %d particles, %v", current.count, current.variant), {10, 10}, 18, kit.WHITE)
    frame += 1
    if frame < WARM + FRAMES { return }

    render_ms: f64 = median(render_times[:])
    sync_ms: f64 = median(sync_times[:])
    if stage == 0 {
        baseline_sync = sync_ms
        fmt.printfln("[MEASURE] %s, picture %d x %d, median of %d frames; the sync costs %.2f ms alone", particles_drawer.name, VIEW_W, VIEW_H, FRAMES, baseline_sync)
        fmt.printfln("[MEASURE] %9s %-7s %10s %10s %10s %10s %10s", "particles", "variant", "sort ms", "render ms", "GPU ms", "upload MB", "spawn ns")
    } else {
        fmt.printfln("[MEASURE] %9d %-7v %10.2f %10.2f %10.2f %10.2f %10.1f", current.count, current.variant, median(sort_times[:]), render_ms, max(sync_ms - baseline_sync, 0),
            f64(uploaded) / (1024 * 1024), spawn_ns)
    }
    stage += 1
    frame = 0
    done = stage == len(stages)
}

median :: proc(values: []f64) -> f64 {
    slice.sort(values)
    return values[len(values) / 2]
}

script: []kit.Step = {
    kit.Wait(len(stages) * (WARM + FRAMES) + 10),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_drawer.init == nil || done }, "every stage was measured"),
}

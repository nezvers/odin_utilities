#+private file
package demo_common

import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:slice"
import "core:time"
import gp ".."
import kit "../../../demo_kit"

@(private = "package")
demo_dust: kit.Demo = {
    name = "dust",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = nil,   // buildScript: the desktop or the browser middle between script_head and script_tail
}

// The dust of `particles_cpu_2d` on the graphics card: the same 4 frame strip over each particle's life, fade in and out, turns of 90 degrees,
// scale 4 and the rounded position (ENTER). The CPU demo keeps 100 particles and respawns each one that ends; here a stream of the same
// rate keeps about as many alive, and UP / DOWN take it to 100 000 in the same single draw call.
VIEW_W :: 1280
VIEW_H :: 720
SCALE :: 4
BACKGROUND :: [3]u8{0, 0, 0}
COUNTS :: [4]int{100, 1000, 10000, 100000}
MEAN_LIFE :: 2.0      // seconds: lifetimes are 0.5 .. 3.5 as in the CPU demo

ring: [CAPACITY]gp.GpuParticle
system: gp.ParticleSystem
drawer_ready: bool
view_texture: kit.Texture
count_index: int
rounded: bool
y_up: bool                 // F: the world's y grows upwards (Karl2D's Camera.flip_y), bursts are placed and fall in that world
last_burst_screen: [2]f32
burst_centre: [2]f32
orange_pixels: int
carry: f32
bursts: int
last_burst: gp.ParticleBurst
alive: int
dirty_bytes: int
alive_after_clear: int
pixels: [VIEW_W * VIEW_H * 4]u8
lit_pixels: int

// The atlas the drawer gets: the dust strip on top, two clear rows (a sprite's edge may be sampled half a texel below it), then the curves
// over the life of the warm burst (gp.SpawnParams.color_curve / size_curve), read by the vertex shader, then the trim row (one texel a dust
// frame and one for the glint: the box its quad is drawn over, gp.ParticleTrimBake), a clear row and the glint's frame
CURVE_EMBER :: 1        // the burst's colour: as thrown, then cooler and darker, fading out at the end
CURVE_EMBER_SIZE :: 2   // the burst's scale: stays near the start, shrinks fast at the end (a spark that burns out)
CURVE_COUNT :: 2
ATLAS_MAX_W :: 64
ATLAS_MAX_H :: 48
curve_rows: [CURVE_COUNT][gp.CURVE_WIDTH][4]u8
DUST_FRAMES :: 4
DUST_TRIM :: 1
// The glint: a small star in the middle of a big frame (32 x 32 texels, about 10 x 10 of them drawn), as sprites are often drawn on a
// canvas with room around them. Untrimmed its quad would blend ten times the pixels it shows; its trim box keeps the quad to the star.
GLINT_SIZE :: 32
GLINT_TRIM :: DUST_FRAMES + 1
trim_rows: [DUST_FRAMES + 1][4]u8
atlas: [ATLAS_MAX_W * ATLAS_MAX_H * 4]u8

DUST :: gp.SpawnParams{
    shape = .RECT, extent = {(VIEW_W - 100) / 2, (VIEW_H - 100) / 2}, speed = {0, 28}, lifetime = {0.5, 3.5},
    color_start = {{255, 255, 255, 255}, {255, 255, 255, 255}}, color_end = {{255, 255, 255, 255}, {255, 255, 255, 255}}, fade = true,
    scale = {SCALE, SCALE}, rotation_steps = 4, sprite = {rect = {0, 0, 2, 2}, frame_count = DUST_FRAMES, trim = DUST_TRIM},
}

// The glint's frame sits under the trim row; `glint_y` is its first row in the atlas (atlas_make)
glint_y: int
GLINT :: gp.SpawnParams{
    shape = .RECT, extent = {(VIEW_W - 200) / 2, (VIEW_H - 200) / 2}, speed = {0, 15}, lifetime = {1.2, 2.2},
    color_start = {{150, 230, 255, 255}, {200, 245, 255, 255}}, color_end = {{150, 230, 255, 255}, {200, 245, 255, 255}}, fade = true,
    scale = {SCALE, SCALE + 2}, rotation = {0, math.TAU}, spin = {-1, 1}, origin = {GLINT_SIZE / 2, GLINT_SIZE / 2},
}
glint_box: [4]u8              // the glint's trim box as baked
glint_share: f32              // the share of the frame its trim box covers
glint_burst: gp.ParticleBurst
glint_trimmed: [GLINT_PROBE * GLINT_PROBE * 4]u8   // the probe region around the still glint, drawn trimmed
glint_difference: f32         // mean difference of the still glint drawn trimmed and over its whole quad, of 255
glint_pixels: int             // pixels of the still glint (blue over red) in the probe region
GLINT_PROBE :: 240
GLINT_AT :: [2]f32{1000, 400}

// The glint's alpha at texel (x, y) of its frame: a soft core and four thin rays, nothing beyond 5 texels from the middle
glint_alpha :: proc(x, y: int) -> u8 {
    d: [2]f32 = {f32(x) + 0.5 - GLINT_SIZE / 2, f32(y) + 0.5 - GLINT_SIZE / 2}
    core: f32 = math.exp(-(d.x * d.x + d.y * d.y) / 3)
    rays: f32 = max(1 - abs(d.x) / 5, 0) * max(1 - abs(d.y) / 1.2, 0) + max(1 - abs(d.y) / 5, 0) * max(1 - abs(d.x) / 1.2, 0)
    a: f32 = clamp(core + rays * 0.9, 0, 1)
    return u8(a * 255) if a * 255 >= 1 else 0
}

// One still glint at GLINT_AT (no speed, turn or fade, a long life), trimmed or over its whole frame: the two pictures must agree
glint_still :: proc(trimmed: bool) {
    params: gp.SpawnParams = glint_here()
    params.shape, params.extent, params.speed, params.spin, params.rotation = .POINT, {}, {}, {}, {}
    params.position = GLINT_AT
    params.lifetime = {30, 30}
    params.fade = false
    params.scale = {SCALE + 2, SCALE + 2}
    params.color_start = {{120, 200, 255, 255}, {120, 200, 255, 255}}
    params.color_end = params.color_start
    if !trimmed { params.sprite.trim = 0 }
    glint_burst = gp.ParticleSystemSpawn(&system, params, 1)
}

glint_here :: proc() -> gp.SpawnParams {
    params: gp.SpawnParams = GLINT
    params.position = {VIEW_W / 2, VIEW_H / 2}
    params.sprite = {rect = {0, f32(glint_y), GLINT_SIZE, GLINT_SIZE}, trim = GLINT_TRIM}
    return params
}

// The probe region around the still glint, and its blue pixels (the dust is grey, the burst orange)
glint_probe :: proc(out: []u8) -> (blue: int) {
    particles_drawer.pixels(VIEW_W, VIEW_H, pixels[:])
    x0, y0: int = int(GLINT_AT.x) - GLINT_PROBE / 2, int(GLINT_AT.y) - GLINT_PROBE / 2
    for y in 0 ..< GLINT_PROBE {
        copy(out[y * GLINT_PROBE * 4:][:GLINT_PROBE * 4], pixels[((y0 + y) * VIEW_W + x0) * 4:][:GLINT_PROBE * 4])
    }
    for i in 0 ..< GLINT_PROBE * GLINT_PROBE {
        if int(out[i * 4 + 2]) - int(out[i * 4]) > 40 { blue += 1 }
    }
    return
}

init :: proc(ctx: ^kit.Context) {
    ctx.background = kit.BLACK
    gp.ParticleSystemInit(&system, ring[:], seed = 4242)
    gp.ParticleCurveBake(&curve_rows[CURVE_EMBER - 1], {{0, {1, 1, 1, 1}}, {0.5, {1, 0.85, 0.7, 1}}, {0.8, {0.8, 0.5, 0.35, 0.8}}, {1, {0.5, 0.25, 0.15, 0}}})
    gp.ParticleCurveBake(&curve_rows[CURVE_EMBER_SIZE - 1], {{0, {0, 0, 0, 1}}, {0.6, {0.15, 0, 0, 1}}, {1, {1, 0, 0, 1}}})
    y_up = false
    count_index, rounded, carry, bursts, alive, dirty_bytes, alive_after_clear, lit_pixels = 0, false, 0, 0, 0, 0, -1, 0
    drawer_ready = false
    if particles_drawer.init != nil {
        img, err := png.load_from_bytes(#load("../../../assets/textures/dust_4_strip.png"), {.alpha_add_if_missing}, context.temp_allocator)
        if err == nil {
            width, height, curves_y := atlas_make(img.pixels[:], img.width, img.height)
            system.curves = {origin = {0, f32(curves_y)}, rows = curve_rows[:], trim_origin = {0, f32(curves_y + CURVE_COUNT)}, trims = trim_rows[:]}
            drawer_ready = particles_drawer.init(atlas[:width * height * 4], width, height, CAPACITY)
        }
        image.destroy(img, context.temp_allocator)
    }
    // the CPU demo starts full: the first particles are born up to a life ago, as if the stream had always run
    counts: [4]int = COUNTS
    _ = gp.ParticleSystemSpawnAt(&system, dust_here(), counts[count_index], 0, MEAN_LIFE)
}

// The strip's pixels with the curve rows and the trim row under them, in `atlas`
atlas_make :: proc(strip: []u8, strip_w, strip_h: int) -> (width, height, curves_y: int) {
    width = max(strip_w, gp.CURVE_WIDTH)
    curves_y = strip_h + 2
    glint_y = curves_y + CURVE_COUNT + 2
    height = glint_y + GLINT_SIZE
    width = max(width, GLINT_SIZE)
    assert(width <= ATLAS_MAX_W && height <= ATLAS_MAX_H)
    for &v in atlas { v = 0 }
    for y in 0 ..< strip_h {
        copy(atlas[y * width * 4:][:strip_w * 4], strip[y * strip_w * 4:][:strip_w * 4])
    }
    for row, r in curve_rows {
        for pixel, x in row {
            at: int = ((curves_y + r) * width + x) * 4
            atlas[at], atlas[at + 1], atlas[at + 2], atlas[at + 3] = pixel.r, pixel.g, pixel.b, pixel.a
        }
    }
    for y in 0 ..< GLINT_SIZE {
        for x in 0 ..< GLINT_SIZE {
            at: int = ((glint_y + y) * width + x) * 4
            atlas[at], atlas[at + 1], atlas[at + 2], atlas[at + 3] = 255, 255, 255, glint_alpha(x, y)
        }
    }
    gp.ParticleTrimBake(atlas[:width * height * 4], width, DUST.sprite, trim_rows[DUST_TRIM - 1:])
    gp.ParticleTrimBake(atlas[:width * height * 4], width, glint_here().sprite, trim_rows[GLINT_TRIM - 1:])
    glint_box = trim_rows[GLINT_TRIM - 1]
    glint_share = f32(int(glint_box[2]) - int(glint_box[0])) * f32(int(glint_box[3]) - int(glint_box[1])) / (255 * 255)
    for box, k in trim_rows {
        at: int = ((curves_y + CURVE_COUNT) * width + k) * 4
        atlas[at], atlas[at + 1], atlas[at + 2], atlas[at + 3] = box[0], box[1], box[2], box[3]
    }
    return
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
    if drawer_ready { particles_drawer.unload() }
    drawer_ready = false
}

dust_here :: proc() -> gp.SpawnParams {
    params: gp.SpawnParams = DUST
    params.position = {VIEW_W / 2, VIEW_H / 2}
    return params
}

// A burst of its own properties in the same draw: warm dust thrown up from a ring, falling, frames picked at random, mirrored at random.
// `at` is a point of the picture (y down); in the y up world it is placed at the same spot of the screen and falls to the screen's bottom.
burst :: proc(at: [2]f32) {
    params: gp.SpawnParams = DUST
    last_burst_screen = at
    up: f32 = 1 if y_up else -1
    params.position = {at.x, VIEW_H - at.y} if y_up else at
    params.shape = .RING
    params.extent = {12, 0}
    params.direction = {0, up}
    params.spread = 1.2
    params.speed = {150, 320}
    params.acceleration = {0, -420 * up}
    params.drag = 0.6
    params.lifetime = {1, 1.8}
    params.color_start = {{255, 200, 90, 255}, {255, 120, 60, 255}}
    params.color_end = {{255, 60, 30, 255}, {200, 40, 20, 255}}
    params.scale = {SCALE, SCALE * 2}
    params.scale_end = 0.4
    params.random_flip = true
    params.spin = {-6, 6}
    params.sprite.random_frame = true
    params.color_curve, params.size_curve = CURVE_EMBER, CURVE_EMBER_SIZE
    last_burst = gp.ParticleSystemSpawn(&system, params, 400)
    bursts += 1
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = ctx.delta_time
    gp.ParticleSystemUpdate(&system, dt)
    counts: [4]int = COUNTS
    if kit.KeyPressed(&ctx.input, .UP) { count_index = min(count_index + 1, len(counts) - 1) }
    if kit.KeyPressed(&ctx.input, .DOWN) { count_index = max(count_index - 1, 0) }
    if kit.KeyPressed(&ctx.input, .ENTER) { rounded = !rounded }
    if kit.KeyPressed(&ctx.input, .F) { y_up = !y_up }
    if kit.KeyPressed(&ctx.input, .SPACE) { burst({VIEW_W / 2 + f32(bursts % 5 - 2) * 200, VIEW_H * 0.7}) }
    if .LEFT in ctx.input.mouse_pressed { burst(ctx.input.mouse_position) }
    if kit.KeyPressed(&ctx.input, .K) { gp.ParticleBurstKill(&system, last_burst) }
    if kit.KeyPressed(&ctx.input, .G) { _ = gp.ParticleSystemSpawn(&system, glint_here(), 40) }
    if kit.KeyPressed(&ctx.input, .C) {
        gp.ParticleSystemClear(&system)
        alive_after_clear = gp.ParticleSystemAlive(&system)
    }
    // the stream that keeps about `count` alive: count / mean life per second
    _ = gp.ParticleSystemEmit(&system, dust_here(), f32(counts[count_index]) / MEAN_LIFE, dt, &carry)
    dirty_bytes = gp.ParticleSystemDirtyBytes(&system)
    alive = gp.ParticleSystemAlive(&system)
    // the drawer's update marks the ring clean; without one (headless) nobody else would
    if !drawer_ready { gp.ParticleSystemClean(&system) }
}

draw :: proc(ctx: ^kit.Context) {
    if drawer_ready {
        // the measurement: a sync first empties the queue, the one after waits for this render's GPU work
        if measure_on { particles_drawer.sync() }
        render_start: time.Tick = time.tick_now()
        native, flipped := particles_drawer.render(&system, VIEW_W, VIEW_H, SCALE if rounded else 0, BACKGROUND, y_up)
        if measure_on {
            cpu: f64 = time.duration_milliseconds(time.tick_since(render_start))
            particles_drawer.sync()
            mode: int = 1 if measure_trimmed else 0
            if measure_count[mode] < MEASURE_FRAMES {
                measure_cpu[mode][measure_count[mode]] = cpu
                measure_times[mode][measure_count[mode]] = time.duration_milliseconds(time.tick_since(render_start))
                measure_count[mode] += 1
            }
        }
        kit.TextureUnload(ctx, view_texture)
        view_texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, view_texture, {0, 0, VIEW_W, VIEW_H})
    }
    counts: [4]int = COUNTS
    uploaded: int = particles_drawer.uploaded() if drawer_ready else 0
    kit.DrawText(ctx, fmt.tprintf("dust on the GPU: %d alive (about %d wanted), 1 draw call (%s); spawned this frame %d bytes, copied to the GPU %.1f KB", alive, counts[count_index],
        particles_drawer.name if drawer_ready else "no GPU drawer", dirty_bytes, f32(uploaded) / 1024), {10, 10}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("UP/DOWN how much dust   ENTER rounded position: %s   F world y: %s   SPACE or click: a burst   K ends it   G glints   C clears", "on" if rounded else "off", "up (flip_y)" if y_up else "down"), {10, 32}, 18, kit.GRAY)
}

read_lit :: proc(ctx: ^kit.Context) -> bool {
    if !drawer_ready { return true }
    particles_drawer.pixels(VIEW_W, VIEW_H, pixels[:])
    lit_pixels = 0
    for i in 0 ..< VIEW_W * VIEW_H {
        if int(pixels[i * 4]) + int(pixels[i * 4 + 1]) + int(pixels[i * 4 + 2]) > 90 { lit_pixels += 1 }
    }
    return true
}

alive_before: int

// Where the warm burst is on the picture: the centre of its orange pixels (the dust is grey). With y up the shader has to turn the world
// upside down for it to land where it was asked for.
find_burst :: proc(ctx: ^kit.Context) -> bool {
    if !drawer_ready { return true }
    particles_drawer.pixels(VIEW_W, VIEW_H, pixels[:])
    sum: [2]f32
    orange_pixels = 0
    for y in 60 ..< VIEW_H {
        for x in 0 ..< VIEW_W {
            i: int = (y * VIEW_W + x) * 4
            r, g, b: int = int(pixels[i]), int(pixels[i + 1]), int(pixels[i + 2])
            if r > 150 && r - b > 90 && g < r - 20 {
                sum += {f32(x), f32(y)}
                orange_pixels += 1
            }
        }
    }
    if orange_pixels > 0 { burst_centre = sum / f32(orange_pixels) }
    return true
}

script_head: []kit.Step = {
    kit.Wait(120),
    // a window installs a drawer; the other checks skip without one, so a shader that does not compile would pass them all
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_drawer.init == nil || drawer_ready }, "the GPU drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive >= 70 && alive <= 130 }, "about 100 dust particles, as the CPU demo"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 300 }, "the GPU drew the dust"),
    kit.Tap(.ENTER),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rounded }, "ENTER rounds the positions"),
}

// On the desktop the stream ramps up to 100 000 and down again (about 480 frames of many sprites)
script_desktop: []kit.Step = {
    kit.Tap(.UP), kit.Tap(.UP), kit.Tap(.UP),
    kit.Wait(240),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 70000 && system.refused == 0 }, "UP takes it to about 100 000, the ring holds them"),
    // 833 spawned a frame; with the ring 3/4 full the spawns step over living slots and the written run is about 3 times that: still a few
    // percent of the ring, which is what a draw would copy without the dirty runs
    kit.Check(proc(ctx: ^kit.Context) -> bool { return dirty_bytes < CAPACITY * gp.PARTICLE_BYTES / 20 }, "a frame writes a few percent of the ring, not all of it"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 100000 }, "the GPU drew 100 000 dust particles"),
    kit.Tap(.DOWN), kit.Tap(.DOWN), kit.Tap(.DOWN),
    kit.Wait(240),
    kit.Check(proc(ctx: ^kit.Context) -> bool { alive_before = alive; return alive < 200 }, "DOWN brings it back to about 100"),
}

// A headless browser draws WebGL on the CPU: those 480 frames were most of about 500 s. What the web can break is the GPU side, the upload
// of a nearly full ring into the instance texture and the draw of 100 000 sprites, so the page spawns them at once, draws two frames and
// clears; the stream, the ring's refusals and the dirty share of a ramp are the same code on the desktop. -define:PARTICLES_WEB_SCRIPT=true
// plays it on the desktop.
WEB :: ODIN_OS == .JS || #config(PARTICLES_WEB_SCRIPT, false)
script_web: []kit.Step = {
    kit.Check(proc(ctx: ^kit.Context) -> bool { _ = gp.ParticleSystemSpawn(&system, dust_here(), 100_000 - alive); return true }, "spawn up to 100 000 at once"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 99000 && system.refused == 0 }, "the ring holds 100 000"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return dirty_bytes < CAPACITY * gp.PARTICLE_BYTES / 20 }, "the frame after the spawn writes only the stream"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 100000 }, "the GPU drew 100 000 dust particles"),
    kit.Tap(.C),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { alive_before = alive; return alive < 200 }, "C takes it back under 200"),
}

script_tail: []kit.Step = {
    // a sprite with room around it: the trim box keeps its quad to the star, and the picture is the same as over the whole frame
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || (glint_share > 0.05 && glint_share < 0.2) }, "the glint's trim box is under a fifth of its frame"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { glint_still(true); return true }, "a still glint, trimmed"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { if drawer_ready { glint_pixels = glint_probe(glint_trimmed[:]) }; return true }, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { gp.ParticleBurstKill(&system, glint_burst); glint_still(false); return true }, "the same glint over its whole frame"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !drawer_ready { return true }
        whole: [GLINT_PROBE * GLINT_PROBE * 4]u8
        blue: int = glint_probe(whole[:])
        // only the glint's pixels: the dust drifting through the region differs between the two frames
        sum, n: int
        for i in 0 ..< GLINT_PROBE * GLINT_PROBE {
            if int(whole[i * 4 + 2]) - int(whole[i * 4]) <= 40 && int(glint_trimmed[i * 4 + 2]) - int(glint_trimmed[i * 4]) <= 40 { continue }
            for c in 0 ..< 3 { sum += abs(int(whole[i * 4 + c]) - int(glint_trimmed[i * 4 + c])) }
            n += 1
        }
        glint_difference = f32(sum) / f32(max(n * 3, 1))
        fmt.printfln("[DEMO TEST] the still glint: %d pixels trimmed, %d over the whole frame, mean difference %.2f of 255; its box %v is %.1f %% of the frame", glint_pixels, blue, glint_difference, glint_box, glint_share * 100)
        return glint_pixels > 400 && abs(blue - glint_pixels) <= glint_pixels / 50 && glint_difference < 2
    }, "the trimmed glint draws what the whole frame draws"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { gp.ParticleBurstKill(&system, glint_burst); return true }, "end the still glint"),
    kit.Tap(.SPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive >= alive_before + 380 }, "SPACE throws a burst of 400"),
    kit.Tap(.K),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive < alive_before + 50 }, "K ends that burst"),
    kit.Tap(.C),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive_after_clear == 0 }, "C clears every particle"),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive > 40 }, "the stream fills it again"),
    kit.Tap(.SPACE),
    kit.Tap(.ENTER),
    kit.Tap(.G),
    kit.Wait(20),
    kit.Capture("particles_gpu_2d_dust"),
    kit.Wait(1),
    kit.Tap(.F),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return y_up }, "F turns the world y up"),
    kit.Tap(.SPACE),
    kit.Wait(3),
    kit.Check(find_burst, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !drawer_ready { return true }
        d: [2]f32 = burst_centre - last_burst_screen
        return orange_pixels > 200 && abs(d.x) < 40 && abs(d.y) < 40
    }, "with y up the burst is drawn where it was spawned on the screen"),
    kit.Wait(20),
    kit.Capture("particles_gpu_2d_dust_y_up"),
    kit.Wait(1),
}

script_buffer: [128]kit.Step

// The glint measurement (PARTICLES_GLINT_MEASURE): 8 000 still glints over the middle of the picture, drawn in blocks of frames that
// switch between trimmed quads and quads over the whole frame (the burst is ended and spawned again the other way: the same parameters,
// another random spread, alike over 8 000). Each frame is the render and its GPU work between two syncs; the first frames of a block are
// left out (the new burst's upload). Prints `[MEASURE]` lines: medians of each.
MEASURE_GLINTS :: 8000
MEASURE_FRAMES :: 512
MEASURE_BLOCK :: 40
MEASURE_SKIP :: 5
measure_on: bool
measure_trimmed: bool
measure_times: [2][MEASURE_FRAMES]f64
measure_cpu: [2][MEASURE_FRAMES]f64     // the render's own time on the CPU, before the second sync
measure_count: [2]int
measure_block_frame: int

measure_glints :: proc(trimmed: bool) -> gp.SpawnParams {
    params: gp.SpawnParams = glint_here()
    params.speed, params.spin = {}, {}
    params.lifetime = {1000, 1000}
    params.fade = false
    params.scale = {SCALE + 2, SCALE + 2}
    if !trimmed { params.sprite.trim = 0 }
    return params
}

measure_block :: proc(ctx: ^kit.Context) -> bool {
    if measure_on {
        mode: int = 1 if measure_trimmed else 0
        start: int = measure_block_frame
        skip: int = min(MEASURE_SKIP, measure_count[mode] - start)
        copy(measure_times[mode][start:], measure_times[mode][start + skip:measure_count[mode]])
        copy(measure_cpu[mode][start:], measure_cpu[mode][start + skip:measure_count[mode]])
        measure_count[mode] -= skip
        measure_trimmed = !measure_trimmed
    }
    gp.ParticleBurstKill(&system, glint_burst)
    glint_burst = gp.ParticleSystemSpawn(&system, measure_glints(measure_trimmed), MEASURE_GLINTS)
    measure_on = true
    measure_block_frame = measure_count[1 if measure_trimmed else 0]
    return true
}

measure_report :: proc(ctx: ^kit.Context) -> bool {
    measure_on = false
    median :: proc(times: []f64) -> f64 {
        if len(times) == 0 { return 0 }
        slice.sort(times)
        return times[len(times) / 2]
    }
    whole: f64 = median(measure_times[0][:measure_count[0]])
    trimmed: f64 = median(measure_times[1][:measure_count[1]])
    quad: f32 = f32(GLINT_SIZE * (SCALE + 2))
    fmt.printfln("[MEASURE] %s, %d glints of %.0f x %.0f pixels (trim box %.1f %% of the frame), %d particles alive, picture %d x %d", particles_drawer.name if drawer_ready else "no drawer",
        MEASURE_GLINTS, quad, quad, glint_share * 100, alive, VIEW_W, VIEW_H)
    fmt.printfln("[MEASURE] render + GPU, median: whole frames %.2f ms (%d frames), trimmed %.2f ms (%d frames), saved %.2f ms", whole, measure_count[0], trimmed, measure_count[1], whole - trimmed)
    fmt.printfln("[MEASURE] of that the render on the CPU, median: whole frames %.2f ms, trimmed %.2f ms", median(measure_cpu[0][:measure_count[0]]), median(measure_cpu[1][:measure_count[1]]))
    return !drawer_ready || (measure_count[0] > 0 && measure_count[1] > 0)
}

glint_measure_script: []kit.Step = {
    kit.Wait(60),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_drawer.init == nil || drawer_ready }, "the GPU drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || particles_drawer.sync != nil }, "the drawer can sync"),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "a block"), kit.Wait(MEASURE_BLOCK),
    kit.Check(measure_block, "the last block"),
    kit.Check(measure_report, "the glints were timed both ways"),
}

@(init)
buildScript :: proc "contextless" () {
    count: int
    middle: []kit.Step = script_web if WEB else script_desktop
    parts: [3][]kit.Step = {script_head, middle, script_tail}
    when PARTICLES_GLINT_MEASURE { parts = {glint_measure_script, nil, nil} }
    for part in parts {
        for step in part {
            script_buffer[count] = step
            count += 1
        }
    }
    demo_dust.script = script_buffer[:count]
    demos = {demo_dust}
}

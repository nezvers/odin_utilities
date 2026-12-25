#+private file
package demo_common

import "core:fmt"
import "core:image"
import "core:image/png"
import gp ".."
import kit "../../../demo_kit"

@(private = "package")
demo_dust: kit.Demo = {
    name = "dust",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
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

DUST :: gp.SpawnParams{
    shape = .RECT, extent = {(VIEW_W - 100) / 2, (VIEW_H - 100) / 2}, speed = {0, 28}, lifetime = {0.5, 3.5},
    color_start = {{255, 255, 255, 255}, {255, 255, 255, 255}}, color_end = {{255, 255, 255, 255}, {255, 255, 255, 255}}, fade = true,
    scale = {SCALE, SCALE}, rotation_steps = 4, sprite = {rect = {0, 0, 2, 2}, frame_count = 4},
}

init :: proc(ctx: ^kit.Context) {
    ctx.background = kit.BLACK
    gp.ParticleSystemInit(&system, ring[:], seed = 4242)
    y_up = false
    count_index, rounded, carry, bursts, alive, dirty_bytes, alive_after_clear, lit_pixels = 0, false, 0, 0, 0, 0, -1, 0
    drawer_ready = false
    if particles_drawer.init != nil {
        img, err := png.load_from_bytes(#load("../../../assets/textures/dust_4_strip.png"), {.alpha_add_if_missing}, context.temp_allocator)
        if err == nil {
            drawer_ready = particles_drawer.init(img.pixels[:], img.width, img.height, CAPACITY)
        }
        image.destroy(img, context.temp_allocator)
    }
    // the CPU demo starts full: the first particles are born up to a life ago, as if the stream had always run
    counts: [4]int = COUNTS
    _ = gp.ParticleSystemSpawnAt(&system, dust_here(), counts[count_index], 0, MEAN_LIFE)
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
        native, flipped := particles_drawer.render(&system, VIEW_W, VIEW_H, SCALE if rounded else 0, BACKGROUND, y_up)
        kit.TextureUnload(ctx, view_texture)
        view_texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, view_texture, {0, 0, VIEW_W, VIEW_H})
    }
    counts: [4]int = COUNTS
    uploaded: int = particles_drawer.uploaded() if drawer_ready else 0
    kit.DrawText(ctx, fmt.tprintf("dust on the GPU: %d alive (about %d wanted), 1 draw call (%s); spawned this frame %d bytes, copied to the GPU %.1f KB", alive, counts[count_index],
        particles_drawer.name if drawer_ready else "no GPU drawer", dirty_bytes, f32(uploaded) / 1024), {10, 10}, 18, kit.GRAY)
    kit.DrawText(ctx, fmt.tprintf("UP/DOWN how much dust   ENTER rounded position: %s   F world y: %s   SPACE or a click: a burst of its own colours   K ends the last burst   C clears", "on" if rounded else "off", "up (flip_y)" if y_up else "down"), {10, 32}, 18, kit.GRAY)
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

script: []kit.Step = {
    kit.Wait(120),
    // a window installs a drawer; the other checks skip without one, so a shader that does not compile would pass them all
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_drawer.init == nil || drawer_ready }, "the GPU drawer started (its shaders compiled)"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return alive >= 70 && alive <= 130 }, "about 100 dust particles, as the CPU demo"),
    kit.Check(read_lit, "read the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || lit_pixels > 300 }, "the GPU drew the dust"),
    kit.Tap(.ENTER),
    kit.Wait(5),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return rounded }, "ENTER rounds the positions"),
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

#+private file
package demo_common

import "core:fmt"
import "core:time"
import "core:math"
import "core:math/linalg"
import gp ".."
import kit "../../../demo_kit"
import rlight "../../../rendering/lighting"
import rscene "../../../rendering/scene"

// The particles among lit shapes: rendering's scene drawer draws a ground, a crate, a plank and two balls with the sun, the sky light,
// shadows and ambient occlusion into its float target, and calls this demo's particles in its transparent stage (scene_drawer.odin): the
// fire, its smoke and a fountain are tested against the shapes' depth there, fade where they near them by the drawer's linear depth, and
// are tone mapped once with them. The effects demo draws the same particles over flat boxes of its own.
@(private = "package")
demo_scene: kit.Demo = {
    name = "scene",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = measure_script when CAST_MEASURE else script,
}

// `-define:CAST_MEASURE=true` (with `DEMO_TEST`, `DEMO_VSYNC=false`, `-o:speed`) plays the cost of the smoke's shadow casting instead of the script
CAST_MEASURE :: #config(CAST_MEASURE, false)
// with `CAST_MEASURE`: `-define:MEASURE_HALF=true` times the smoke at half size against full size instead (shadows on)
MEASURE_HALF :: #config(MEASURE_HALF, false)

MAIN_CAPACITY :: 4096       // the fire and the fountain: 140 + 450 a second for at most 1.8 s, and room
SMOKE_CAPACITY :: 512       // 22 a second for at most 4 s
BACKGROUND :: [4]u8{12, 14, 22, 255}
VIEW_W :: 1280
VIEW_H :: 720
SOFTNESS :: 0.3
THICKNESS :: 1.0
NEAR :: 0.1
FAR :: 200.0
FOV_DEGREES :: 55.0

Vec3 :: rscene.Vec3

// The scene's storage: fixed, as the drawers' buffers
shape_storage: [3][SCENE_SHAPES]rscene.Instance
triangle_storage: [1]rscene.Instance
highlight_storage: [rscene.Kind][1]rscene.Instance
sort_pairs: [2][SCENE_SHAPES][2]u32
sort_scratch: [SCENE_SHAPES]rscene.Instance
sort_keys: [SCENE_SHAPES]f32
sky_pixels: [rscene.SKY_WIDTH * rscene.SKY_HEIGHT][4]f32

main_ring: [MAIN_CAPACITY]gp.GpuParticle
smoke_ring: [SMOKE_CAPACITY]gp.GpuParticle
pixels: [6][VIEW_W * VIEW_H * 4]u8      // the picture with the particles, without them, with the hard cut, and without the sun's shadow on them

State :: struct {
    scene:          rscene.Scene,
    sky:            rscene.Sky,
    settings:       rscene.Settings,
    ao_auto:        rlight.GtaoAuto,
    frame:          rscene.Frame,
    main, smoke:    gp.ParticleSystem,
    fountain_carry: f32,
    fire_carry:     f32,
    smoke_carry:    f32,
    angle:          f32,
    measure:        rscene.CastMeasure,
    measuring:      bool,
    paused:         bool,   // SPACE: the particles stand still (their time stops), so two pictures differ only by a switch
    particles:      bool,   // P: the hook draws the particles
    soft:           bool,   // S: they fade near the shapes, else the hard cut of the depth test
    casting:        bool,   // C: the smoke casts a shadow
    lamp_smoke:     bool,   // the smoke casts into the lamp's views
    lamp:           bool,   // a lamp with shadows stands by the smoke (the script turns it on)
    differ_lamp:    int,    // pixels that the smoke's shadow from the lamp changes
    half:           bool,   // R: the smoke in the half resolution pass
    differ_half:    int,    // pixels that the half resolution pass changes
    shaded:         bool,   // H: the sun's shadow falls on the smoke and the fountain
    lit:            bool,   // L: the smoke and the fountain take the sun and the sky (the fire shines by itself), else their colours as they are
    drawer_ready:   bool,
    texture:        kit.Texture,
    alive:          int,
    differ_hook:    int,    // pixels that the particles change
    differ_soft:    int,    // pixels that the soft fade changes against the hard cut
    differ_cast:    int,    // pixels that the smoke's shadow changes
    differ_shade:   int,    // pixels that the sun's shadow on the particles changes
    differ_lit:     int,    // pixels that the light of the frame changes against the particles' own colours
}

state: ^State

init :: proc(ctx: ^kit.Context) {
    state = new(State)
    storage: [rscene.Kind][]rscene.Instance = {.CUBE = shape_storage[0][:], .SPHERE = shape_storage[1][:], .CAPSULE = shape_storage[2][:], .TRIANGLE = triangle_storage[:]}
    highlight: [rscene.Kind][]rscene.Instance
    for kind in rscene.Kind { highlight[kind] = highlight_storage[kind][:] }
    rscene.SceneInit(&state.scene, storage, highlight, {pairs = {sort_pairs[0][:], sort_pairs[1][:]}, scratch = sort_scratch[:], keys = sort_keys[:]})
    rscene.SkyInit(&state.sky, sky_pixels[:])
    state.settings = rscene.SETTINGS_DEFAULT
    // stored pictures: the full resolution occlusion on every GPU and no dither, as rendering's Scene demo takes them
    state.settings.ao_resolution = .FULL
    state.settings.dither = false
    atlas_make()
    gp.ParticleSystemInit(&state.main, main_ring[:], {ATLAS_W, ATLAS_H}, seed = 21)
    state.main.curves = atlas_curves()
    gp.ParticleSystemInit(&state.smoke, smoke_ring[:], {ATLAS_W, ATLAS_H}, seed = 22)
    state.smoke.curves = state.main.curves
    state.angle = 0.55
    state.particles, state.soft, state.lit, state.shaded, state.casting = true, true, true, true, true
    state.drawer_ready = particles_scene_drawer.init != nil && particles_scene_drawer.init(atlas_pixels[:], ATLAS_W, ATLAS_H, {SMOKE_CAPACITY, MAIN_CAPACITY})
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, state.texture)
    if state.drawer_ready { particles_scene_drawer.unload() }
    free(state)
    state = nil
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = ctx.delta_time
    if kit.KeyPressed(&ctx.input, .SPACE) { state.paused = !state.paused }
    if kit.KeyPressed(&ctx.input, .P) { state.particles = !state.particles }
    if kit.KeyPressed(&ctx.input, .S) { state.soft = !state.soft }
    if kit.KeyPressed(&ctx.input, .L) { state.lit = !state.lit }
    if kit.KeyPressed(&ctx.input, .H) { state.shaded = !state.shaded }
    if kit.KeyPressed(&ctx.input, .C) { state.casting = !state.casting }
    if kit.KeyPressed(&ctx.input, .R) { state.half = !state.half }
    if kit.KeyDown(&ctx.input, .LEFT) { state.angle -= dt }
    if kit.KeyDown(&ctx.input, .RIGHT) { state.angle += dt }
    if !state.paused {
        gp.ParticleSystemUpdate(&state.main, dt)
        gp.ParticleSystemUpdate(&state.smoke, dt)
        _ = gp.ParticleSystemEmit(&state.main, FOUNTAIN, 450, dt, &state.fountain_carry)
        _ = gp.ParticleSystemEmit(&state.main, FIRE, 140, dt, &state.fire_carry)
        _ = gp.ParticleSystemEmit(&state.smoke, SMOKE, 22, dt, &state.smoke_carry)
    }
    state.alive = gp.ParticleSystemAlive(&state.main) + gp.ParticleSystemAlive(&state.smoke)
    // the drawer's upload marks the rings clean; without one (headless) nobody else would
    if !state.drawer_ready {
        gp.ParticleSystemClean(&state.main)
        gp.ParticleSystemClean(&state.smoke)
    }
}

// A box turned by `yaw` around the vertical, `size` its edges
yaw_box :: proc(center, size: Vec3, yaw: f32, color, material: [4]f32) -> rscene.Instance {
    c: f32 = math.cos(yaw)
    s: f32 = math.sin(yaw)
    axes: [3]Vec3 = {Vec3{c, 0, -s} * size.x, Vec3{0, 1, 0} * size.y, Vec3{s, 0, c} * size.z}
    return rscene.InstanceBox(axes, center, color, material)
}

IDENTITY :: [3]Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

// A lamp above and beside the smoke: its shadow is the smoke's on the ground and the plank
LAMP :: rscene.Light{position = {9.0, 5.0, 1.0}, range = 20, color = {260, 230, 170}, shadow = true}

// The shapes: the crate by the fire and the plank the smoke rises through stand where the effects demo has them (the spawns are shared)
build_scene :: proc(eye: Vec3) {
    scene: ^rscene.Scene = &state.scene
    rscene.SceneClear(scene)
    wood: [4]f32 = rscene.InstanceMaterial(0, 0.8)
    ground_axes: [3]Vec3 = {{40, 0, 0}, {0, 0.5, 0}, {0, 0, 40}}
    rscene.SceneAppend(scene, .CUBE, rscene.InstanceBox(ground_axes, {0, -0.25, 0}, rscene.ColorLinear({0.42, 0.44, 0.48, 1}), rscene.InstanceMaterial(0, 0.9, rscene.GRID_CELL)))
    rscene.SceneAppend(scene, .CUBE, yaw_box({2.75, 0.45, 0.45}, {0.8, 0.9, 0.8}, 0, rscene.ColorLinear({0.55, 0.38, 0.24, 1}), wood))
    rscene.SceneAppend(scene, .CUBE, yaw_box({3.9, 2.5, 0}, {1.6, 0.2, 1.8}, 0, rscene.ColorLinear({0.45, 0.33, 0.21, 1}), wood))
    rscene.SceneAppend(scene, .CUBE, yaw_box({0.2, 0.5, -1.8}, {1.6, 1.0, 0.6}, 0.35, rscene.ColorLinear({0.35, 0.55, 0.85, 1}), rscene.InstanceMaterial(0, 0.55)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {-1.2, 0.6, 1.4}, 0.6, rscene.ColorLinear({0.85, 0.25, 0.2, 1}), rscene.InstanceMaterial(0, 0.5)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {-2.6, 0.45, -0.9}, 0.45, rscene.ColorLinear({1.0, 0.78, 0.34, 1}), rscene.InstanceMaterial(1, 0.3)))
    rscene.SceneFinish(scene, eye)
}

draw :: proc(ctx: ^kit.Context) {
    eye: Vec3 = {math.sin(state.angle) * 12, 4.2, math.cos(state.angle) * 12}
    target: Vec3 = {0.5, 1.6, 0}
    forward: Vec3 = linalg.normalize(target - eye)
    right: Vec3 = linalg.normalize(linalg.cross(forward, Vec3{0, 1, 0}))
    up: Vec3 = linalg.cross(right, forward)
    build_scene(eye)
    view: rscene.View = {eye = eye, right = right, up = up, back = -forward, fov = FOV_DEGREES * math.RAD_PER_DEG, near = NEAR, far = FAR}
    state.frame = rscene.FrameMake(view, state.settings, &state.sky)
    if state.lamp { _ = rscene.FrameLightAdd(&state.frame, LAMP) }
    if state.drawer_ready {
        inputs: ParticlesSceneInputs = {
            scene = &state.scene, frame = state.frame, sky = &state.sky, shadow = .CASCADED, ao_auto = &state.ao_auto,
            softness = SOFTNESS if state.soft else 0, thickness = THICKNESS,
            light = rscene.FrameDiffuseLight(state.frame, &state.sky) if state.lit else {},
            sun = rscene.FrameSunDiffuse(state.frame) if state.lit && state.shaded else {},
            casts = state.casting, lamp_casts = state.lamp_smoke, half = state.half,
        }
        if state.particles { inputs.systems = {&state.smoke, &state.main} }
        timed: bool = state.measuring && rscene.CastMeasureBegin(&state.measure, &state.half if MEASURE_HALF else &state.casting)
        inputs.casts = state.casting
        inputs.half = state.half
        if timed {
            particles_scene_drawer.wait()
            state.measure.start = time.tick_now()
        }
        native, flipped := particles_scene_drawer.render(inputs, VIEW_W, VIEW_H, BACKGROUND)
        if timed {
            particles_scene_drawer.wait()
            rscene.CastMeasureEnd(&state.measure)
        }
        kit.TextureUnload(ctx, state.texture)
        state.texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, state.texture, {0, 0, VIEW_W, VIEW_H})
    } else {
        kit.DrawRect(ctx, {0, 0, VIEW_W, VIEW_H}, {BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255})
    }
    name: string = particles_scene_drawer.name if state.drawer_ready else "no GPU scene drawer"
    kit.DrawText(ctx, fmt.tprintf("Particles in rendering's scene drawer (%s): %d alive", name, state.alive), {16, 12}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("P particles: %s   S soft edges: %s   L lit by sun and sky: %s   H their shadow: %s   C smoke casts: %s   R half size: %s   SPACE pause: %s   LEFT / RIGHT turn", on_off(state.particles), on_off(state.soft), on_off(state.lit), on_off(state.shaded), on_off(state.casting), on_off(state.half), on_off(state.paused)), {16, 40}, 18, kit.WHITE)
}

on_off :: proc(on: bool) -> string { return "on" if on else "off" }

// Reads the picture of the last render into `pixels[slot]`; nothing to read without a drawer
read_into :: proc(slot: int) -> bool {
    if !state.drawer_ready { return true }
    return particles_scene_drawer.read(pixels[slot][:])
}

// Pixels whose colour differs by more than 30 (the sum over rgb) between two read pictures
differing :: proc(a, b: int) -> int {
    count: int = 0
    for i in 0 ..< VIEW_W * VIEW_H {
        at: int = i * 4
        d: int = abs(int(pixels[a][at]) - int(pixels[b][at])) + abs(int(pixels[a][at + 1]) - int(pixels[b][at + 1])) + abs(int(pixels[a][at + 2]) - int(pixels[b][at + 2]))
        if d > 30 { count += 1 }
    }
    return count
}

script := []kit.Step{
    kit.Check(proc(ctx: ^kit.Context) -> bool { return particles_scene_drawer.init == nil || state.drawer_ready }, "the scene drawer and the particle drawers started (their shaders compiled)"),
    kit.Wait(150),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.alive > 300 }, "the fire, the smoke and the fountain live"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.main.refused + state.smoke.refused == 0 }, "the rings are big enough"),
    kit.Tap(.SPACE),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: ParticlesSceneSeen = particles_scene_seen
        return !state.drawer_ready || (seen.transparent && seen.linear && seen.depth && seen.drawn == SCENE_SYSTEMS)
    }, "the hook drew both systems in the transparent stage, into the float target, with the scene's depth"),
    kit.Capture("particles_gpu_3d_scene"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return read_into(0) }, "read the picture with the particles"),
    kit.Tap(.P),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(1) { return false }
        if state.drawer_ready { state.differ_hook = differing(0, 1) }
        return !state.drawer_ready || state.differ_hook > 5000
    }, "the particles drawn through the hook change the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || particles_scene_seen.drawn == 0 }, "P leaves them out"),
    kit.Tap(.P),
    kit.Tap(.S),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(2) { return false }
        if state.drawer_ready {
            state.differ_soft = differing(0, 2)
            fmt.printfln("[DEMO TEST] particles drawn through the hook change %d pixels, the soft fade %d", state.differ_hook, state.differ_soft)
        }
        // the smoke under the plank and the flames at the crate; a little, the rest of the picture is the same
        return !state.drawer_ready || (state.differ_soft > 100 && state.differ_soft < state.differ_hook)
    }, "the soft fade by the scene drawer's linear depth differs from the hard cut where the particles meet the shapes"),
    kit.Tap(.S),
    kit.Tap(.L),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(1) { return false }
        if state.drawer_ready {
            state.differ_lit = differing(0, 1)
            fmt.printfln("[DEMO TEST] the sun and the sky on the smoke and the fountain change %d pixels", state.differ_lit)
        }
        return !state.drawer_ready || state.differ_lit > 1000
    }, "L takes the sun and the sky off the smoke and the fountain, and the picture shows it"),
    kit.Tap(.L),
    kit.Tap(.H),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(3) { return false }
        if state.drawer_ready && particles_scene_drawer.receives {
            state.differ_shade = differing(0, 3)
            fmt.printfln("[DEMO TEST] the sun's shadow on the smoke and the fountain changes %d pixels", state.differ_shade)
            return state.differ_shade > 50
        }
        return true
    }, "H takes the sun's shadow off the smoke and the fountain, and the picture shows it"),
    kit.Tap(.H),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if state.drawer_ready && particles_scene_drawer.casts {
            state.differ_cast = differing(0, 4)
            fmt.printfln("[DEMO TEST] the smoke's shadow changes %d pixels", state.differ_cast)
            return state.differ_cast > 50 && particles_scene_seen.shadow_casts == 0
        }
        return true
    }, "C takes the smoke's shadow away (and the stage drew nothing)"),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || !particles_scene_drawer.casts || particles_scene_seen.shadow_casts >= 3 }, "with C the hook cast into the cascades"),
    // the same smoke in the views of a lamp's shadow
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp = true; state.casting = false; state.lamp_smoke = false; return true }, "a lamp with shadows stands over the smoke, which does not cast into its views"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return read_into(3) }, "the picture with the lamp is read"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp_smoke = true; return true }, "the smoke casts into the lamp's views"),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if state.drawer_ready && particles_scene_drawer.lamp_casts {
            state.differ_lamp = differing(3, 4)
            fmt.printfln("[DEMO TEST] the smoke's shadow from the lamp changes %d pixels (%d view calls)", state.differ_lamp, particles_scene_seen.light_casts)
            return state.differ_lamp > 30 && particles_scene_seen.light_casts >= 6
        }
        return true
    }, "the smoke shadows the ground and the plank from the lamp"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.lamp = false; state.lamp_smoke = false; state.casting = true; return true }, "the lamp goes away"),
    kit.Wait(2),
    kit.Tap(.R),
    kit.Wait(2),
    kit.Capture("particles_gpu_3d_scene_half"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(5) { return false }
        if state.drawer_ready && particles_scene_drawer.halves {
            state.differ_half = differing(0, 5)
            fmt.printfln("[DEMO TEST] the smoke at half size changes %d pixels (the particles %d)", state.differ_half, state.differ_hook)
            return particles_scene_seen.half && state.differ_half < state.differ_hook / 20
        }
        return true
    }, "R draws the smoke in the half resolution pass and the picture stays close to the full size one"),
    kit.Tap(.R),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !particles_scene_seen.half }, "R again draws it at full size"),
    kit.Tap(.SPACE),
    kit.Wait(30),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.paused && state.soft && state.particles && state.lit && state.alive > 300 }, "everything runs again"),
}

// The cost of the smoke's shadow casting (rendering/scene measure_cast.odin): the particles stand still, the cases take turns
measure_script: []kit.Step = {
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || particles_scene_drawer.wait != nil }, "the scene drawer started and can wait for the GPU"),
    kit.Tap(.SPACE),
    kit.Wait(rscene.CAST_WARM),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.measuring = true; return true }, "the measure starts"),
    kit.Wait(rscene.CAST_FRAMES + 2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.measuring = false
        if !state.drawer_ready { return true }
        if MEASURE_HALF {
            rscene.CastMeasureReport(&state.measure, "particles scene, smoke half size", particles_scene_drawer.name, {VIEW_W, VIEW_H}, "full size", "half size")
        } else {
            rscene.CastMeasureReport(&state.measure, "particles scene, smoke casting", particles_scene_drawer.name, {VIEW_W, VIEW_H})
        }
        return rscene.CastMeasureDone(&state.measure)
    }, "both cases were timed and the medians are printed"),
}

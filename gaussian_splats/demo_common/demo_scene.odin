#+private file
package demo_common

import "core:fmt"
import "core:time"
import "core:math"
import "core:math/linalg"
import splats ".."
import kit "../../demo_kit"
import rlight "../../rendering/lighting"
import rscene "../../rendering/scene"

// The garden among lit shapes: rendering's scene drawer draws a ground, a crate the knot runs through, a ball in its middle, a wall behind
// it and a ball in the grass with the sun, the sky light, shadows and ambient occlusion into its float target, and calls this demo's splats
// in its transparent stage (scene_drawer.odin): they fade against the shapes by the drawer's linear depth (the splats are not depth tested,
// so that fade is also what hides them behind a shape) and blend as linear light, tone mapped once with the shapes. The splat demo shows the
// same garden over objects of its own (a CPU ray picture and depth).
@(private = "package")
demo_scene: kit.Demo = {
    name = "scene",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = measure_script when CAST_MEASURE else script,
}

// `-define:CAST_MEASURE=true` (with `DEMO_TEST`, `DEMO_VSYNC=false`, `-o:speed`) plays the cost of the splats' shadow casting instead of the script
CAST_MEASURE :: #config(CAST_MEASURE, false)
// with `CAST_MEASURE`: `-define:MEASURE_HALF=true` times the splats at half size against full size instead (shadows on)
MEASURE_HALF :: #config(MEASURE_HALF, false)
// with `CAST_MEASURE`: `-define:MEASURE_CULL=true` looks away from the garden (a tenth of it in view) and times the cast set (only the splats whose shadow can fall into the view) against the whole cloud
MEASURE_CULL :: #config(MEASURE_CULL, false)

CLOUD_MAX :: 12000      // the garden is 11 400 splats
BACKGROUND :: [4]u8{12, 14, 22, 255}
VIEW_W :: 1280
VIEW_H :: 720
SOFTNESS :: 0.3
NEAR :: 0.1
FAR :: 200.0
// the vertical field: a smaller one fills more of the picture with the same splats (`-define:SCENE_FOV=15` for the half size measure at a bigger fill)
SCENE_FOV :: #config(SCENE_FOV, 47.0)
FOV_DEGREES :: SCENE_FOV
TARGET :: Vec3{0, 1.3, 0}
// with MEASURE_CULL the camera looks away from the garden: a tenth of it is in view
CAMERA_AIM :: Vec3{-12, 1.3, 12} when MEASURE_CULL else TARGET
DISTANCE :: 9.0
ELEVATION :: 0.3

Vec3 :: rscene.Vec3

// The scene's storage: fixed, as the drawers' buffers
shape_storage: [3][SCENE_SHAPES]rscene.Instance
triangle_storage: [1]rscene.Instance
highlight_storage: [rscene.Kind][1]rscene.Instance
sort_pairs: [2][SCENE_SHAPES][2]u32
sort_scratch: [SCENE_SHAPES]rscene.Instance
sort_keys: [SCENE_SHAPES]f32
sky_pixels: [rscene.SKY_WIDTH * rscene.SKY_HEIGHT][4]f32

cloud: [CLOUD_MAX]splats.Splat
projected: [CLOUD_MAX]splats.Projected
order: [CLOUD_MAX]u32
keys: [CLOUD_MAX]u16
counts: [splats.SORT_BUCKETS]u32
pixels: [5][VIEW_W * VIEW_H * 4]u8      // the picture with the splats, without them, with the cut instead of the soft fade, without their shadow, at half size

State :: struct {
    scene:        rscene.Scene,
    sky:          rscene.Sky,
    settings:     rscene.Settings,
    ao_auto:      rlight.GtaoAuto,
    frame:        rscene.Frame,
    count:        int,    // splats of the garden
    visible:      int,    // projected this frame
    azimuth:      f32,
    splats_on:    bool,   // P: the hook draws the splats
    soft:         bool,   // S: they fade near the shapes, else they are cut at them
    casting:      bool,   // C: they cast a shadow
    half:         bool,   // H: they go into the half size pass
    cull:         bool,   // the cast set is the splats whose shadow can fall into the view (else the whole cloud)
    measure:      rscene.CastMeasure,
    measuring:    bool,
    drawer_ready: bool,
    texture:      kit.Texture,
    differ_hook:  int,    // pixels that the splats change
    differ_soft:  int,    // pixels that the soft fade changes against the cut
    differ_cast:  int,    // pixels that their shadow changes
    differ_half:  int,    // pixels that the half size pass changes against full size
    lamp:         bool,   // L: a shadowed lamp beside the garden
    differ_lamp:  int,    // pixels that the splats' shadow changes under the lamp
    lamp_views:   int,    // most views of the lamp the splats were drawn into in one frame
}

LAMP :: rscene.Light{position = {5.0, 4.0, 2.0}, range = 20, color = {260, 230, 170}, shadow = true}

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
    state.count = sceneProcedural(cloud[:])
    state.azimuth = 0.6
    state.splats_on, state.soft, state.casting, state.cull = true, true, true, true
    state.drawer_ready = splats_scene_drawer.init != nil && splats_scene_drawer.init()
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, state.texture)
    if state.drawer_ready { splats_scene_drawer.unload() }
    free(state)
    state = nil
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = ctx.delta_time
    if kit.KeyPressed(&ctx.input, .P) { state.splats_on = !state.splats_on }
    if kit.KeyPressed(&ctx.input, .S) { state.soft = !state.soft }
    if kit.KeyPressed(&ctx.input, .C) { state.casting = !state.casting }
    if kit.KeyPressed(&ctx.input, .H) { state.half = !state.half }
    if kit.KeyPressed(&ctx.input, .L) { state.lamp = !state.lamp }
    if kit.KeyDown(&ctx.input, .LEFT) { state.azimuth -= dt }
    if kit.KeyDown(&ctx.input, .RIGHT) { state.azimuth += dt }
}

// A box turned by `yaw` around the vertical, `size` its edges
yaw_box :: proc(center, size: Vec3, yaw: f32, color, material: [4]f32) -> rscene.Instance {
    c: f32 = math.cos(yaw)
    s: f32 = math.sin(yaw)
    axes: [3]Vec3 = {Vec3{c, 0, -s} * size.x, Vec3{0, 1, 0} * size.y, Vec3{s, 0, c} * size.z}
    return rscene.InstanceBox(axes, center, color, material)
}

IDENTITY :: [3]Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

// The shapes, placed against the garden of scene.odin: its ground discs lie at y 0 (the ground box ends 0.15 below them: closer, the soft fade eats
// the discs, which lie flat over it), the knot circles
// the vertical axis at 0.9 to 2.1 from it between heights 0.8 and 2.4, the grass stands 3.6 to 5.6 out
build_scene :: proc(eye: Vec3) {
    scene: ^rscene.Scene = &state.scene
    rscene.SceneClear(scene)
    ground_axes: [3]Vec3 = {{40, 0, 0}, {0, 0.5, 0}, {0, 0, 40}}
    rscene.SceneAppend(scene, .CUBE, rscene.InstanceBox(ground_axes, {0, -0.4, 0}, rscene.ColorLinear({0.36, 0.38, 0.42, 1}), rscene.InstanceMaterial(0, 0.9, rscene.GRID_CELL)))
    rscene.SceneAppend(scene, .CUBE, yaw_box({1.9, 0.55, 0.5}, {0.9, 1.1, 0.9}, 0.4, rscene.ColorLinear({0.55, 0.38, 0.24, 1}), rscene.InstanceMaterial(0, 0.8)))
    rscene.SceneAppend(scene, .CUBE, yaw_box({-1.0, 1.1, -3.0}, {2.2, 2.2, 0.4}, 0.35, rscene.ColorLinear({0.35, 0.5, 0.8, 1}), rscene.InstanceMaterial(0, 0.55)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {0, 1.6, 0}, 0.75, rscene.ColorLinear({0.85, 0.25, 0.2, 1}), rscene.InstanceMaterial(0, 0.5)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {3.2, 0.45, -3.0}, 0.45, rscene.ColorLinear({1.0, 0.78, 0.34, 1}), rscene.InstanceMaterial(1, 0.3)))
    rscene.SceneFinish(scene, eye)
}

draw :: proc(ctx: ^kit.Context) {
    eye: Vec3 = TARGET + Vec3{math.cos(f32(ELEVATION)) * math.cos(state.azimuth), math.sin(f32(ELEVATION)), math.cos(f32(ELEVATION)) * math.sin(state.azimuth)} * DISTANCE
    forward: Vec3 = linalg.normalize(CAMERA_AIM - eye)
    right: Vec3 = linalg.normalize(linalg.cross(forward, Vec3{0, 1, 0}))
    up: Vec3 = linalg.cross(right, forward)
    build_scene(eye)
    view: rscene.View = {eye = eye, right = right, up = up, back = -forward, fov = FOV_DEGREES * math.RAD_PER_DEG, near = NEAR, far = FAR}
    state.frame = rscene.FrameMake(view, state.settings, &state.sky)
    if state.lamp { _ = rscene.FrameLightAdd(&state.frame, LAMP) }
    // the splats' own camera is the scene's: the same eye, target and vertical field at the picture's size
    splat_view: splats.View = splats.ViewMake(eye, CAMERA_AIM, {0, 1, 0}, VIEW_W, VIEW_H, FOV_DEGREES, NEAR)
    state.visible = splats.SplatsProject(cloud[:state.count], splat_view, projected[:])
    splats.SplatsSort(projected[:state.visible], order[:], keys[:], &counts)
    if state.drawer_ready {
        inputs: SplatsSceneInputs = {
            scene = &state.scene, frame = state.frame, sky = &state.sky, shadow = .CASCADED, ao_auto = &state.ao_auto,
            all = cloud[:state.count], projected = projected[:state.visible], view = splat_view,
            softness = SOFTNESS if state.soft else 0, casts = state.casting, half = state.half, cull = state.cull,
        }
        if state.splats_on { inputs.order = order[:state.visible] }
        timed: bool = state.measuring && rscene.CastMeasureBegin(&state.measure, &state.half if MEASURE_HALF else &state.cull if MEASURE_CULL else &state.casting)
        inputs.casts = state.casting
        if timed {
            splats_scene_drawer.wait()
            state.measure.start = time.tick_now()
        }
        native, flipped := splats_scene_drawer.render(inputs, VIEW_W, VIEW_H, BACKGROUND)
        // the lamp's views are kept while nothing moves, so only the frame that made them calls the stage
        state.lamp_views = max(state.lamp_views, splats_scene_seen.light_casts)
        if timed {
            splats_scene_drawer.wait()
            rscene.CastMeasureEnd(&state.measure)
        }
        kit.TextureUnload(ctx, state.texture)
        state.texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, state.texture, {0, 0, VIEW_W, VIEW_H})
    } else {
        kit.DrawRect(ctx, {0, 0, VIEW_W, VIEW_H}, {BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255})
    }
    name: string = splats_scene_drawer.name if state.drawer_ready else "no GPU scene drawer"
    kit.DrawText(ctx, fmt.tprintf("Splats in rendering's scene drawer (%s): %d of %d splats in view", name, state.visible, state.count), {16, 12}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("P splats: %s   S soft edges: %s   C their shadow: %s   LEFT / RIGHT turn", on_off(state.splats_on), on_off(state.soft), on_off(state.casting)), {16, 40}, 18, kit.WHITE)
}

on_off :: proc(on: bool) -> string { return "on" if on else "off" }

// Reads the picture of the last render into `pixels[slot]`; nothing to read without a drawer
read_into :: proc(slot: int) -> bool {
    if !state.drawer_ready { return true }
    return splats_scene_drawer.read(pixels[slot][:])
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return splats_scene_drawer.init == nil || state.drawer_ready }, "the scene drawer and the splat drawer started (their shaders compiled)"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.visible > state.count / 2 }, "most of the garden is in view"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: SplatsSceneSeen = splats_scene_seen
        return !state.drawer_ready || (seen.transparent && seen.linear && seen.depth && seen.drawn == state.visible)
    }, "the hook drew the splats in the transparent stage, into the float target, with the scene's depth"),
    kit.Capture("splats_scene"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return read_into(0) }, "read the picture with the splats"),
    kit.Tap(.P),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(1) { return false }
        if state.drawer_ready { state.differ_hook = differing(0, 1) }
        return !state.drawer_ready || state.differ_hook > 20000
    }, "the splats drawn through the hook change the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || splats_scene_seen.drawn == 0 }, "P leaves them out"),
    kit.Tap(.P),
    kit.Tap(.S),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(2) { return false }
        if state.drawer_ready {
            state.differ_soft = differing(0, 2)
            fmt.printfln("[DEMO TEST] splats drawn through the hook change %d pixels, the soft fade %d", state.differ_hook, state.differ_soft)
        }
        // the ground discs on the ground box, the knot at the crate and the ball; a little, the rest of the picture is the same
        return !state.drawer_ready || (state.differ_soft > 100 && state.differ_soft < state.differ_hook)
    }, "the soft fade by the scene drawer's linear depth differs from the cut where the splats meet the shapes"),
    kit.Tap(.S),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(3) { return false }
        if state.drawer_ready && splats_scene_drawer.casts {
            state.differ_cast = differing(0, 3)
            fmt.printfln("[DEMO TEST] the splats' shadow changes %d pixels", state.differ_cast)
            return state.differ_cast > 50 && splats_scene_seen.shadow_casts == 0
        }
        return true
    }, "C takes the splats' shadow away (and the stage drew nothing)"),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if state.drawer_ready && splats_scene_drawer.casts { fmt.printfln("[DEMO TEST] %d of %d splats cast, %d are in view", splats_scene_seen.cast_splats, state.count, state.visible) }
        return !state.drawer_ready || !splats_scene_drawer.casts || (splats_scene_seen.shadow_casts >= 3 && splats_scene_seen.cast_splats > state.visible && splats_scene_seen.cast_splats <= state.count)
    }, "with C the hook cast the whole cloud into the cascades, the ones out of the camera's view whose shadow falls into it too"),
    kit.Tap(.L),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        return read_into(3)
    }, "L: a shadowed lamp, the splats cast into its views"),
    kit.Tap(.C),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if state.drawer_ready && splats_scene_drawer.casts {
            state.differ_lamp = differing(3, 4)
            fmt.printfln("[DEMO TEST] the splats' shadow under the lamp changes %d pixels, %d view calls", state.differ_lamp, state.lamp_views)
            return state.differ_lamp > 30 && state.lamp_views >= 6 && splats_scene_seen.light_casts == 0
        }
        return true
    }, "C takes the splats' shadow under the lamp away"),
    kit.Tap(.C),
    kit.Tap(.L),
    kit.Wait(2),
    kit.Tap(.H),
    kit.Wait(2),
    kit.Capture("splats_scene_half"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if !state.drawer_ready || !splats_scene_drawer.halves { return true }
        state.differ_half = differing(0, 4)
        fmt.printfln("[DEMO TEST] the splats at half size change %d pixels against full size (the splats change %d)", state.differ_half, state.differ_hook)
        // a quarter of the fill, so it is not the same picture, but it is the same look: far fewer pixels than the splats themselves change
        return splats_scene_seen.half && state.differ_half < state.differ_hook / 20
    }, "H: the splats at half size stay close to the full size picture"),
    kit.Tap(.H),
    kit.Hold(.RIGHT, 20),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: SplatsSceneSeen = splats_scene_seen
        return state.soft && state.splats_on && (!state.drawer_ready || seen.drawn == state.visible)
    }, "the splats follow the turned camera"),
}

// The cost of the splats' shadow casting (rendering/scene measure_cast.odin): the cases take turns
measure_script: []kit.Step = {
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || splats_scene_drawer.wait != nil }, "the scene drawer started and can wait for the GPU"),
    kit.Wait(rscene.CAST_WARM),
    kit.Check(proc(ctx: ^kit.Context) -> bool { state.measuring = true; return true }, "the measure starts"),
    kit.Wait(rscene.CAST_FRAMES + 2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        state.measuring = false
        if !state.drawer_ready { return true }
        if MEASURE_CULL {
            rscene.CastMeasureReport(&state.measure, "splats scene, cast set in a narrow view", splats_scene_drawer.name, {VIEW_W, VIEW_H}, "whole cloud", "in reach of the view")
        } else if MEASURE_HALF {
            rscene.CastMeasureReport(&state.measure, "splats scene, splats half size", splats_scene_drawer.name, {VIEW_W, VIEW_H}, "full size", "half size")
        } else {
            rscene.CastMeasureReport(&state.measure, "splats scene, splat casting", splats_scene_drawer.name, {VIEW_W, VIEW_H})
        }
        return rscene.CastMeasureDone(&state.measure)
    }, "both cases were timed and the medians are printed"),
}

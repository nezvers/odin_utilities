#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:math/linalg"
import im ".."
import fl "../../foliage"
import kit "../../../demo_kit"
import rlight "../../../rendering/lighting"
import rscene "../../../rendering/scene"

// A grove among lit shapes: rendering's scene drawer draws a ground, a crate, a ball and a wall with the sun, the sky light, shadows and
// ambient occlusion into its float target, and calls this demo's plants in its opaque stage (scene_drawer.odin): the near trees as their
// mesh, the far ones as baked cards, both with the dither in the band between, depth tested and written among the shapes and lit by the
// frame's sun and sky. The forest demo draws the same plant in a target of its own with a fixed light.
@(private = "package")
demo_scene: kit.Demo = {
    name = "scene",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
}

BACKGROUND :: [4]u8{12, 14, 22, 255}
VIEW_W :: 1280
VIEW_H :: 720
NEAR :: 0.1
FAR :: 300.0
FOV_DEGREES :: 55.0
TARGET :: Vec3{0, 1.6, 0}
DISTANCE :: 9.0
ELEVATION :: 0.2
TEXELS :: 32
SAMPLES :: 3
VIEWS :: 25
GRID :: 6                  // plants from -GRID to GRID cells along both axes
SPACING :: 6.0
CLEAR :: 12.0              // no plant nearer than this to the middle: the shapes and the camera stand there
TREE_HALF :: 3.0           // metres: half the height of a plant at scale 1 of the demo
HAND_OVER :: 26.0          // metres where a plant's mesh is gone and its card whole
PLANTS_MAX :: (2 * GRID + 1) * (2 * GRID + 1)

Vec3 :: rscene.Vec3

// The scene's storage: fixed, as the drawers' buffers
shape_storage: [3][SCENE_SHAPES]rscene.Instance
triangle_storage: [1]rscene.Instance
highlight_storage: [rscene.Kind][1]rscene.Instance
sort_pairs: [2][SCENE_SHAPES][2]u32
sort_scratch: [SCENE_SHAPES]rscene.Instance
sort_keys: [SCENE_SHAPES]f32
sky_pixels: [rscene.SKY_WIDTH * rscene.SKY_HEIGHT][4]f32

samples: [TEXELS * SAMPLES * TEXELS * SAMPLES]im.BakeSample
valid: [VIEWS * TEXELS * TEXELS]u8
color_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
surface_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
plants: [PLANTS_MAX]fl.Instance
instances: [PLANTS_MAX]im.CardInstance
meshes: [PLANTS_MAX]im.MeshInstance
quads: [PLANTS_MAX]im.CardQuad
starts: [VIEWS + 1]int
pixels: [5][VIEW_W * VIEW_H * 4]u8      // the picture with the plants, without them, without their sun, without their shadows, and not taking shadows

State :: struct {
    scene:         rscene.Scene,
    sky:           rscene.Sky,
    settings:      rscene.Settings,
    ao_auto:       rlight.GtaoAuto,
    frame:         rscene.Frame,
    params:        im.BakeParams,
    card:          im.Card,
    plant_count:   int,
    card_count:    int,
    mesh_count:    int,
    azimuth:       f32,
    plants_on:     bool,   // P: the hook draws the plants
    sunlit:        bool,   // L: the sun's part of their light, else the sky alone
    casts:         bool,   // K: the plants cast shadows and take part in the occlusion's depth
    takes:         bool,   // T: the plants take the sun's shadow
    drawer_ready:  bool,
    texture:       kit.Texture,
    differ_hook:   int,    // pixels that the plants change
    differ_sun:    int,    // pixels that the sun on the plants changes
    differ_shadow: int,    // pixels that the plants' shadows change
    lamp:          bool,   // M: a shadowed lamp in the clearing
    differ_lamp:   int,    // pixels that the plants' shadow under the lamp changes
    lamp_views:    int,    // most views of the lamp the plants were drawn into in one frame
}

state: ^State

// A hash of the grid cell, for the jitter, turn and size of its plant
cellHash :: proc(x, z: int) -> u32 {
    h: u32 = u32(x + 1000) * 73856093 ~ u32(z + 1000) * 19349663
    h ~= h >> 13
    h *= 0x5bd1e995
    return h ~ (h >> 15)
}

unit :: proc(h: u32, shift: u32) -> f32 { return f32((h >> shift) & 255) / 255 }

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
    count: int = treeBuild()
    state.params = {grid = im.GridMake(VIEWS), texels = TEXELS, samples = SAMPLES}
    baked: bool
    state.card, baked = treeBake(state.params, count, {samples[:], valid[:]}, color_atlas[:], surface_atlas[:])
    // the plants: one a grid cell, jittered, turned and sized by the cell's hash, none where the shapes stand
    scale: f32 = TREE_HALF / max(state.card.radius, 1e-3)
    for z in -GRID ..= GRID {
        for x in -GRID ..= GRID {
            h: u32 = cellHash(x, z)
            position: Vec3 = {(f32(x) + unit(h, 0) - 0.5) * SPACING, 0, (f32(z) + unit(h, 8) - 0.5) * SPACING}
            if position.x * position.x + position.z * position.z < CLEAR * CLEAR { continue }
            plants[state.plant_count] = {position = position, up = {0, 1, 0}, yaw = unit(h, 16) * 2 * math.PI, scale = scale * (0.8 + 0.4 * unit(h, 24))}
            state.plant_count += 1
        }
    }
    state.azimuth = 0.7
    state.plants_on, state.sunlit, state.casts, state.takes = true, true, true, true
    state.drawer_ready = baked && impostor_scene_drawer.init != nil && impostor_scene_drawer.init(state.params, color_atlas[:], surface_atlas[:], tree_triangles[:count], tree_colors[:count], tree_bake[:count] if tree_textured else nil, tree_materials[:tree_material_count])
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, state.texture)
    if state.drawer_ready { impostor_scene_drawer.unload() }
    free(state)
    state = nil
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = ctx.delta_time
    if kit.KeyPressed(&ctx.input, .P) { state.plants_on = !state.plants_on }
    if kit.KeyPressed(&ctx.input, .L) { state.sunlit = !state.sunlit }
    if kit.KeyPressed(&ctx.input, .K) { state.casts = !state.casts }
    if kit.KeyPressed(&ctx.input, .T) { state.takes = !state.takes }
    if kit.KeyPressed(&ctx.input, .M) { state.lamp = !state.lamp }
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

LAMP :: rscene.Light{position = {9.0, 5.0, 0.0}, range = 30, color = {260, 230, 170}, shadow = true}

IDENTITY :: [3]Vec3{{1, 0, 0}, {0, 1, 0}, {0, 0, 1}}

// The shapes in the clearing in the middle of the grove; the ground's top is the plants' ground, y 0
build_scene :: proc(eye: Vec3) {
    scene: ^rscene.Scene = &state.scene
    rscene.SceneClear(scene)
    ground_axes: [3]Vec3 = {{200, 0, 0}, {0, 0.5, 0}, {0, 0, 200}}
    rscene.SceneAppend(scene, .CUBE, rscene.InstanceBox(ground_axes, {0, -0.25, 0}, rscene.ColorLinear({0.36, 0.42, 0.3, 1}), rscene.InstanceMaterial(0, 0.9, rscene.GRID_CELL)))
    rscene.SceneAppend(scene, .CUBE, yaw_box({1.6, 0.6, 1.4}, {1.2, 1.2, 1.2}, 0.4, rscene.ColorLinear({0.55, 0.38, 0.24, 1}), rscene.InstanceMaterial(0, 0.8)))
    rscene.SceneAppend(scene, .CUBE, yaw_box({-1.5, 1.2, -1.8}, {3.0, 2.4, 0.5}, 0.35, rscene.ColorLinear({0.35, 0.5, 0.8, 1}), rscene.InstanceMaterial(0, 0.55)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {-0.6, 0.8, 2.6}, 0.8, rscene.ColorLinear({0.85, 0.25, 0.2, 1}), rscene.InstanceMaterial(0, 0.5)))
    rscene.SceneAppend(scene, .SPHERE, rscene.InstanceSphere(IDENTITY, {3.4, 0.5, -1.2}, 0.5, rscene.ColorLinear({1.0, 0.78, 0.34, 1}), rscene.InstanceMaterial(1, 0.3)))
    rscene.SceneFinish(scene, eye)
}

// Each plant as a mesh, a card or both (the band of the dither), by its distance to the card's centre and its own switch distance, as the
// forest demo splits them; the cards grouped by the view they read
select_plants :: proc(eye: Vec3) {
    state.card_count, state.mesh_count = 0, 0
    card: im.Card = state.card
    reach: f32 = math.sqrt(card.reach * card.reach + card.radius * card.radius)
    for plant, i in plants[:state.plant_count] {
        key: u32 = cellHash(i, 7)
        limit: f32 = im.HandOverSwitch(HAND_OVER, key)
        centre: Vec3 = plant.position + {0, card.offset.y * plant.scale, 0}
        distance: f32 = linalg.length(centre - eye)
        mesh_visible, card_visible := im.HandOverFade(distance, limit, reach * plant.scale)
        if mesh_visible > 0 {
            meshes[state.mesh_count] = {centre = card.offset.y * plant.scale, limit = limit, phase = f32(key & 15)}
            fl.InstanceTransform(plant, (^[fl.FLOATS_PER_TRANSFORM]f32)(&meshes[state.mesh_count].rows))
            state.mesh_count += 1
        }
        if card_visible > 0 {
            instances[state.card_count] = {position = plant.position, scale = plant.scale, turn = im.TurnOfFoliageYaw(plant.yaw), key = key}
            state.card_count += 1
        }
    }
    im.CardsBucket(card, state.params.grid, instances[:state.card_count], eye, quads[:], starts[:], HAND_OVER)
}

draw :: proc(ctx: ^kit.Context) {
    eye: Vec3 = TARGET + Vec3{math.cos(f32(ELEVATION)) * math.cos(state.azimuth), math.sin(f32(ELEVATION)), math.cos(f32(ELEVATION)) * math.sin(state.azimuth)} * DISTANCE
    forward: Vec3 = linalg.normalize(TARGET - eye)
    right: Vec3 = linalg.normalize(linalg.cross(forward, Vec3{0, 1, 0}))
    up: Vec3 = linalg.cross(right, forward)
    build_scene(eye)
    view: rscene.View = {eye = eye, right = right, up = up, back = -forward, fov = FOV_DEGREES * math.RAD_PER_DEG, near = NEAR, far = FAR}
    state.frame = rscene.FrameMake(view, state.settings, &state.sky)
    if state.lamp { _ = rscene.FrameLightAdd(&state.frame, LAMP) }
    select_plants(eye)
    if state.drawer_ready {
        inputs: ImpostorSceneInputs = {
            scene = &state.scene, frame = state.frame, sky = &state.sky, shadow = .CASCADED, ao_auto = &state.ao_auto,
            starts = starts[:], eye = eye, sunlit = state.sunlit, casts = state.casts, takes = state.takes,
        }
        if state.plants_on {
            inputs.quads = quads[:state.card_count]
            inputs.meshes = meshes[:state.mesh_count]
        }
        native, flipped := impostor_scene_drawer.render(inputs, VIEW_W, VIEW_H, BACKGROUND)
        // the lamp's views are kept while nothing moves, so only the frame that made them calls the stage
        state.lamp_views = max(state.lamp_views, impostor_scene_seen.light_casts)
        kit.TextureUnload(ctx, state.texture)
        state.texture = kit.TextureWrap(ctx, native, flipped)
        kit.DrawTexture(ctx, state.texture, {0, 0, VIEW_W, VIEW_H})
    } else {
        kit.DrawRect(ctx, {0, 0, VIEW_W, VIEW_H}, {BACKGROUND.r, BACKGROUND.g, BACKGROUND.b, 255})
    }
    name: string = impostor_scene_drawer.name if state.drawer_ready else "no GPU scene drawer"
    kit.DrawText(ctx, fmt.tprintf("Plants in rendering's scene drawer (%s): %d meshes, %d cards of %d plants", name, state.mesh_count, state.card_count, state.plant_count), {16, 12}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("P plants: %s   L sun on the plants: %s   K their shadows: %s   T shadows on them: %s   LEFT / RIGHT turn", on_off(state.plants_on), on_off(state.sunlit), on_off(state.casts), on_off(state.takes)), {16, 40}, 18, kit.WHITE)
}

on_off :: proc(on: bool) -> string { return "on" if on else "off" }

// Reads the picture of the last render into `pixels[slot]`; nothing to read without a drawer
read_into :: proc(slot: int) -> bool {
    if !state.drawer_ready { return true }
    return impostor_scene_drawer.read(pixels[slot][:])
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
    kit.Check(proc(ctx: ^kit.Context) -> bool { return impostor_scene_drawer.init == nil || state.drawer_ready }, "the scene drawer and the card and mesh drawers started (their shaders compiled)"),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return state.mesh_count > 0 && state.card_count > state.mesh_count }, "near plants are meshes, the far ones cards"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: ImpostorSceneSeen = impostor_scene_seen
        return !state.drawer_ready || (seen.opaque && seen.linear && seen.cards == state.card_count && seen.meshes == state.mesh_count)
    }, "the hook drew the cards and the meshes in the opaque stage, into the float target"),
    kit.Capture("impostor_scene"),
    kit.Wait(1),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return read_into(0) }, "read the picture with the plants"),
    kit.Tap(.P),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(1) { return false }
        if state.drawer_ready { state.differ_hook = differing(0, 1) }
        return !state.drawer_ready || state.differ_hook > 20000
    }, "the plants drawn through the hook change the picture"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !state.drawer_ready || impostor_scene_seen.cards + impostor_scene_seen.meshes == 0 }, "P leaves them out"),
    kit.Tap(.P),
    kit.Tap(.L),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(2) { return false }
        if state.drawer_ready {
            state.differ_sun = differing(0, 2)
            fmt.printfln("[DEMO TEST] plants drawn through the hook change %d pixels, the sun on them %d", state.differ_hook, state.differ_sun)
        }
        // the sunny sides of the plants only: fewer than the plants themselves
        return !state.drawer_ready || (state.differ_sun > 1000 && state.differ_sun < state.differ_hook)
    }, "the frame's sun lights the plants"),
    kit.Tap(.L),
    kit.Tap(.K),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(3) { return false }
        if state.drawer_ready {
            state.differ_shadow = differing(0, 3)
            fmt.printfln("[DEMO TEST] the plants' shadows change %d pixels", state.differ_shadow)
        }
        return !state.drawer_ready || (state.differ_shadow > 2000 && impostor_scene_seen.shadow_casts == 0)
    }, "without K the ground has no shadows of the plants (and the stage drew nothing)"),
    kit.Tap(.K),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: ImpostorSceneSeen = impostor_scene_seen
        return !state.drawer_ready || (seen.shadow_casts >= 3 && seen.depth_casts >= 1)
    }, "with K the hook cast into the cascades and the depth prepass"),
    kit.Tap(.T),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if state.drawer_ready && impostor_scene_drawer.receives {
            fmt.printfln("[DEMO TEST] the shadows on the plants change %d pixels", differing(0, 4))
            return differing(0, 4) > 500
        }
        return true
    }, "the plants take the sun's shadow (T off lights them as in the open)"),
    kit.Tap(.T),
    kit.Wait(2),
    kit.Tap(.M),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return read_into(3) }, "M: a shadowed lamp, the plants cast into its views"),
    kit.Tap(.K),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        if !read_into(4) { return false }
        if state.drawer_ready && impostor_scene_drawer.render != nil {
            state.differ_lamp = differing(3, 4)
            fmt.printfln("[DEMO TEST] the plants' shadow under the lamp changes %d pixels, %d view calls", state.differ_lamp, state.lamp_views)
            return state.differ_lamp > 200 && state.lamp_views >= 6 && impostor_scene_seen.light_casts == 0
        }
        return true
    }, "K takes the plants' shadow under the lamp away"),
    kit.Tap(.K),
    kit.Tap(.M),
    kit.Wait(2),
    kit.Hold(.RIGHT, 20),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        seen: ImpostorSceneSeen = impostor_scene_seen
        return state.sunlit && state.plants_on && (!state.drawer_ready || (seen.cards == state.card_count && seen.meshes == state.mesh_count))
    }, "the plants follow the turned camera"),
}

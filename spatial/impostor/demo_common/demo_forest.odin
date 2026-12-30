#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:time"
import im ".."
import fl "../../foliage"
import geo "../../geometry3d"
import kit "../../../demo_kit"

@(private = "package")
demo_forest: kit.Demo = {
    name = "forest",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// A forest that `foliage` places from a hash per cell (about 1 600 trees), all the same plant. Each frame `fl.Select` picks the cells in view (frustum and range), the cache makes their
// plants, and each plant is split by its own switch distance: near ones are drawn as the real mesh, far ones as a baked card, and in the band between both are drawn with a dither (the
// mesh fades out as the card fades in). W/S move, A/D turn, Q/E change the height, R/F tilt, H: cards only. The numbers say what the selection and the grouping cost on the CPU.
VIEW_W :: 640
VIEW_H :: 360
SHOWN :: kit.Rect{64, 56, 1152, 648}
FAR :: 1200.0                 // cells beyond this are not drawn at all
CACHE_SLOTS :: 16384
PER_CELL :: 14
TEXELS :: 32
HAND_OVER :: 120.0            // metres where a tree's mesh is gone and its card whole
SAMPLES :: 3
VIEWS :: 25

samples: [TEXELS * SAMPLES * TEXELS * SAMPLES]im.BakeSample
valid: [VIEWS * TEXELS * TEXELS]u8
color_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
surface_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
params: im.BakeParams
card: im.Card
baked: bool
drawer_ready: bool

layer: fl.Layer
ground: fl.Ground
cache: fl.Cache
cache_slots: [CACHE_SLOTS]fl.CacheSlot
cached: [CACHE_SLOTS * PER_CELL]fl.Instance
cells: [24000]fl.CellRef           // SelectCapacity of FAR 1200 over 16 m cells is 153 * 153
instances: [CARDS_MAX]im.CardInstance
meshes: [MESHES_MAX]im.MeshInstance
card_count: int
mesh_count: int
cell_count: int
quads: [CARDS_MAX]im.CardQuad
starts: [VIEWS + 1]int
pixels: [VIEW_W * VIEW_H * 4]u8
view_texture: kit.Texture = kit.TEXTURE_NONE

Mode :: enum {
    Hand_Over,    // meshes near, cards far, a dither between
    Cards,        // every tree a card
    Meshes,       // every tree its mesh: what the cards save is the difference
}
mode: Mode             // H cycles
MODE_NAMES: [Mode]string = {.Hand_Over = "hand over", .Cards = "cards only", .Meshes = "meshes only"}
// the time of the drawer's call (the render and the read back, which waits for the GPU), per mode, after a few frames of settling
Timing :: struct {
    microseconds: f64,
    frames:       int,
    settle:       int,
}
timings: [Mode]Timing
draw_us: f32
hand_over: bool        // mode == .Hand_Over
eye: [3]f32
heading: f32
pitch: f32
select_us: f32
bucket_us: f32
drawn_pixels: int
tree_triangle_count: int
background: [4]u8 = {170, 195, 215, 255}

flatHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) { return 0, true }
flatNormal :: proc(user: rawptr, x, z: f32) -> [3]f32 { return {0, 1, 0} }

init :: proc(ctx: ^kit.Context) {
    ctx.background = {30, 34, 40, 255}
    count: int = treeBuild()
    tree_triangle_count = count
    params = {grid = im.GridMake(VIEWS), texels = TEXELS, samples = SAMPLES}
    card, baked = treeBake(params, count, {samples[:], valid[:]}, color_atlas[:], surface_atlas[:])
    drawer_ready = baked && cards_drawer.init != nil && cards_drawer.init(params, color_atlas[:], surface_atlas[:], tree_triangles[:count], tree_colors[:count], tree_bake[:count] if tree_textured else nil, tree_materials[:tree_material_count])
    layer = {seed = 21, cell = 16, per_cell = PER_CELL, min_distance = 9, scale_min = 1.4, scale_max = 2.4, slope_max = 0.5, height_min = -1, height_max = 1, variants = 1, height_pad = 16}
    // one range: the density stays the same at every distance, the near / far choice is made per plant below
    fl.LayerLods(&layer, {FAR})
    ground = {height = flatHeight, normal = flatNormal, world_low = 0, world_high = 0}
    fl.CacheInit(&cache, cache_slots[:], cached[:], PER_CELL)
    eye = {0, 40, -200}
    heading = math.PI * 0.5
    pitch = -0.3
}

finit :: proc(ctx: ^kit.Context) {
    kit.TextureUnload(ctx, view_texture)
    view_texture = kit.TEXTURE_NONE
    if drawer_ready { cards_drawer.unload() }
    drawer_ready = false
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = 1.0 / 60.0
    if kit.KeyDown(&ctx.input, .A) { heading -= 1.2 * dt }
    if kit.KeyDown(&ctx.input, .D) { heading += 1.2 * dt }
    if kit.KeyDown(&ctx.input, .R) { pitch = min(pitch + dt, 1) }
    if kit.KeyDown(&ctx.input, .F) { pitch = max(pitch - dt, -1) }
    move: f32 = 0
    if kit.KeyDown(&ctx.input, .W) { move += 60 * dt }
    if kit.KeyDown(&ctx.input, .S) { move -= 60 * dt }
    eye.x += math.cos(heading) * move
    eye.z += math.sin(heading) * move
    if kit.KeyPressed(&ctx.input, .H) {
        mode = Mode((int(mode) + 1) % len(Mode))
        timings[mode] = {}
    }
    hand_over = mode == .Hand_Over
    if kit.KeyDown(&ctx.input, .Q) { eye.y = min(eye.y + 20 * dt, 200) }
    if kit.KeyDown(&ctx.input, .E) { eye.y = max(eye.y - 20 * dt, 2) }
}

// The cells in view (`fl.Select`), their plants from the cache, and each plant as a mesh, a card or both (the band of the dither): the distances are measured to the card's centre, as the
// shaders do, and the switch distance is the plant's own (`HandOverSwitch` of a stable key from its cell and its place in the cell).
selectTrees :: proc(view: CardsView, forward: [3]f32) {
    frustum: geo.Frustum = geo.FrustumFromCamera(view.eye, forward, {0, 1, 0}, math.to_radians(view.fov_degrees), f32(VIEW_W) / f32(VIEW_H), view.near, view.far)
    cell_count = fl.Select(&layer, ground, {eye = view.eye, frustum = frustum, use_frustum = true}, 0, cells[:])
    card_count, mesh_count = 0, 0
    reach: f32 = math.sqrt(card.reach * card.reach + card.radius * card.radius)
    for cell in cells[:cell_count] {
        plants: []fl.Instance = fl.CacheGet(&cache, &layer, ground, nil, cell.cx, cell.cz, 0)
        for plant, i in plants {
            key: u32 = u32(cell.cx) * 73856093 ~ u32(cell.cz) * 19349663 ~ u32(i) * 83492791
            limit: f32 = im.HandOverSwitch(HAND_OVER, key)
            centre: [3]f32 = plant.position + {0, card.offset.y * plant.scale, 0}
            offset: [3]f32 = centre - view.eye
            distance: f32 = math.sqrt(offset.x * offset.x + offset.y * offset.y + offset.z * offset.z)
            mesh_visible, card_visible: f32 = 1, 1
            switch mode {
            case .Hand_Over: mesh_visible, card_visible = im.HandOverFade(distance, limit, reach * plant.scale)
            case .Cards: mesh_visible = 0
            case .Meshes: card_visible = 0
            }
            if mesh_visible > 0 && mesh_count < MESHES_MAX {
                // limit 0: no fade (a mesh of the meshes only mode is never replaced by a card)
                meshes[mesh_count] = {centre = card.offset.y * plant.scale, limit = limit if hand_over else 0, phase = f32(key & 15)}
                fl.InstanceTransform(plant, (^[fl.FLOATS_PER_TRANSFORM]f32)(&meshes[mesh_count].rows))
                mesh_count += 1
            }
            if card_visible > 0 && card_count < CARDS_MAX {
                instances[card_count] = {position = plant.position, scale = plant.scale, turn = im.TurnOfFoliageYaw(plant.yaw), key = key}
                card_count += 1
            }
        }
    }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "forest: W/S move, A/D turn, Q/E height, R/F tilt, H mode (hand over, cards, meshes)", {20, 10}, 20, kit.WHITE)
    forward: [3]f32 = {math.cos(heading) * math.cos(pitch), math.sin(pitch), math.sin(heading) * math.cos(pitch)}
    view: CardsView = {eye = eye, target = eye + forward, fov_degrees = 60, near = 0.5, far = 1500}
    started: time.Tick = time.tick_now()
    selectTrees(view, forward)
    select_us = f32(time.duration_microseconds(time.tick_since(started)))
    started = time.tick_now()
    im.CardsBucket(card, params.grid, instances[:card_count], eye, quads[:], starts[:], HAND_OVER if hand_over else 0)
    bucket_us = f32(time.duration_microseconds(time.tick_since(started)))
    if drawer_ready {
        started = time.tick_now()
        cards_drawer.pixels(view, quads[:card_count], starts[:], meshes[:mesh_count], VIEW_W, VIEW_H, background, pixels[:])
        draw_us = f32(time.duration_microseconds(time.tick_since(started)))
        timing: ^Timing = &timings[mode]
        if timing.settle < 8 { timing.settle += 1 } else {
            timing.microseconds += f64(draw_us)
            timing.frames += 1
        }
        drawn_pixels = 0
        for i in 0 ..< VIEW_W * VIEW_H {
            if pixels[i * 4] != background[0] || pixels[i * 4 + 1] != background[1] || pixels[i * 4 + 2] != background[2] { drawn_pixels += 1 }
        }
        kit.TextureUnload(ctx, view_texture)
        view_texture = kit.TextureFromPixels(ctx, VIEW_W, VIEW_H, pixels[:])
        kit.DrawTexture(ctx, view_texture, SHOWN)
        kit.DrawRectOutline(ctx, SHOWN, 1, kit.GRAY)
    } else {
        kit.DrawText(ctx, "no card renderer in this build (the raylib and Karl2D demos have one)", {80, 300}, 22, kit.LIGHT_GRAY)
    }
    kit.DrawText(ctx, fmt.tprintf("%s: %d meshes, %d cards, drawn in %.1f ms   select %.0f us, grouping %.0f us   %s", MODE_NAMES[mode], mesh_count, card_count, draw_us / 1000, select_us, bucket_us, cards_drawer.name if drawer_ready else "no renderer"), {64, 20 + 704}, 18, kit.WHITE)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return starts[VIEWS] == card_count || ctx.frame < 2 }, "every card is in the run of one view"),
}

// The three draw time measurements: frames to warm the GPU up and to time each mode. DEMO_SHORT (a display that draws a frame in a third of a second) times
// fewer; the table only needs frames > 0 per mode.
MEASURE_WARM :: 10 when kit.DEMO_SHORT else 60
MEASURE_FRAMES :: 20 when kit.DEMO_SHORT else 120

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return baked && cell_count > 100 && mesh_count > 20 && card_count > 100 }, "the tree is baked, cells are selected, near trees are meshes and far ones cards"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || drawn_pixels > 3000 }, "the forest shows trees"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return hand_over && quads[0].limit > 0 }, "the quads carry their switch distance"),
    kit.Capture("forest_start"),
    kit.Hold(.W, 60),
    kit.Hold(.D, 40),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return eye.z > -200 && heading > math.PI * 0.5 }, "moving and turning work"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || drawn_pixels > 3000 }, "the forest still shows trees"),
    kit.Capture("forest_end"),
    kit.Wait(1),
    kit.Tap(.H),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mode == .Cards && mesh_count == 0 && card_count > 100 }, "H draws every tree as a card"),
    kit.Capture("forest_cards"),
    // the three modes at the same camera: what the cards save is the difference
    // a first pass lets the GPU clock up, the numbers are those of the second
    kit.Check(proc(ctx: ^kit.Context) -> bool { mode = .Meshes; return true }, "warm up the GPU"),
    kit.Wait(MEASURE_WARM),
    kit.Check(proc(ctx: ^kit.Context) -> bool { timings = {}; mode = .Hand_Over; return true }, "measure the hand over mode"),
    kit.Wait(MEASURE_FRAMES),
    kit.Check(proc(ctx: ^kit.Context) -> bool { mode = .Cards; return true }, "measure cards only"),
    kit.Wait(MEASURE_FRAMES),
    kit.Check(proc(ctx: ^kit.Context) -> bool { mode = .Meshes; return true }, "measure meshes only"),
    kit.Wait(MEASURE_FRAMES),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return mode == .Meshes && card_count == 0 && mesh_count > 100 }, "meshes only draws every tree as its mesh"),
    kit.Check(proc(ctx: ^kit.Context) -> bool {
        // nothing to say without a drawer
        if !drawer_ready { return true }
        fmt.printfln("forest draw time (%s, %d x %d, render and read back, %d trees of %d triangles):", cards_drawer.name, VIEW_W, VIEW_H, mesh_count, tree_triangle_count)
        for m in Mode {
            t: Timing = timings[m]
            if t.frames > 0 { fmt.printfln("  %-12s %6.2f ms   (%d frames)", MODE_NAMES[m], t.microseconds / f64(t.frames) / 1000, t.frames) }
        }
        return true
    }, "report the draw time of the three modes"),
    // straight down from 100 m, every tree a card: the trees under the camera read the view from above (the card's uv turn)
    kit.Check(proc(ctx: ^kit.Context) -> bool { mode = .Cards; eye.y = 100; pitch = -1.5; return true }, "look straight down"),
    kit.Wait(4),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return card_count > 20 }, "cards are seen from above"),
    kit.Capture("forest_top"),
    kit.Wait(1),
}

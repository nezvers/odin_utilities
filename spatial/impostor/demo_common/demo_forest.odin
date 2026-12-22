#+private file
package demo_common

import "core:fmt"
import "core:math"
import "core:time"
import im ".."
import fl "../../foliage"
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

// A forest of about 10 000 trees (`foliage` places them from a hash per cell) that are all the same baked picture set: every tree is a card, drawn by the framework's glue in one
// instanced draw per view of the atlas (25 draws for the whole forest). W/S move, A/D turn, Q/E change the height, R/F tilt. The numbers say what the grouping costs on the CPU.
VIEW_W :: 640
VIEW_H :: 360
SHOWN :: kit.Rect{64, 56, 1152, 648}
CELLS :: 40                   // cells a side, 16 m each: 640 m
MAX_TREES :: CARDS_MAX
TEXELS :: 32
HAND_OVER :: 120.0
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

instances: [MAX_TREES]im.CardInstance
tree_count: int
quads: [MAX_TREES]im.CardQuad
starts: [VIEWS + 1]int
pixels: [VIEW_W * VIEW_H * 4]u8
view_texture: kit.Texture = kit.TEXTURE_NONE

fade: bool                  // H: the cards fade in at the hand over distance (the meshes that would take their place are not drawn here)
eye: [3]f32
heading: f32
pitch: f32
bucket_us: f32
drawn_pixels: int
background: [4]u8 = {170, 195, 215, 255}

flatHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) { return 0, true }
flatNormal :: proc(user: rawptr, x, z: f32) -> [3]f32 { return {0, 1, 0} }

init :: proc(ctx: ^kit.Context) {
    ctx.background = {30, 34, 40, 255}
    count: int = treeBuild()
    params = {grid = im.GridMake(VIEWS), texels = TEXELS, samples = SAMPLES}
    card, baked = im.Bake(params, tree_triangles[:count], tree_colors[:count], {samples[:], valid[:]}, color_atlas[:], surface_atlas[:])
    drawer_ready = baked && cards_drawer.init != nil && cards_drawer.init(params, color_atlas[:], surface_atlas[:])
    layer: fl.Layer = {seed = 21, cell = 16, per_cell = 14, min_distance = 9, scale_min = 1.4, scale_max = 2.4, slope_max = 0.5, height_min = -1, height_max = 1, variants = 1, height_pad = 16}
    ground: fl.Ground = {height = flatHeight, normal = flatNormal, world_low = 0, world_high = 0}
    list: [64]fl.Instance
    tree_count = 0
    for cz in -CELLS / 2 ..< CELLS / 2 {
        for cx in -CELLS / 2 ..< CELLS / 2 {
            n: int = fl.Scatter(&layer, ground, nil, cx, cz, 0, list[:])
            for plant in list[:n] {
                if tree_count < MAX_TREES {
                    instances[tree_count] = {position = plant.position, scale = plant.scale, turn = im.TurnOfFoliageYaw(plant.yaw), key = u32(tree_count) * 2654435761}
                    tree_count += 1
                }
            }
        }
    }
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
    if kit.KeyPressed(&ctx.input, .H) { fade = !fade }
    if kit.KeyDown(&ctx.input, .Q) { eye.y = min(eye.y + 20 * dt, 200) }
    if kit.KeyDown(&ctx.input, .E) { eye.y = max(eye.y - 20 * dt, 2) }
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "forest: W/S move, A/D turn, Q/E height, R/F tilt, H hand over fade", {20, 10}, 20, kit.WHITE)
    started: time.Tick = time.tick_now()
    im_eye: [3]f32 = eye
    im.CardsBucket(card, params.grid, instances[:tree_count], im_eye, quads[:], starts[:], HAND_OVER if fade else 0)
    bucket_us = f32(time.duration_microseconds(time.tick_since(started)))
    if drawer_ready {
        forward: [3]f32 = {math.cos(heading) * math.cos(pitch), math.sin(pitch), math.sin(heading) * math.cos(pitch)}
        view: CardsView = {eye = eye, target = eye + forward, fov_degrees = 60, near = 0.5, far = 1500}
        cards_drawer.pixels(view, quads[:tree_count], starts[:], VIEW_W, VIEW_H, background, pixels[:])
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
    kit.DrawText(ctx, fmt.tprintf("%d cards, %d draws (one per view), grouping on the CPU %.0f us   renderer: %s", tree_count, VIEWS, bucket_us, cards_drawer.name if drawer_ready else "none"), {64, 20 + 704}, 18, kit.WHITE)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return starts[VIEWS] == tree_count || ctx.frame < 2 }, "every card is in the run of one view"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return baked && tree_count > 1000 }, "the tree is baked and the forest is scattered"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || drawn_pixels > 3000 }, "the cards show trees"),
    kit.Capture("forest_start"),
    kit.Hold(.W, 60),
    kit.Hold(.D, 40),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return eye.z > -200 && heading > math.PI * 0.5 }, "moving and turning work"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return !drawer_ready || drawn_pixels > 3000 }, "the cards still show trees"),
    kit.Capture("forest_end"),
    kit.Wait(1),
    kit.Tap(.H),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return fade && quads[0].limit > 0 }, "H turns the hand over on: the quads carry their switch distance"),
    kit.Capture("forest_fade"),
    kit.Wait(1),
}

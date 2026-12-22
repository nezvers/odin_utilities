#+private file
package demo_common

import "core:fmt"
import "core:math"
import im ".."
import geo "../../geometry3d"
import mesh "../../mesh3d"
import kit "../../../demo_kit"

@(private = "package")
demo_card: kit.Demo = {
    name = "card",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// A tree made of a trunk and three crown blobs is baked into 25 views (left). The mouse is the camera around the tree: the horizontal position is the side it is seen from, the vertical
// position how high above the ground. The three views the library blends are outlined (the brighter, the more weight) and the card they give is drawn on the right, lit by a fixed
// sun. A/D turn the tree, W/S move it away: the readout shows the mesh and card visibility at that distance.
TEXELS :: 16
SAMPLES :: 2
VIEWS :: 25
ATLAS_SCALE :: 3.0
CARD_PIXELS :: 56
CARD_SCALE :: 6.0
ATLAS_AT :: kit.Vec2{20, 70}
CARD_AT :: kit.Vec2{470, 70}

triangles: [2048]geo.Triangle
colors: [2048][3]u8
samples: [TEXELS * SAMPLES * TEXELS * SAMPLES]im.BakeSample
valid: [VIEWS * TEXELS * TEXELS]u8
color_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
surface_atlas: [VIEWS * TEXELS * TEXELS * 4]u8
params: im.BakeParams
card: im.Card
baked: bool
triangle_count: int

direction: [3]f32
placement: im.Placement
turn: f32
distance: f32 = 60
reach_blend: f32            // sum of the weights, the rules read it
card_pixels: int            // drawn card pixels
mesh_visible: f32
card_visible: f32
frame_changes: int
last_frame: int = -1

init :: proc(ctx: ^kit.Context) {
    ctx.background = {30, 34, 40, 255}
    buffer: mesh.Buffer = mesh.BufferMake(triangles[:])
    add :: proc(buffer: ^mesh.Buffer, color: [3]u8) {
        for i in 0 ..< buffer.count { if colors[i] == {} { colors[i] = color } }
    }
    mesh.BufferAddCylinder(&buffer, {0, 0, 0}, {0, 3, 0}, 0.35, 8)
    add(&buffer, {110, 76, 48})
    mesh.BufferAddSphere(&buffer, {centre = {0, 4.2, 0}, radius = 2.2}, 10)
    add(&buffer, {50, 140, 60})
    mesh.BufferAddSphere(&buffer, {centre = {1.3, 3.2, 0.6}, radius = 1.5}, 10)
    add(&buffer, {70, 160, 70})
    mesh.BufferAddSphere(&buffer, {centre = {-1.2, 3.6, -0.8}, radius = 1.6}, 10)
    add(&buffer, {40, 120, 55})
    triangle_count = buffer.count
    params = {grid = im.GridMake(VIEWS), texels = TEXELS, samples = SAMPLES}
    card, baked = im.Bake(params, triangles[:buffer.count], colors[:buffer.count], {samples[:], valid[:]}, color_atlas[:], surface_atlas[:])
    turn = 0
    distance = 60
    last_frame = -1
    frame_changes = 0
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = 1.0 / 60.0
    if kit.KeyDown(&ctx.input, .A) { turn -= 1.5 * dt }
    if kit.KeyDown(&ctx.input, .D) { turn += 1.5 * dt }
    if kit.KeyDown(&ctx.input, .W) { distance = max(distance - 60 * dt, 10) }
    if kit.KeyDown(&ctx.input, .S) { distance = min(distance + 60 * dt, 400) }
    azimuth: f32 = ctx.input.mouse_position.x / ctx.screen.x * math.TAU
    elevation: f32 = clamp((1 - ctx.input.mouse_position.y / ctx.screen.y) * 1.6, 0.02, math.PI * 0.5)
    direction = {math.cos(elevation) * math.cos(azimuth), math.sin(elevation), math.cos(elevation) * math.sin(azimuth)}
    eye: [3]f32 = card.offset + direction * 40
    placement = im.Place(card, params.grid, {0, 0, 0}, 1, turn, eye)
    if placement.blend.frames[0] != last_frame {
        if last_frame >= 0 { frame_changes += 1 }
        last_frame = placement.blend.frames[0]
    }
    reach_blend = placement.blend.weights[0] + placement.blend.weights[1] + placement.blend.weights[2]
    mesh_visible, card_visible = im.HandOverFade(distance, 100, card.reach)
}

texelColor :: proc(frame: int, tx, ty: int) -> (color: kit.Color, alpha: u8) {
    atlas: [2]int = im.AtlasSize(params)
    x: int = (frame % params.grid.cols) * TEXELS + tx
    y: int = (frame / params.grid.cols) * TEXELS + ty
    at: int = (y * atlas.x + x) * 4
    return {color_atlas[at], color_atlas[at + 1], color_atlas[at + 2], 255}, color_atlas[at + 3]
}

draw :: proc(ctx: ^kit.Context) {
    kit.DrawText(ctx, "card: mouse = camera around the tree, A/D turn it, W/S distance", {20, 10}, 20, kit.WHITE)
    kit.DrawText(ctx, "25 baked views (centre = from above)", {20, 40}, 16, kit.LIGHT_GRAY)
    // the atlas, a cell a view
    cell: f32 = TEXELS * ATLAS_SCALE
    for frame in 0 ..< VIEWS {
        ox: f32 = ATLAS_AT.x + f32(frame % params.grid.cols) * cell
        oy: f32 = ATLAS_AT.y + f32(frame / params.grid.cols) * cell
        kit.DrawRect(ctx, {ox, oy, cell, cell}, {20, 22, 28, 255})
        for ty in 0 ..< TEXELS {
            for tx in 0 ..< TEXELS {
                color, alpha := texelColor(frame, tx, ty)
                if alpha != 0 { kit.DrawRect(ctx, {ox + f32(tx) * ATLAS_SCALE, oy + f32(ty) * ATLAS_SCALE, ATLAS_SCALE, ATLAS_SCALE}, color) }
            }
        }
    }
    for i in 0 ..< 3 {
        w: f32 = placement.blend.weights[i]
        if w < 0.02 { continue }
        frame: int = placement.blend.frames[i]
        ox: f32 = ATLAS_AT.x + f32(frame % params.grid.cols) * cell
        oy: f32 = ATLAS_AT.y + f32(frame / params.grid.cols) * cell
        kit.DrawRectOutline(ctx, {ox, oy, cell, cell}, 1 + 2 * w, {255, 200, 60, u8(80 + 175 * w)})
    }
    // the card: every pixel reads the three views at its place on the quad
    kit.DrawText(ctx, "the card (blend of the outlined views)", {CARD_AT.x, 40}, 16, kit.LIGHT_GRAY)
    card_pixels = 0
    light: [3]f32 = {0.5, 0.8, 0.3}
    light = light / math.sqrt(light.x * light.x + light.y * light.y + light.z * light.z)
    kit.DrawRect(ctx, {CARD_AT.x - 2, CARD_AT.y - 2, CARD_PIXELS * CARD_SCALE + 4, CARD_PIXELS * CARD_SCALE + 4}, {20, 22, 28, 255})
    for py in 0 ..< CARD_PIXELS {
        for px in 0 ..< CARD_PIXELS {
            u: f32 = (f32(px) + 0.5) / CARD_PIXELS
            v: f32 = (f32(py) + 0.5) / CARD_PIXELS
            t: im.Texel = im.AtlasReadBlend(params, color_atlas[:], surface_atlas[:], placement.blend, u, v, px, py)
            if t.alpha == 0 { continue }
            card_pixels += 1
            n: [3]f32 = im.Turned(t.normal, placement.turn)
            lit: f32 = 0.55 + 0.45 * max(n.x * light.x + n.y * light.y + n.z * light.z, 0)
            kit.DrawRect(ctx, {CARD_AT.x + f32(px) * CARD_SCALE, CARD_AT.y + f32(py) * CARD_SCALE, CARD_SCALE, CARD_SCALE}, {u8(f32(t.color[0]) * lit), u8(f32(t.color[1]) * lit), u8(f32(t.color[2]) * lit), 255})
        }
    }
    x: f32 = 20
    y: f32 = 70 + 5 * cell + 20
    kit.DrawText(ctx, fmt.tprintf("views %v  frame %d  weights %.2f %.2f %.2f", params.grid, placement.blend.frames[0], placement.blend.weights[0], placement.blend.weights[1], placement.blend.weights[2]), {x, y}, 18, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("bake: %d triangles into 2 atlases of %v texels", triangle_count, im.AtlasSize(params)), {x, y + 26}, 18, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("at %.0f m (switch 100 m): mesh %.2f  card %.2f", distance, mesh_visible, card_visible), {x, y + 52}, 18, kit.WHITE)
    kit.DrawText(ctx, "the mesh is gone before the card is whole: no pixel fades both", {x, y + 78}, 16, kit.LIGHT_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !baked || reach_blend == 0 || abs(reach_blend - 1) < 1e-3 }, "the three weights always sum to 1"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return !(mesh_visible > 1e-3 && mesh_visible < 1 - 1e-3 && card_visible > 1e-3 && card_visible < 1 - 1e-3) }, "the mesh and the card never fade at the same distance"),
}

script: []kit.Step = {
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return baked }, "the tree was baked"),
    kit.MoveTo({320, 300}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return card_pixels > 200 }, "the card shows the tree"),
    kit.Capture("card_start"),
    kit.MoveTo({900, 560}),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return frame_changes > 0 }, "moving the camera changes the view"),
    kit.Hold(.S, 60),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return distance > 60 && card_visible > 0.99 }, "far away the card is whole and the mesh is gone"),
    kit.Capture("card_end"),
    kit.Wait(1),
}

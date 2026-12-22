#+private file
package demo_common

import "core:fmt"
import "core:math"
import fl ".."
import hm "../../heightmap"
import geo "../../geometry3d"
import kit "../../../demo_kit"

@(private = "package")
demo_meadow: kit.Demo = {
    name = "meadow",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

// A top down map of a 512 m meadow over a heightmap. The camera (the white triangle) looks along its view cone; the library picks the cells in the cone and range, nearest first, within an
// instance budget, and makes their plants from a hash (nothing is stored per plant). W/S move, A/D turn, left button erases plants under the mouse, right button plants, B/N change the budget.
SAMPLES :: 129
CELL :: 4.0
WORLD :: (SAMPLES - 1) * CELL
SCALE :: 1.25                       // pixels per metre
MAP_OFFSET :: kit.Vec2{20, 60}
MASK_SIDE :: 65
BRUSH :: 24.0

heights: [SAMPLES * SAMPLES]f32
ground_map: hm.Heightmap
layer: fl.Layer
mask_values: [MASK_SIDE * MASK_SIDE]u8
mask: fl.Mask
slots: [4096]fl.CacheSlot
cache_instances: [4096 * 300]fl.Instance
cache: fl.Cache
cells: [2048]fl.CellRef
tree_layer: fl.Layer
tree_slots: [1024]fl.CacheSlot
tree_instances: [1024 * 12]fl.Instance
tree_cache: fl.Cache
tree_cells: [1024]fl.CellRef
tree_points: [2048][2]f32
tree_count: int
tree_errors: int                    // pairs of trees closer than the minimum distance

eye: [2]f32
heading: f32
budget: int = 24000
selected: int
drawn: int
estimated: int
draw_errors: int                    // instances not on the ground or on ground that is too steep (the rules read it)

groundHeight :: proc(user: rawptr, x, z: f32) -> (f32, bool) {
    h, inside := hm.HeightmapHeight(&ground_map, x, z)
    return h, inside && h > 2          // below 2 m is the pond: no plants
}
groundNormal :: proc(user: rawptr, x, z: f32) -> [3]f32 { return hm.HeightmapNormal(&ground_map, x, z) }
groundRange :: proc(user: rawptr, low, high: [2]f32) -> (f32, f32) { return hm.HeightmapRegionBounds(&ground_map, low, high) }

init :: proc(ctx: ^kit.Context) {
    ctx.background = {40, 44, 40, 255}
    hm.HeightmapInit(&ground_map, heights[:], SAMPLES, SAMPLES, CELL)
    for iz in 0 ..< SAMPLES {
        for ix in 0 ..< SAMPLES {
            x: f32 = f32(ix) * 0.11
            z: f32 = f32(iz) * 0.11
            hm.HeightmapSet(&ground_map, ix, iz, 14 + 9 * math.sin(x * 0.7 + 1) * math.cos(z * 0.6) + 5 * math.sin(x * 1.9 + z * 1.3) + 4 * math.cos(z * 2.3 - x))
        }
    }
    hm.HeightmapRefresh(&ground_map)
    layer = {seed = 11, cell = 16, per_cell = 300, scale_min = 0.7, scale_max = 1.3, slope_max = 0.45, height_min = 2, height_max = 40, align = 0.6, variants = 3, height_pad = 2, fade = 30}
    fl.LayerLods(&layer, {60, 130, 240})
    fl.MaskInit(&mask, mask_values[:], MASK_SIDE, MASK_SIDE, WORLD / f32(MASK_SIDE - 1))
    fl.CacheInit(&cache, slots[:], cache_instances[:], layer.per_cell)
    tree_layer = {seed = 5, cell = 16, per_cell = 12, min_distance = 7, scale_min = 1.5, scale_max = 2.5, slope_max = 0.35, height_min = 3, height_max = 40, align = 0.2, variants = 2, height_pad = 8, fade = 30}
    fl.LayerLods(&tree_layer, {100, 180})
    fl.CacheInit(&tree_cache, tree_slots[:], tree_instances[:], tree_layer.per_cell)
    eye = {120, 256}
    heading = 0
    budget = 24000
}

forward :: proc() -> [2]f32 { return {math.cos(heading), math.sin(heading)} }

mouseWorld :: proc(ctx: ^kit.Context) -> (point: [2]f32, on_map: bool) {
    point = (ctx.input.mouse_position - MAP_OFFSET) / SCALE
    return point, point.x >= 0 && point.y >= 0 && point.x <= WORLD && point.y <= WORLD
}

update :: proc(ctx: ^kit.Context) {
    dt: f32 = 1.0 / 60.0
    if kit.KeyDown(&ctx.input, .A) { heading -= 1.5 * dt }
    if kit.KeyDown(&ctx.input, .D) { heading += 1.5 * dt }
    move: f32 = 0
    if kit.KeyDown(&ctx.input, .W) { move += 60 * dt }
    if kit.KeyDown(&ctx.input, .S) { move -= 60 * dt }
    eye = {math.clamp(eye.x + forward().x * move, 0, WORLD), math.clamp(eye.y + forward().y * move, 0, WORLD)}
    if kit.KeyPressed(&ctx.input, .B) { budget = min(budget * 2, 60000) }
    if kit.KeyPressed(&ctx.input, .N) { budget = max(budget / 2, 500) }
    if !ctx.ui_hover {
        point, on_map := mouseWorld(ctx)
        if on_map && (kit.MouseDown(&ctx.input, .LEFT) || kit.MouseDown(&ctx.input, .RIGHT)) {
            target: u8 = 0 if kit.MouseDown(&ctx.input, .LEFT) else 255
            low, high := fl.MaskPaint(&mask, point, BRUSH, target, 0.6)
            fl.CacheInvalidate(&cache, &layer, low, high)
        }
    }
}

groundTable :: proc() -> fl.Ground {
    return {user = nil, height = groundHeight, normal = groundNormal, range = groundRange}
}

draw :: proc(ctx: ^kit.Context) {
    // the ground, one square per 8 m, shaded by height
    for iz in 0 ..< 64 {
        for ix in 0 ..< 64 {
            h, _ := hm.HeightmapHeight(&ground_map, f32(ix * 8 + 4), f32(iz * 8 + 4))
            shade: u8 = u8(math.clamp(60 + h * 4, 0, 255))
            color: kit.Color = {shade / 2, shade, shade / 2, 255}
            if h <= 2 { color = {40, 80, 160, 255} }
            kit.DrawRect(ctx, {MAP_OFFSET.x + f32(ix) * 8 * SCALE, MAP_OFFSET.y + f32(iz) * 8 * SCALE, 8 * SCALE + 1, 8 * SCALE + 1}, color)
        }
    }
    eye3: [3]f32 = {eye.x, 20, eye.y}
    far: f32 = 240
    fov: f32 = 1.2
    aim: [3]f32 = {forward().x, 0, forward().y}
    view: fl.View = {eye = eye3, use_frustum = true, frustum = geo.FrustumFromCamera(eye3, aim, {0, 1, 0}, fov, 1.0, 0.1, far)}
    selected = fl.Select(&layer, groundTable(), view, budget, cells[:])
    drawn = 0
    estimated = 0
    draw_errors = 0
    for cell in cells[:selected] {
        estimated += cell_estimate(cell)
        list := fl.CacheGet(&cache, &layer, groundTable(), &mask, cell.cx, cell.cz, int(cell.lod))
        drawn += len(list)
        for plant, index in list {
            if index % 4 == 0 { checkPlant(plant) }
            fade: f32 = fl.LayerFade(&layer, cell.distance)
            tint: [3]u8 = {u8(120 + plant.shade / 4), u8(190 - u8(cell.lod) * 30), 70}
            kit.DrawRect(ctx, {MAP_OFFSET.x + plant.position.x * SCALE, MAP_OFFSET.y + plant.position.z * SCALE, 1 + plant.scale * 0.6, 1 + plant.scale * 0.6}, {tint[0], tint[1], tint[2], u8(255 * fade)})
        }
    }
    // trees: a second layer with a minimum distance; drawn as dark discs
    tree_count = 0
    tree_errors = 0
    tree_selected := fl.Select(&tree_layer, groundTable(), view, 0, tree_cells[:])
    for cell in tree_cells[:tree_selected] {
        list := fl.CacheGet(&tree_cache, &tree_layer, groundTable(), &mask, cell.cx, cell.cz, int(cell.lod))
        for plant in list {
            if tree_count < len(tree_points) {
                for other in tree_points[:tree_count] {
                    if (other.x - plant.position.x) * (other.x - plant.position.x) + (other.y - plant.position.z) * (other.y - plant.position.z) < tree_layer.min_distance * tree_layer.min_distance - 1e-3 { tree_errors += 1 }
                }
                tree_points[tree_count] = {plant.position.x, plant.position.z}
                tree_count += 1
            }
            radius: f32 = plant.scale * 2 * fl.LayerFade(&tree_layer, cell.distance)
            kit.DrawCircle(ctx, MAP_OFFSET + {plant.position.x, plant.position.z} * SCALE, radius, {20, 70, 30, 255})
        }
    }
    // the camera and its cone
    tip: kit.Vec2 = MAP_OFFSET + eye * SCALE
    left: [2]f32 = {math.cos(heading - fov * 0.5), math.sin(heading - fov * 0.5)}
    right: [2]f32 = {math.cos(heading + fov * 0.5), math.sin(heading + fov * 0.5)}
    kit.DrawLine(ctx, tip, tip + left * far * SCALE, 1, kit.WHITE)
    kit.DrawLine(ctx, tip, tip + right * far * SCALE, 1, kit.WHITE)
    kit.DrawCircle(ctx, tip, 5, kit.WHITE)
    kit.DrawText(ctx, "meadow: W/S move, A/D turn, left button erase, right button plant, B/N budget", {20, 10}, 20, kit.WHITE)
    x: f32 = 20 + WORLD * SCALE + 30
    kit.DrawText(ctx, fmt.tprintf("cells in view  %d", selected), {x, 80}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("plants drawn   %d", drawn), {x, 110}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("budget         %d (counted %d)", budget, estimated), {x, 140}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("cache hits     %d  misses %d", cache.hits, cache.misses), {x, 170}, 20, kit.WHITE)
    kit.DrawText(ctx, fmt.tprintf("trees         %d (at least 7 m apart)", tree_count), {x, 200}, 20, kit.WHITE)
    kit.DrawText(ctx, "level 0 near, 1, 2 far: fewer, larger plants", {x, 240}, 18, kit.LIGHT_GRAY)
}

cell_estimate :: proc(cell: fl.CellRef) -> int { return cell.estimate }

// a plant stands on the ground and not on ground that is too steep or under the pond level
checkPlant :: proc(plant: fl.Instance) {
    h, ok := hm.HeightmapHeight(&ground_map, plant.position.x, plant.position.z)
    if !ok || abs(h - plant.position.y) > 1e-3 || h <= 2 || hm.HeightmapSlope(&ground_map, plant.position.x, plant.position.z) > layer.slope_max + 1e-3 {
        draw_errors += 1
    }
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return tree_errors == 0 }, "no two trees are closer than the minimum distance, also across cells"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return draw_errors == 0 }, "every plant stands on the ground, on a gentle slope, above the pond"),
    kit.Always(proc(ctx: ^kit.Context) -> bool { return selected == 0 || estimated <= budget + layer.per_cell }, "the cells taken stay within the budget (the last cell may go over)"),
}

script: []kit.Step = {
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected > 10 && drawn > 1000 }, "the cone has cells and plants"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return cache.misses > 0 && cache.hits > 0 }, "a cell that stays in view comes from the cache"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return tree_count > 20 }, "there are trees in view"),
    kit.Capture("meadow_start"),
    kit.Wait(1),
    // erase with the left button around a point in front of the camera: the plants there are gone, the rest is the same
    kit.Check(proc(ctx: ^kit.Context) -> bool { before_erase = drawn; return true }, "remember the count"),
    kit.Drag({20 + 200 * SCALE, 60 + 256 * SCALE}, {20 + 220 * SCALE, 60 + 256 * SCALE}, 10),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return drawn < before_erase && drawn > before_erase / 2 }, "painting removes plants where it passes and no others"),
    kit.Tap(.B),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return budget == 48000 }, "B doubles the budget"),
    kit.Hold(.D, 60),
    kit.Hold(.W, 30),
    kit.Wait(3),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return selected > 10 && heading > 1 }, "turning and moving keep a view"),
    kit.Capture("meadow_end"),
    kit.Wait(1),
}

before_erase: int

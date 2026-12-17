#+private file
package demo_common

import "core:fmt"
import gm "../../geometry3d"
import oc ".."
import kit "../../../demo_kit"

// 600 boxes in a cube seen from above (x across, z down); the mouse moves a query box, the slider its height. The boxes the octree finds light up, the cell outlines are the nodes
// that hold boxes, the green box is the nearest to the mouse at that height.

@(private="package")
demo_query: kit.Demo = {
    name = "query",
    init = init,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

UNIT :: 15.0
SCREEN_CENTRE :: kit.Vec2{640, 395}
BOXES :: 600
WORLD :: gm.Box{{-20, -20, -20}, {20, 20, 20}}

Tree :: oc.Octree(BOXES, 4096)

tree: Tree
boxes: [BOXES]gm.Box
query: gm.Box
height: f32
found: [BOXES]oc.Item
found_count: int
brute_count: int
nearest: oc.Item

init :: proc(ctx: ^kit.Context) {
    seed: u32 = 12345
    next :: proc(seed: ^u32) -> f32 {
        seed^ = seed^ * 1664525 + 1013904223
        return f32(seed^ >> 8) / 16777216.0
    }
    for &b in boxes {
        centre: gm.vec3 = {next(&seed) * 40 - 20, next(&seed) * 40 - 20, next(&seed) * 40 - 20}
        half: gm.vec3 = {next(&seed) * 0.9 + 0.2, next(&seed) * 0.9 + 0.2, next(&seed) * 0.9 + 0.2}
        b = gm.BoxFromCentre(centre, half)
    }
    oc.OctreeInit(&tree, WORLD, 5)
    for b, i in boxes { oc.OctreeInsert(&tree, b, i) }
    height = 0
}

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - SCREEN_CENTRE.x) / UNIT, height, (screen.y - SCREEN_CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {SCREEN_CENTRE.x + p.x * UNIT, SCREEN_CENTRE.y + p.z * UNIT}
}

topRect :: proc(b: gm.Box) -> kit.Rect {
    corner: kit.Vec2 = toScreen(b.min)
    return {corner.x, corner.y, (b.max.x - b.min.x) * UNIT, (b.max.z - b.min.z) * UNIT}
}

update :: proc(ctx: ^kit.Context) {
    centre: gm.vec3 = toWorld(ctx.input.mouse_position)
    query = gm.BoxFromCentre(centre, {4, 2.5, 4})
    found_count = oc.OctreeQueryBox(&tree, query, found[:])
    brute_count = 0
    for b in boxes { if gm.OverlapsBoxBox(query, b) { brute_count += 1 } }
    items: [1]oc.Item
    distances: [1]f32
    nearest = items[0] if oc.OctreeNearest(&tree, centre, items[:], distances[:]) == 1 else oc.ITEM_NONE
}

draw :: proc(ctx: ^kit.Context) {
    Walk :: struct { ctx: ^kit.Context }
    walk: Walk = {ctx}
    oc.OctreeVisit(&tree, &walk, proc(user: rawptr, cell: gm.Box, depth: int, leaf: bool, count: int) {
        if count == 0 { return }
        kit.DrawRectOutline((^Walk)(user).ctx, topRect(cell), 1, {200, 200, 220, 255})
    })
    for b in boxes { kit.DrawRectOutline(ctx, topRect(b), 1, kit.GRAY) }
    for i in 0 ..< found_count { kit.DrawRect(ctx, topRect(boxes[found[i]]), {255, 161, 0, 140}) }
    if nearest != oc.ITEM_NONE { kit.DrawRectOutline(ctx, topRect(boxes[nearest]), 3, kit.DARK_GREEN) }
    kit.DrawRectOutline(ctx, topRect(query), 2, kit.BLUE)
    kit.Slider(ctx, {10, 40, 260, 28}, "height of the query", &height, -20, 20)
    kit.DrawText(ctx, "600 boxes in an octree seen from above; the query box follows the mouse, orange boxes are found, green is the nearest one, pale squares are the nodes", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("found %d of %d, %d nodes", found_count, BOXES, oc.OctreeUsage(&tree)), {290, 48}, 16, kit.DARK_GRAY)
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool { return found_count == brute_count }, "the octree finds the same boxes as a loop over all of them"),
}

script: []kit.Step = {
    kit.MoveTo({SCREEN_CENTRE.x, SCREEN_CENTRE.y}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return found_count == brute_count && found_count > 0 }, "the middle of the cube has boxes around it"),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return nearest != oc.ITEM_NONE }, "a nearest box is found"),
    kit.MoveTo({SCREEN_CENTRE.x + 7 * UNIT, SCREEN_CENTRE.y - 5 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return found_count == brute_count }, "still the same as the loop after the move"),
    kit.Wait(1),
    kit.Capture("octree_query_end"),
    kit.Wait(1),
}

#+private file
package demo_common

import "core:fmt"
import "core:math/linalg"
import csg ".."
import bsp "../../bsp3d"
import gm "../../geometry3d"
import kit "../../../demo_kit"

// Two closed meshes, a box and a crate that follows the mouse (turned by a slider), combined by the boolean of the slider: union, intersection or the box without the crate. The result is a
// new triangle mesh, drawn from above in the painter's order of its own tree (`BspVisit`). The rule asks the result's tree about points of a grid and compares with the two boxes.

@(private="package")
demo_mesh: kit.Demo = {
    name = "mesh",
    init = init,
    finit = finit,
    update = update,
    draw = draw,
    script = script,
    rules = rules,
}

Tree :: bsp.Bsp3(512, 512)
BigTree :: bsp.Bsp3(4096, 4096)

UNIT :: f32(40)
CENTRE :: kit.Vec2{640, 400}

a_tree: ^Tree
b_tree: ^Tree
result: ^BigTree
output: [1024]gm.Triangle
out_count: int
out_ok: bool
operation: f32 = 0          // 0 union, 1 intersection, 2 difference
turn: f32 = 20              // degrees
crate_at: gm.vec3
box_a: gm.Obb
box_b: gm.Obb
drawing: ^kit.Context

toWorld :: proc(screen: kit.Vec2) -> gm.vec3 {
    return {(screen.x - CENTRE.x) / UNIT, 0, (screen.y - CENTRE.y) / UNIT}
}

toScreen :: proc(p: gm.vec3) -> kit.Vec2 {
    return {CENTRE.x + p.x * UNIT, CENTRE.y + p.z * UNIT}
}

// 12 triangles of a box with outward fronts, in the frame of the Obb
boxMesh :: proc(o: gm.Obb) -> (out: [12]gm.Triangle) {
    n: int
    for axis in 0 ..< 3 {
        u: int = (axis + 1) % 3
        w: int = (axis + 2) % 3
        for sign in 0 ..< 2 {
            corners: [4]gm.vec3
            for k in 0 ..< 4 {
                c: gm.vec3
                c[axis] = o.half[axis] if sign == 1 else -o.half[axis]
                c[u] = o.half[u] if (k == 1 || k == 2) else -o.half[u]
                c[w] = o.half[w] if (k == 2 || k == 3) else -o.half[w]
                corners[k] = gm.ObbToWorld(o, c)
            }
            outward: gm.vec3
            outward[axis] = 1 if sign == 1 else -1
            outward = gm.ObbDirectionToWorld(o, outward)
            for tri in ([2][3]int{{0, 1, 2}, {0, 2, 3}}) {
                t: gm.Triangle = {corners[tri[0]], corners[tri[1]], corners[tri[2]]}
                if linalg.dot(linalg.cross(t.b - t.a, t.c - t.a), outward) < 0 { t.b, t.c = t.c, t.b }
                out[n] = t
                n += 1
            }
        }
    }
    return
}

build :: proc(tree: ^$T, triangles: []gm.Triangle) -> bool {
    scratch := new([4096]gm.Triangle)
    defer free(scratch)
    return bsp.BspBuild(tree, triangles, scratch[:bsp.BspScratchSize(len(triangles))])
}

// What the result was made with: the sliders are drawn after the update, so they may already show the next setting
placed_op: csg.MeshOp
placed_turn: f32 = 20

operationOf :: proc() -> csg.MeshOp {
    return placed_op
}

// Redo the boolean for the crate's place and turn
compute :: proc() {
    box_a = gm.ObbFromBox({{-3, 0, -2}, {1, 4, 2}})
    box_b = gm.ObbFromQuaternion({crate_at.x, 2, crate_at.z}, {1.5, 1.5, 1.5}, linalg.quaternion_angle_axis_f32(linalg.to_radians(placed_turn), {0, 1, 0}))
    mesh_a: [12]gm.Triangle = boxMesh(box_a)
    mesh_b: [12]gm.Triangle = boxMesh(box_b)
    assert(build(a_tree, mesh_a[:]) && build(b_tree, mesh_b[:]))
    out_count, out_ok = csg.CsgMesh(a_tree, b_tree, operationOf(), output[:])
    if out_count > 0 { assert(build(result, output[:out_count])) } else { result.triangle_count, result.node_count, result.root = 0, 0, bsp.LEAF_EMPTY }
}

finit :: proc(ctx: ^kit.Context) {
    free(a_tree)
    free(b_tree)
    free(result)
    a_tree, b_tree, result = nil, nil, nil
}

init :: proc(ctx: ^kit.Context) {
    a_tree, b_tree, result = new(Tree), new(Tree), new(BigTree)
    operation, turn = 0, 20
    placed_op, placed_turn = .UNION, 20
    crate_at = {2, 0, 0}
    compute()
}

update :: proc(ctx: ^kit.Context) {
    placed_op = csg.MeshOp(clamp(int(operation + 0.5), 0, 2))
    placed_turn = turn
    crate_at = toWorld(ctx.input.mouse_position)
    compute()
}

paint :: proc(user: rawptr, t: bsp.Triangle) {
    n: gm.vec3 = linalg.normalize0(linalg.cross(t.b - t.a, t.c - t.a))
    if n.y <= 0.001 { return }       // seen from above, only what faces up is visible
    shade: u8 = u8(110 + 130 * n.y)
    kit.DrawTriangle(drawing, toScreen(t.a), toScreen(t.b), toScreen(t.c), kit.Color{shade, shade, u8(f32(shade) * 0.9), 255})
}

draw :: proc(ctx: ^kit.Context) {
    drawing = ctx
    if out_count > 0 { bsp.BspVisit(result, {0, 1000, 0}, nil, paint, true) }
    kit.Slider(ctx, {10, 60, 260, 28}, "operation", &operation, 0, 2)
    kit.Slider(ctx, {10, 100, 260, 28}, "turn", &turn, 0, 90)
    names: [csg.MeshOp]string = {.UNION = "union", .INTERSECT = "intersection", .DIFFERENCE = "box without crate"}
    kit.DrawText(ctx, "csg3d: the boolean of two closed meshes as a new mesh (the crate follows the mouse), drawn from above in the order of its own tree", {10, 10}, 16, kit.DARK_GRAY)
    kit.DrawText(ctx, fmt.tprintf("%s: %d triangles of %d + %d, buffer %s", names[operationOf()], out_count, a_tree.triangle_count, b_tree.triangle_count, "ok" if out_ok else "FULL"), {10, 32}, 16, kit.DARK_GRAY)
}

// is the point in the box (1), clearly outside (0), or within a hair of its surface (-1)
solidIn :: proc(o: gm.Obb, p: gm.vec3) -> int {
    shrunk, grown: gm.Obb = o, o
    shrunk.half -= 0.03
    grown.half += 0.03
    inner, outer: bool = gm.ContainsObbPoint(shrunk, p), gm.ContainsObbPoint(grown, p)
    if inner != outer { return -1 }
    return 1 if inner else 0
}

rules: []kit.Step = {
    kit.Always(proc(ctx: ^kit.Context) -> bool {
        if !out_ok { return false }
        for x: f32 = -5; x <= 5; x += 0.5 {
            for y: f32 = 0.25; y < 4; y += 0.75 {
                for z: f32 = -4; z <= 4; z += 0.5 {
                    p: gm.vec3 = {x, y, z}
                    ia, ib: int = solidIn(box_a, p), solidIn(box_b, p)
                    if ia < 0 || ib < 0 { continue }
                    want: bool
                    switch operationOf() {
                    case .UNION: want = ia == 1 || ib == 1
                    case .INTERSECT: want = ia == 1 && ib == 1
                    case .DIFFERENCE: want = ia == 1 && ib == 0
                    }
                    if (out_count > 0 && bsp.BspPointSolid(result, p)) != want { return false }
                }
            }
        }
        return true
    }, "the result is solid exactly where the rule of the operation says"),
}

script: []kit.Step = {
    // the crate overlapping the box: the union is bigger than either, the intersection is the overlap
    kit.MoveTo({CENTRE.x + 0.5 * UNIT, CENTRE.y + 0.5 * UNIT}),
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return out_count > 12 && placed_op == .UNION }, "the union of overlapping meshes has cut triangles"),
    kit.Drag({160, 74}, {250, 74}, 4),       // the operation slider: to the intersection or beyond
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_op != .UNION }, "the slider chose another operation"),
    kit.Drag({120, 114}, {200, 114}, 4),     // turn the crate
    kit.Wait(2),
    kit.Check(proc(ctx: ^kit.Context) -> bool { return placed_turn > 20 }, "the crate turned"),
    kit.MoveTo({CENTRE.x + 0.5 * UNIT, CENTRE.y + 0.5 * UNIT}),
    kit.Wait(2),
    kit.Capture("csg3d_mesh_end"),
    kit.Wait(1),
}

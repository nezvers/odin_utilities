// Drawing and editing helpers of the navmesh library over the demo kit, the way Godot's navigation editor shows a mesh and edits the outline of a region or an
// obstacle: gizmos that draw the polygons, their borders, the joints and a path, and an outline editor (click to add a point, drag a handle, right click
// deletes it). Everything works on the ground plane (x and z) seen from above, through a `View` that maps the world to a rectangle of the screen.
package navmesh_kit

import "core:math"
import kit "../../../demo_kit"
import nav ".."

Vec2 :: [2]f32

// The map from the world (x, z) to the screen: `rect` is where `world_min` to `world_min + rect.size / scale` shows
View :: struct {
    rect:      kit.Rect,
    world_min: Vec2,
    scale:     f32, // pixels per metre
}

ViewScreen :: proc(view: View, world: Vec2) -> kit.Vec2 {
    return {view.rect.x + (world.x - view.world_min.x) * view.scale, view.rect.y + (world.y - view.world_min.y) * view.scale}
}

ViewWorld :: proc(view: View, screen: kit.Vec2) -> Vec2 {
    return {(screen.x - view.rect.x) / view.scale + view.world_min.x, (screen.y - view.rect.y) / view.scale + view.world_min.y}
}

GizmoColors :: struct {
    fill:   kit.Color, // the walkable polygons
    edge:   kit.Color, // the edges between polygons
    border: kit.Color, // the edges with nothing behind them
    bridge: kit.Color, // the joints between regions
    path:   kit.Color,
}

GIZMO_COLORS :: GizmoColors{fill = {30, 190, 210, 60}, edge = {20, 120, 140, 110}, border = {10, 60, 80, 255}, bridge = {230, 90, 200, 255}, path = {255, 150, 0, 255}}

// The polygons of the mesh: filled, their inner edges thin and their borders (no neighbour) thick, bridges as lines between the joined edges' middles
DrawNavMesh :: proc(ctx: ^kit.Context, mesh: ^nav.NavMesh, view: View, colors: GizmoColors = GIZMO_COLORS) {
    points: [nav.MAX_CORNERS][3]f32
    for p in 0 ..< mesh.polygon_count {
        n: int = nav.NavMeshPolygonPoints(mesh, p, points[:])
        for k in 1 ..< n - 1 {
            kit.DrawTriangle(ctx, ViewScreen(view, {points[0].x, points[0].z}), ViewScreen(view, {points[k].x, points[k].z}), ViewScreen(view, {points[k + 1].x, points[k + 1].z}), colors.fill)
        }
    }
    for p in 0 ..< mesh.polygon_count {
        for e in 0 ..< int(mesh.polygons[p].count) {
            a, b: [3]f32 = nav.NavMeshEdge(mesh, p, e)
            border: bool = nav.NavMeshNeighbour(mesh, p, e) == nav.NONE
            kit.DrawLine(ctx, ViewScreen(view, {a.x, a.z}), ViewScreen(view, {b.x, b.z}), 2 if border else 1, colors.border if border else colors.edge)
        }
    }
    for k in 0 ..< mesh.bridge_count {
        bridge: nav.Bridge = mesh.bridges[k]
        kit.DrawLine(ctx, ViewScreen(view, {bridge.a.x, bridge.a.z}), ViewScreen(view, {bridge.b.x, bridge.b.z}), 3, colors.bridge)
    }
}

// A path as a line with a dot on every corner
DrawPath :: proc(ctx: ^kit.Context, path: [][3]f32, view: View, color: kit.Color = GIZMO_COLORS.path) {
    for i in 0 ..< len(path) {
        at: kit.Vec2 = ViewScreen(view, {path[i].x, path[i].z})
        if i + 1 < len(path) {
            kit.DrawLine(ctx, at, ViewScreen(view, {path[i + 1].x, path[i + 1].z}), 2, color)
        }
        kit.DrawCircle(ctx, at, 3, color)
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The outline editor: the points of a polygon in the caller's buffer

OutlineEditor :: struct {
    points:   []Vec2,
    count:    int,
    grabbed:  int, // the point being dragged, -1 for none
    selected: int, // the last point touched, -1 for none
}

OUTLINE_GRAB :: f32(9) // pixels

OutlineEditorMake :: proc(buffer: []Vec2) -> OutlineEditor {
    return OutlineEditor{points = buffer, grabbed = -1, selected = -1}
}

// The point under a screen position, -1 for none
OutlineEditorPick :: proc(editor: ^OutlineEditor, view: View, screen: kit.Vec2) -> int {
    best: int = -1
    best_distance: f32 = OUTLINE_GRAB * OUTLINE_GRAB
    for i in 0 ..< editor.count {
        d: kit.Vec2 = ViewScreen(view, editor.points[i]) - screen
        if d.x * d.x + d.y * d.y <= best_distance {
            best_distance = d.x * d.x + d.y * d.y
            best = i
        }
    }
    return best
}

// Where a new point goes: after the point whose edge is nearest to `world` (the outline stays a ring), at the end when there are fewer than three points
outlineInsertIndex :: proc(editor: ^OutlineEditor, world: Vec2) -> int {
    if editor.count < 3 {
        return editor.count
    }
    best: int = editor.count
    best_distance: f32 = math.F32_MAX
    for i in 0 ..< editor.count {
        a: Vec2 = editor.points[i]
        b: Vec2 = editor.points[(i + 1) % editor.count]
        ab: Vec2 = b - a
        len_sq: f32 = ab.x * ab.x + ab.y * ab.y
        t: f32 = 0 if len_sq <= 0 else clamp(((world.x - a.x) * ab.x + (world.y - a.y) * ab.y) / len_sq, 0, 1)
        c: Vec2 = a + ab * t - world
        if c.x * c.x + c.y * c.y < best_distance {
            best_distance = c.x * c.x + c.y * c.y
            best = i + 1
        }
    }
    return best
}

// One frame of editing inside `view.rect`: a left press on a point grabs it (it follows the mouse until the button goes up), on empty space adds a point,
// a right press on a point deletes it. Gives true when the outline changed (the frame the caller re-bakes). `ctx.ui_hover` blocks it.
OutlineEditorUpdate :: proc(ctx: ^kit.Context, editor: ^OutlineEditor, view: View) -> (changed: bool) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    inside: bool = kit.PointInRect(mouse, view.rect) && !ctx.ui_hover
    if editor.grabbed >= 0 {
        if kit.MouseDown(&ctx.input) {
            world: Vec2 = ViewWorld(view, mouse)
            if world != editor.points[editor.grabbed] {
                editor.points[editor.grabbed] = world
                changed = true
            }
        } else {
            editor.grabbed = -1
        }
        return
    }
    if !inside {
        return
    }
    picked: int = OutlineEditorPick(editor, view, mouse)
    if kit.MousePressed(&ctx.input) {
        if picked >= 0 {
            editor.grabbed, editor.selected = picked, picked
        } else if editor.count < len(editor.points) {
            at: int = outlineInsertIndex(editor, ViewWorld(view, mouse))
            copy(editor.points[at + 1:editor.count + 1], editor.points[at:editor.count])
            editor.points[at] = ViewWorld(view, mouse)
            editor.count += 1
            editor.grabbed, editor.selected = at, at
            changed = true
        }
    } else if kit.MousePressed(&ctx.input, .RIGHT) && picked >= 0 {
        copy(editor.points[picked:editor.count - 1], editor.points[picked + 1:editor.count])
        editor.count -= 1
        editor.selected = -1
        changed = true
    }
    return
}

OutlineEditorDraw :: proc(ctx: ^kit.Context, editor: ^OutlineEditor, view: View, color: kit.Color) {
    for i in 0 ..< editor.count {
        a: kit.Vec2 = ViewScreen(view, editor.points[i])
        if editor.count > 1 {
            kit.DrawLine(ctx, a, ViewScreen(view, editor.points[(i + 1) % editor.count]), 2, color)
        }
    }
    for i in 0 ..< editor.count {
        a: kit.Vec2 = ViewScreen(view, editor.points[i])
        kit.DrawCircle(ctx, a, 5, kit.WHITE)
        kit.DrawCircleOutline(ctx, a, 5, 2 if i == editor.selected else 1, color)
    }
}

// The editor that owns the point nearest to a screen position (within the grab distance), -1 for none: with several outlines a press on a point of another one
// selects that outline first
OutlinesPick :: proc(editors: []OutlineEditor, view: View, screen: kit.Vec2) -> int {
    best: int = -1
    best_distance: f32 = OUTLINE_GRAB * OUTLINE_GRAB
    for &editor, i in editors {
        for k in 0 ..< editor.count {
            d: kit.Vec2 = ViewScreen(view, editor.points[k]) - screen
            if d.x * d.x + d.y * d.y <= best_distance {
                best_distance = d.x * d.x + d.y * d.y
                best = i
            }
        }
    }
    return best
}

// The convex hull of the outline (counter clockwise seen from above): a baker's `Obstruction` outline must be convex, the editor lets the user draw anything.
// Gives how many points were written to `out` (at least as long as `points`).
OutlineHull :: proc(points: []Vec2, out: []Vec2) -> int {
    if len(points) < 3 {
        copy(out, points)
        return len(points)
    }
    // Andrew's monotone chain on a sorted copy that lives in `out`'s tail; sorting needs a scratch, so the points are insertion sorted into `out` (outlines are short)
    assert(len(out) >= 2 * len(points) + 2)
    sorted: []Vec2 = out[len(points) + 2:][:len(points)]
    copy(sorted, points)
    for i in 1 ..< len(sorted) {
        v: Vec2 = sorted[i]
        j: int = i
        for j > 0 && (sorted[j - 1].x > v.x || (sorted[j - 1].x == v.x && sorted[j - 1].y > v.y)) {
            sorted[j] = sorted[j - 1]
            j -= 1
        }
        sorted[j] = v
    }
    cross :: proc(o, a, b: Vec2) -> f32 {
        return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    n: int = 0
    for p in sorted {
        for n >= 2 && cross(out[n - 2], out[n - 1], p) <= 0 {
            n -= 1
        }
        out[n] = p
        n += 1
    }
    lower: int = n + 1
    for i := len(sorted) - 2; i >= 0; i -= 1 {
        for n >= lower && cross(out[n - 2], out[n - 1], sorted[i]) <= 0 {
            n -= 1
        }
        out[n] = sorted[i]
        n += 1
    }
    return n - 1
}

// The joints (NavigationLink) as arrows from the start to the end of each direction, with a dot on the start. One line per definition when it is bidirectional.
DrawJoints :: proc(ctx: ^kit.Context, mesh: ^nav.NavMesh, view: View, color: kit.Color = {120, 60, 200, 255}) {
    for k in 0 ..< mesh.joint_count {
        joint: nav.Joint = mesh.joints[k]
        a: kit.Vec2 = ViewScreen(view, {joint.from.x, joint.from.z})
        b: kit.Vec2 = ViewScreen(view, {joint.to.x, joint.to.z})
        kit.DrawLine(ctx, a, b, 2, color)
        kit.DrawCircle(ctx, a, 4, color)
        // the arrow head
        d: kit.Vec2 = b - a
        length: f32 = math.sqrt(d.x * d.x + d.y * d.y)
        if length > 1 {
            d /= length
            n: kit.Vec2 = {-d.y, d.x}
            kit.DrawTriangle(ctx, b, b - d * 10 + n * 5, b - d * 10 - n * 5, color)
        }
    }
}

// ------------------------------------------------------------------------------------------------------------------------
// The height gizmo: a handle that stands over an anchor point and is dragged up and down on the screen (the top view has no third axis, so a metre is a fixed
// number of pixels). Godot's obstacle gizmo has the same handle for the height of the obstacle.

HeightGizmo :: struct {
    value:     f32, // metres
    min_value: f32,
    max_value: f32,
    grabbed:   bool,
}

HEIGHT_GIZMO_PIXELS :: f32(24) // per metre
HEIGHT_GIZMO_GRAB :: f32(10)   // pixels

HeightGizmoMake :: proc(value, min_value, max_value: f32) -> HeightGizmo {
    return HeightGizmo{value = clamp(value, min_value, max_value), min_value = min_value, max_value = max_value}
}

// Where the handle is drawn for an anchor
HeightGizmoHandle :: proc(gizmo: HeightGizmo, anchor: kit.Vec2) -> kit.Vec2 {
    return {anchor.x, anchor.y - gizmo.value * HEIGHT_GIZMO_PIXELS}
}

// The value a mouse position gives: up is taller, clamped to the range
HeightGizmoValueAt :: proc(gizmo: HeightGizmo, anchor, mouse: kit.Vec2) -> f32 {
    return clamp((anchor.y - mouse.y) / HEIGHT_GIZMO_PIXELS, gizmo.min_value, gizmo.max_value)
}

// One frame: a press on the handle grabs it, while the button is down the value follows the mouse. True when the value changed. `ctx.ui_hover` blocks the grab.
HeightGizmoUpdate :: proc(ctx: ^kit.Context, gizmo: ^HeightGizmo, anchor: kit.Vec2) -> (changed: bool) {
    mouse: kit.Vec2 = ctx.input.mouse_position
    if !gizmo.grabbed {
        handle: kit.Vec2 = HeightGizmoHandle(gizmo^, anchor)
        d: kit.Vec2 = handle - mouse
        if kit.MousePressed(&ctx.input) && !ctx.ui_hover && d.x * d.x + d.y * d.y <= HEIGHT_GIZMO_GRAB * HEIGHT_GIZMO_GRAB {
            gizmo.grabbed = true
        }
        return false
    }
    if !kit.MouseDown(&ctx.input) {
        gizmo.grabbed = false
        return false
    }
    value: f32 = HeightGizmoValueAt(gizmo^, anchor, mouse)
    if value != gizmo.value {
        gizmo.value = value
        changed = true
    }
    return
}

HeightGizmoDraw :: proc(ctx: ^kit.Context, gizmo: HeightGizmo, anchor: kit.Vec2, color: kit.Color) {
    handle: kit.Vec2 = HeightGizmoHandle(gizmo, anchor)
    kit.DrawLine(ctx, anchor, handle, 2, color)
    kit.DrawCircle(ctx, anchor, 3, color)
    kit.DrawCircle(ctx, handle, 6, kit.WHITE)
    kit.DrawCircleOutline(ctx, handle, 6, 2 if gizmo.grabbed else 1, color)
}

package navmesh_kit

import "core:math"
import kit "../../../demo_kit"
import nav ".."

// A small 3D view of the mesh drawn with the 2D lines of the demo kit (the kit has no 3D, and this stays framework agnostic): wireframe polygons, boxes and
// prisms for obstacles, the joints and a path, seen from an orbit camera. The top view of `View` shows where things are, this one how high: the height of an
// obstacle, a ladder between two floors. A line with an end behind the camera is left out (no clipping), so keep the camera outside of the level.

Vec3 :: [3]f32

OrbitView :: struct {
    rect:     kit.Rect, // where the picture is drawn
    target:   Vec3,     // the point it looks at
    yaw:      f32,      // radians round the y axis
    pitch:    f32,      // radians above the ground, kept in (-1.5, 1.5)
    distance: f32,      // metres from the target
    fov:      f32,      // vertical field of view in radians
}

OrbitViewMake :: proc(rect: kit.Rect, target: Vec3, distance: f32) -> OrbitView {
    return OrbitView{rect = rect, target = target, yaw = 0.6, pitch = 0.7, distance = distance, fov = 0.9}
}

// Turn the camera by a mouse movement in pixels (drag right turns it round the target, drag down looks from higher up)
OrbitViewRotate :: proc(view: ^OrbitView, delta: kit.Vec2) {
    view.yaw -= delta.x * 0.01
    view.pitch = clamp(view.pitch + delta.y * 0.01, -1.5, 1.5)
}

orbitBasis :: proc(view: OrbitView) -> (eye, right, up, forward: Vec3) {
    horizontal: f32 = math.cos(view.pitch)
    offset: Vec3 = {horizontal * math.sin(view.yaw), math.sin(view.pitch), horizontal * math.cos(view.yaw)}
    eye = view.target + offset * view.distance
    forward = -offset
    // right = forward x world up
    right = {forward.y * 0 - forward.z * 1, forward.z * 0 - forward.x * 0, forward.x * 1 - forward.y * 0}
    right = right / math.sqrt(right.x * right.x + right.y * right.y + right.z * right.z)
    up = {right.y * forward.z - right.z * forward.y, right.z * forward.x - right.x * forward.z, right.x * forward.y - right.y * forward.x}
    return
}

// A world point on the screen of the view; false when it is behind the camera
OrbitProject :: proc(view: OrbitView, point: Vec3) -> (screen: kit.Vec2, ok: bool) {
    eye, right, up, forward := orbitBasis(view)
    rel: Vec3 = point - eye
    depth: f32 = rel.x * forward.x + rel.y * forward.y + rel.z * forward.z
    if depth < 0.1 {
        return {}, false
    }
    focal: f32 = view.rect[3] * 0.5 / math.tan(view.fov * 0.5)
    x: f32 = rel.x * right.x + rel.y * right.y + rel.z * right.z
    y: f32 = rel.x * up.x + rel.y * up.y + rel.z * up.z
    return {view.rect.x + view.rect[2] * 0.5 + x / depth * focal, view.rect.y + view.rect[3] * 0.5 - y / depth * focal}, true
}

drawLine3 :: proc(ctx: ^kit.Context, view: OrbitView, a, b: Vec3, thickness: f32, color: kit.Color) {
    sa, ok_a := OrbitProject(view, a)
    sb, ok_b := OrbitProject(view, b)
    if ok_a && ok_b {
        kit.DrawLine(ctx, sa, sb, thickness, color)
    }
}

// The edges of every polygon (each shared edge once; the borders thicker)
DrawNavMesh3D :: proc(ctx: ^kit.Context, mesh: ^nav.NavMesh, view: OrbitView, colors: GizmoColors = GIZMO_COLORS) {
    for p in 0 ..< mesh.polygon_count {
        for e in 0 ..< int(mesh.polygons[p].count) {
            neighbour: int = nav.NavMeshNeighbour(mesh, p, e)
            if neighbour != nav.NONE && neighbour < p {
                continue
            }
            a, b: Vec3 = nav.NavMeshEdge(mesh, p, e)
            border: bool = neighbour == nav.NONE
            drawLine3(ctx, view, a, b, 2 if border else 1, colors.border if border else colors.edge)
        }
    }
}

// A box as its twelve edges
DrawBox3D :: proc(ctx: ^kit.Context, view: OrbitView, low, high: Vec3, color: kit.Color) {
    c: [8]Vec3
    for i in 0 ..< 8 {
        c[i] = {high.x if i & 1 != 0 else low.x, high.y if i & 2 != 0 else low.y, high.z if i & 4 != 0 else low.z}
    }
    edges: [12][2]int = {{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}
    for e in edges {
        drawLine3(ctx, view, c[e[0]], c[e[1]], 1, color)
    }
}

// A polygon outline (x, z) lifted to `bottom` and `top`, joined by posts: the shape of an obstacle
DrawPrism3D :: proc(ctx: ^kit.Context, view: OrbitView, outline: []Vec2, bottom, top: f32, color: kit.Color) {
    n: int = len(outline)
    for i in 0 ..< n {
        a: Vec2 = outline[i]
        b: Vec2 = outline[(i + 1) % n]
        drawLine3(ctx, view, {a.x, bottom, a.y}, {b.x, bottom, b.y}, 1, color)
        drawLine3(ctx, view, {a.x, top, a.y}, {b.x, top, b.y}, 2, color)
        drawLine3(ctx, view, {a.x, bottom, a.y}, {a.x, top, a.y}, 1, color)
    }
}

DrawPath3D :: proc(ctx: ^kit.Context, path: [][3]f32, view: OrbitView, color: kit.Color = GIZMO_COLORS.path) {
    for i in 0 ..< len(path) {
        if i + 1 < len(path) {
            drawLine3(ctx, view, path[i] + {0, 0.05, 0}, path[i + 1] + {0, 0.05, 0}, 3, color)
        }
        if at, ok := OrbitProject(view, path[i] + {0, 0.05, 0}); ok {
            kit.DrawCircle(ctx, at, 3, color)
        }
    }
}

// The joints as lines between their ends with a post at the start
DrawJoints3D :: proc(ctx: ^kit.Context, mesh: ^nav.NavMesh, view: OrbitView, color: kit.Color = {120, 60, 200, 255}) {
    for k in 0 ..< mesh.joint_count {
        joint: nav.Joint = mesh.joints[k]
        drawLine3(ctx, view, joint.from, joint.to, 2, color)
        if at, ok := OrbitProject(view, joint.from); ok {
            kit.DrawCircle(ctx, at, 4, color)
        }
    }
}

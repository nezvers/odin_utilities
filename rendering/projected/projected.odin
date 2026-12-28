package render_projected

// A draw list of screen space shapes for the frameworks to draw: every call projects with the view of `Begin` at once and stores flat lit triangles, lines,
// points and labels in storage the caller gave (nothing allocates). A frame ends with `Sort`, then the glue of a framework (`projected/kit`) draws the
// triangles far to near (painter's algorithm), and the lines, points and labels over them. The GPU fills the triangles, so thousands of boxes cost little.
// Big flat faces are cut into smaller triangles near the eye, so the sorting by depth keeps a floor behind the things that stand on it.
// Limits: no transparency sorting, no per pixel depth (a long triangle that pierces another is drawn wrong), flat shading with one sun.
// A list with `overlays` storage (`ListOverlays`) keeps its lines and points in world space instead, for a GPU drawer that has a depth buffer of the
// scene (rendering/shaders overlay.glsl: hidden, dimmed or dashed behind it, as the official Box3D samples draw them). Labels keep their world
// anchor too, so a GPU drawer can draw them with a halo (`ListText`, world_text.odin).

import "core:fmt"
import "core:math"
import rcam "../camera"

Vec2 :: [2]f32
Vec3 :: [3]f32
Color :: [4]f32

LABEL_LENGTH :: 64

// What projects: the eye, the screen directions and the lens. `forward` looks from the eye into the scene, so depth is the distance in front of the eye.
View :: struct {
    eye, forward, right, up: Vec3,
    focal: f32,             // pixels per unit of x / depth at depth 1
    near:  f32,
    far:   f32,             // the depth that the sort resolves up to
    size:  Vec2,            // the screen in pixels
}

// The view of an orbit camera of `rendering/camera` for a screen of `size`
ViewFromCamera :: proc "contextless" (camera: rcam.Camera, size: Vec2, near: f32 = 0.1, far: f32 = 2000) -> View {
    basis: rcam.Basis = rcam.CameraBasis(camera)
    return {
        eye = basis.eye, forward = basis.forward, right = basis.right, up = basis.up,
        focal = rcam.CameraFocal(camera, size), near = near, far = far, size = size,
    }
}

Tri :: struct {
    a, b, c: Vec2,          // pixels
    depth:   f32,           // distance in front of the eye
    color:   [4]u8,
}

Segment :: struct {
    a, b:      Vec2,
    depth:     f32,
    thickness: f32,
    color:     [4]u8,
}

Dot :: struct {
    position: Vec2,
    depth:    f32,
    size:     f32,
    color:    [4]u8,
}

Label :: struct {
    position: Vec2,
    anchor:   Vec3,           // the point of the world it names (a GPU drawer places it there, `ListText`)
    text:     [LABEL_LENGTH]u8,
    length:   int,
    color:    [4]u8,
}

// The size of a line or a point: pixels on the screen or units of the world (thinner with the distance)
OverlayUnit :: enum u8 { Pixels, World }

// What a line or a point does where the scene is nearer: not drawn, drawn at a quarter, or dashed (a point dims)
OverlayOcclusion :: enum u8 { Hide, Dim, Dashed }

// A line or a point in world space, the instance of rendering/shaders overlay.glsl (64 bytes, four vec4): `a` the point A and the thickness or
// size in `unit`, `b` the point B and 1 for a point, the colour premultiplied by its alpha, `flags` x the unit, y the occlusion
Overlay :: struct {
    a:     [4]f32,
    b:     [4]f32,
    color: [4]f32,
    flags: [4]f32,
}

// The storage is the caller's: `ListInit` slices it, the counts say what a frame filled. What did not fit is counted in `dropped`.
List :: struct {
    view:    View,
    active:  bool,          // false between `ListDisable` and the next `Begin`: every call does nothing
    light:   Vec3,          // direction to the sun
    tris:    []Tri,
    lines:   []Segment,
    dots:    []Dot,
    labels:  []Label,
    overlays: []Overlay,    // given: lines and points stay in world space here (`ListOverlays`)
    world:   bool,          // lines and points go to `overlays`
    text_gpu: bool,         // labels are drawn by a GPU drawer (world_text.odin), not by `projected/kit`
    tri_count, line_count, dot_count, label_count, overlay_count: int,
    dropped: int,
    order:   []u32,         // the triangles far first (`Sort`)
    keys:    []u32,
    scratch: []u32,
}

// `sort` holds the three arrays of `Sort` and needs 3 * len(tris) entries
ListInit :: proc(list: ^List, tris: []Tri, lines: []Segment, dots: []Dot, labels: []Label, sort: []u32) {
    assert(len(sort) >= 3 * len(tris), "sort storage needs 3 entries per triangle")
    n: int = len(tris)
    list^ = {tris = tris, lines = lines, dots = dots, labels = labels, order = sort[:n], keys = sort[n:2 * n], scratch = sort[2 * n:3 * n]}
}

// Starts a frame with the view: the counts go back to zero
Begin :: proc(list: ^List, view: View) {
    list.view = view
    list.active = true
    list.tri_count, list.line_count, list.dot_count, list.label_count, list.overlay_count, list.dropped = 0, 0, 0, 0, 0, 0
    list.light = normalize({0.45, 0.8, 0.35})
}

// Lines and points of the next frames go to `overlays` in world space (`on` true; the storage stays when it is switched off), for a drawer with a
// depth buffer of the scene; nil storage switches it off
ListOverlays :: proc(list: ^List, overlays: []Overlay, on: bool) {
    if overlays != nil { list.overlays = overlays }
    list.world = on && len(list.overlays) > 0
}

// A line or point in world space into `overlays` (counted in `dropped` when there is no room)
@(private = "file")
overlayAdd :: proc(list: ^List, a, b: Vec3, size: f32, color: Color, point: bool, unit: OverlayUnit, occlusion: OverlayOcclusion) {
    if list.overlay_count >= len(list.overlays) {
        list.dropped += 1
        return
    }
    list.overlays[list.overlay_count] = OverlayMake(a, b, size, color, point, unit, occlusion)
    list.overlay_count += 1
}

// One overlay instance, for a caller that keeps a set of its own (box3d draws its shape edges at another point of the frame than the lines)
OverlayMake :: proc "contextless" (a, b: Vec3, size: f32, color: Color, point: bool, unit: OverlayUnit, occlusion: OverlayOcclusion) -> Overlay {
    return {
        a = {a.x, a.y, a.z, size}, b = {b.x, b.y, b.z, 1 if point else 0},
        color = {color.r * color.a, color.g * color.a, color.b * color.a, color.a},
        flags = {f32(unit), f32(occlusion), 0, 0},
    }
}

// Calls do nothing until the next `Begin`
ListDisable :: proc(list: ^List) {
    list.active = false
}

ColorBytes :: proc "contextless" (color: Color) -> [4]u8 {
    return {u8(clamp(color.r, 0, 1) * 255 + 0.5), u8(clamp(color.g, 0, 1) * 255 + 0.5), u8(clamp(color.b, 0, 1) * 255 + 0.5), u8(clamp(color.a, 0, 1) * 255 + 0.5)}
}

// A point of the world in the frame of the view: x right, y up, z the depth in front of the eye
ViewPoint :: proc "contextless" (view: View, point: Vec3) -> Vec3 {
    d: Vec3 = point - view.eye
    return {dot(d, view.right), dot(d, view.up), dot(d, view.forward)}
}

// A point in the frame of the view to pixels (y down) and its depth
ViewToScreen :: proc "contextless" (view: View, point: Vec3) -> (screen: Vec2, depth: f32) {
    inverse: f32 = view.focal / max(point.z, 1e-4)
    return {view.size.x * 0.5 + point.x * inverse, view.size.y * 0.5 - point.y * inverse}, point.z
}

// ------------------------------------------------------------------------------------------------
// Triangles
// ------------------------------------------------------------------------------------------------

// One triangle with the shade of its normal. Corners are counter clockwise seen from the front. A triangle that is turned away is dropped
// unless `two_sided`. Not cut: TriangleSolid cuts big ones before it gets here.
@(private)
emitTriangle :: proc(list: ^List, a, b, c: Vec3, color: Color, two_sided: bool) {
    view: View = list.view
    normal: Vec3 = cross(b - a, c - a)
    length: f32 = math.sqrt(dot(normal, normal))
    if length < 1e-12 { return }
    normal /= length
    to_eye: Vec3 = view.eye - (a + b + c) / 3
    facing: f32 = dot(normal, to_eye)
    if facing < 0 {
        if !two_sided { return }
        normal = -normal
    }
    // flat shade: a sun, a fill from the eye and an ambient floor
    eye_direction: Vec3 = normalize(to_eye)
    shade: f32 = 0.32 + 0.62 * max(dot(normal, list.light), 0) + 0.18 * max(dot(normal, eye_direction), 0)
    lit: Color = {color.r * shade, color.g * shade, color.b * shade, color.a}

    points: [3]Vec3 = {ViewPoint(view, a), ViewPoint(view, b), ViewPoint(view, c)}
    inside: [3]bool
    count: int
    for i in 0 ..< 3 {
        inside[i] = points[i].z > view.near
        count += int(inside[i])
    }
    if count == 0 { return }
    if count == 3 {
        emitProjected(list, points[0], points[1], points[2], lit)
        return
    }
    // clip against the near plane: a polygon of 3 or 4 corners
    corners: [4]Vec3
    n: int
    for i in 0 ..< 3 {
        p: Vec3 = points[i]
        q: Vec3 = points[(i + 1) % 3]
        if inside[i] {
            corners[n] = p
            n += 1
        }
        if inside[i] != inside[(i + 1) % 3] {
            t: f32 = (view.near - p.z) / (q.z - p.z)
            corners[n] = p + (q - p) * t
            corners[n].z = view.near
            n += 1
        }
    }
    if n >= 3 { emitProjected(list, corners[0], corners[1], corners[2], lit) }
    if n == 4 { emitProjected(list, corners[0], corners[2], corners[3], lit) }
}

@(private)
emitProjected :: proc(list: ^List, va, vb, vc: Vec3, color: Color) {
    if list.tri_count >= len(list.tris) {
        list.dropped += 1
        return
    }
    a, da := ViewToScreen(list.view, va)
    b, db := ViewToScreen(list.view, vb)
    c, dc := ViewToScreen(list.view, vc)
    // outside of the screen on one side
    w: f32 = list.view.size.x
    h: f32 = list.view.size.y
    if (a.x < 0 && b.x < 0 && c.x < 0) || (a.x > w && b.x > w && c.x > w) || (a.y < 0 && b.y < 0 && c.y < 0) || (a.y > h && b.y > h && c.y > h) { return }
    list.tris[list.tri_count] = {a, b, c, (da + db + dc) / 3, ColorBytes(color)}
    list.tri_count += 1
}

// A triangle of the world, cut into pieces when it is long compared to its distance from the eye (a floor must not be sorted as one piece)
TriangleSolid :: proc(list: ^List, a, b, c: Vec3, color: Color, two_sided: bool = false) {
    if !list.active { return }
    center: Vec3 = (a + b + c) / 3
    to_center: Vec3 = center - list.view.eye
    distance: f32 = math.sqrt(dot(to_center, to_center))
    limit: f32 = clamp(distance * 0.3, 1.5, 12)
    subdivide(list, a, b, c, color, two_sided, limit * limit, 0)
}

@(private)
subdivide :: proc(list: ^List, a, b, c: Vec3, color: Color, two_sided: bool, limit_squared: f32, depth: int) {
    ab: f32 = dot(b - a, b - a)
    bc: f32 = dot(c - b, c - b)
    ca: f32 = dot(a - c, a - c)
    longest: f32 = max(ab, bc, ca)
    if longest <= limit_squared || depth >= 7 {
        emitTriangle(list, a, b, c, color, two_sided)
        return
    }
    // split the longest edge
    if ab == longest {
        m: Vec3 = (a + b) * 0.5
        subdivide(list, a, m, c, color, two_sided, limit_squared, depth + 1)
        subdivide(list, m, b, c, color, two_sided, limit_squared, depth + 1)
    } else if bc == longest {
        m: Vec3 = (b + c) * 0.5
        subdivide(list, a, b, m, color, two_sided, limit_squared, depth + 1)
        subdivide(list, a, m, c, color, two_sided, limit_squared, depth + 1)
    } else {
        m: Vec3 = (c + a) * 0.5
        subdivide(list, a, b, m, color, two_sided, limit_squared, depth + 1)
        subdivide(list, m, b, c, color, two_sided, limit_squared, depth + 1)
    }
}

QuadSolid :: proc(list: ^List, a, b, c, d: Vec3, color: Color, two_sided: bool = false) {
    TriangleSolid(list, a, b, c, color, two_sided)
    TriangleSolid(list, a, c, d, color, two_sided)
}

// ------------------------------------------------------------------------------------------------
// Overlay: lines, points, labels
// ------------------------------------------------------------------------------------------------

// A line `thickness` pixels wide; hidden behind the scene when the list keeps overlays (`LineEx` chooses)
Line :: proc(list: ^List, a, b: Vec3, color: Color, thickness: f32 = LINE_THICKNESS) {
    LineEx(list, a, b, color, thickness, .Pixels, .Hide)
}

// A line of `thickness` in `unit`, which does `occlusion` behind the scene; on the screen (no overlays) it is drawn over everything, a world
// thickness turned into pixels at the middle of the line
LineEx :: proc(list: ^List, a, b: Vec3, color: Color, thickness: f32, unit: OverlayUnit, occlusion: OverlayOcclusion) {
    if !list.active { return }
    if list.world {
        overlayAdd(list, a, b, thickness, color, false, unit, occlusion)
        return
    }
    view: View = list.view
    va: Vec3 = ViewPoint(view, a)
    vb: Vec3 = ViewPoint(view, b)
    in_a: bool = va.z > view.near
    in_b: bool = vb.z > view.near
    if !in_a && !in_b { return }
    if !in_a {
        t: f32 = (view.near - va.z) / (vb.z - va.z)
        va = va + (vb - va) * t
        va.z = view.near
    } else if !in_b {
        t: f32 = (view.near - vb.z) / (va.z - vb.z)
        vb = vb + (va - vb) * t
        vb.z = view.near
    }
    if list.line_count >= len(list.lines) {
        list.dropped += 1
        return
    }
    sa, da := ViewToScreen(view, va)
    sb, db := ViewToScreen(view, vb)
    w: f32 = view.size.x
    h: f32 = view.size.y
    if (sa.x < 0 && sb.x < 0) || (sa.x > w && sb.x > w) || (sa.y < 0 && sb.y < 0) || (sa.y > h && sb.y > h) { return }
    pixels: f32 = thickness if unit == .Pixels else thickness * view.focal / ((va.z + vb.z) * 0.5)
    list.lines[list.line_count] = {sa, sb, (da + db) * 0.5, pixels, ColorBytes(color)}
    list.line_count += 1
}

// `size` is the diameter in pixels
Point :: proc(list: ^List, p: Vec3, size: f32, color: Color) {
    PointEx(list, p, size, color, .Pixels, .Dim)
}

// A point of diameter `size` in `unit`, which does `occlusion` behind the scene (dashed dims); on the screen it is drawn over everything
PointEx :: proc(list: ^List, p: Vec3, size: f32, color: Color, unit: OverlayUnit, occlusion: OverlayOcclusion) {
    if !list.active { return }
    if list.world {
        overlayAdd(list, p, p, size, color, true, unit, occlusion)
        return
    }
    v: Vec3 = ViewPoint(list.view, p)
    if v.z <= list.view.near { return }
    if list.dot_count >= len(list.dots) {
        list.dropped += 1
        return
    }
    s, d := ViewToScreen(list.view, v)
    pixels: f32 = size if unit == .Pixels else size * list.view.focal / v.z
    list.dots[list.dot_count] = {s, d, pixels, ColorBytes(color)}
    list.dot_count += 1
}

// Text at a point of the world (cut at LABEL_LENGTH bytes)
Text3D :: proc(list: ^List, point: Vec3, color: Color, format: string, args: ..any) {
    if !list.active || list.label_count >= len(list.labels) { return }
    v: Vec3 = ViewPoint(list.view, point)
    if v.z <= list.view.near { return }
    s, _ := ViewToScreen(list.view, v)
    label: ^Label = &list.labels[list.label_count]
    text: string = fmt.bprintf(label.text[:], format, ..args)
    label.length = len(text)
    label.position = s
    label.anchor = point
    label.color = ColorBytes(color)
    list.label_count += 1
}

LINE_THICKNESS :: 1.5        // pixels, DEFAULT_LINE_THICKNESS_PX of the Box3D samples
ARROW_HEAD_FRACTION :: 0.15  // the head's length over the shaft's, DEFAULT_ARROW_HEAD_FRAC

Arrow :: proc(list: ^List, a, b: Vec3, color: Color) {
    ArrowEx(list, a, b, color, LINE_THICKNESS, .Pixels, .Hide, ARROW_HEAD_FRACTION)
}

// A shaft from `a` to `b` and two head strokes at `b`, `head_fraction` of the shaft long and half that apart, in one plane (DrawArrowEx of the
// Box3D samples: the plane is the one of `ArrowSide`, so the head looks the same as there)
ArrowEx :: proc(list: ^List, a, b: Vec3, color: Color, thickness: f32, unit: OverlayUnit, occlusion: OverlayOcclusion, head_fraction: f32) {
    LineEx(list, a, b, color, thickness, unit, occlusion)
    shaft: Vec3 = b - a
    size: f32 = math.sqrt(dot(shaft, shaft))
    if size < 1e-6 { return }
    direction: Vec3 = shaft / size
    head: f32 = size * head_fraction
    back: Vec3 = -direction * head
    side: Vec3 = ArrowSide(direction) * (head * 0.5)
    LineEx(list, b, b + back + side, color, thickness, unit, occlusion)
    LineEx(list, b, b + back - side, color, thickness, unit, occlusion)
}

// b3Perp of Box3D: a unit vector at a right angle to the unit vector `v`, the same one Box3D picks
ArrowSide :: proc "contextless" (v: Vec3) -> Vec3 {
    p: Vec3 = {v.y, -v.x, 0} if v.x < -0.5 || 0.5 < v.x else {0, v.z, -v.y}
    return normalize(p)
}

Cross :: proc(list: ^List, center: Vec3, size: f32, color: Color) {
    CrossEx(list, center, size, color, LINE_THICKNESS, .Pixels, .Hide)
}

// Three lines through `center` along the axes, `size` long each
CrossEx :: proc(list: ^List, center: Vec3, size: f32, color: Color, thickness: f32, unit: OverlayUnit, occlusion: OverlayOcclusion) {
    h: f32 = size * 0.5
    LineEx(list, center - {h, 0, 0}, center + {h, 0, 0}, color, thickness, unit, occlusion)
    LineEx(list, center - {0, h, 0}, center + {0, h, 0}, color, thickness, unit, occlusion)
    LineEx(list, center - {0, 0, h}, center + {0, 0, h}, color, thickness, unit, occlusion)
}

Aabb :: proc(list: ^List, low, high: Vec3, color: Color) {
    AabbEx(list, low, high, color, LINE_THICKNESS, .Pixels, .Hide)
}

// The 12 edges of the box between `low` and `high`
AabbEx :: proc(list: ^List, low, high: Vec3, color: Color, thickness: f32, unit: OverlayUnit, occlusion: OverlayOcclusion) {
    c: [8]Vec3
    for i in 0 ..< 8 {
        c[i] = {high.x if i & 1 != 0 else low.x, high.y if i & 2 != 0 else low.y, high.z if i & 4 != 0 else low.z}
    }
    edges: [12][2]int = {{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}
    for e in edges { LineEx(list, c[e[0]], c[e[1]], color, thickness, unit, occlusion) }
}

// A square grid in the plane through `center`
Grid :: proc(list: ^List, center: Vec3, normal: Vec3, half_extent: f32, divisions: int, color: Color) {
    n: Vec3 = normalize(normal)
    u: Vec3 = Perpendicular(n)
    v: Vec3 = cross(n, u)
    for i in 0 ..= divisions {
        t: f32 = -half_extent + 2 * half_extent * f32(i) / f32(divisions)
        Line(list, center + u * t - v * half_extent, center + u * t + v * half_extent, color)
        Line(list, center + v * t - u * half_extent, center + v * t + u * half_extent, color)
    }
}

// A unit vector at a right angle to `v`
Perpendicular :: proc "contextless" (v: Vec3) -> Vec3 {
    if abs(v.x) < 0.7 {
        return normalize(cross(v, {1, 0, 0}))
    }
    return normalize(cross(v, {0, 1, 0}))
}

// ------------------------------------------------------------------------------------------------
// Sorting
// ------------------------------------------------------------------------------------------------

// Far to near order of the triangles in `order` (radix sort on the depth, 16 bits, two passes)
Sort :: proc(list: ^List) {
    count: int = list.tri_count
    if count == 0 { return }
    far: f32 = max(list.view.far, 1)
    for i in 0 ..< count {
        scaled: f32 = clamp(list.tris[i].depth / far, 0, 1)
        // a power curve keeps the resolution near the eye, where the pieces overlap most
        list.keys[i] = u32(math.sqrt(scaled) * 65535)
        list.order[i] = u32(i)
    }
    // two passes of 8 bits, descending
    counts: [256]int
    for pass in 0 ..< 2 {
        shift: u32 = u32(pass * 8)
        counts = {}
        for i in 0 ..< count { counts[255 - int((list.keys[list.order[i]] >> shift) & 255)] += 1 }
        sum: int
        for i in 0 ..< 256 {
            c: int = counts[i]
            counts[i] = sum
            sum += c
        }
        for i in 0 ..< count {
            key: int = 255 - int((list.keys[list.order[i]] >> shift) & 255)
            list.scratch[counts[key]] = list.order[i]
            counts[key] += 1
        }
        copy(list.order[:count], list.scratch[:count])
    }
}

@(private)
dot :: proc "contextless" (a, b: Vec3) -> f32 { return a.x * b.x + a.y * b.y + a.z * b.z }

@(private)
cross :: proc "contextless" (a, b: Vec3) -> Vec3 { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x} }

@(private)
normalize :: proc "contextless" (v: Vec3) -> Vec3 {
    length: f32 = math.sqrt(dot(v, v))
    return v / length if length > 1e-20 else {0, 1, 0}
}

package box3d_odin

// The 3D drawing of the samples, framework agnostic and software projected: every call projects with the camera of `DrawBegin` at once and stores
// flat lit screen space triangles, lines, points and labels in fixed arrays (nothing allocates). The list itself is `rendering/projected`; this file
// keeps the Box3D shapes (cube, sphere, capsule, hull ...) on top of it. A frame ends with `DrawSort`, then the glue of a framework (kit/) walks
// `draw_list` and draws the triangles far to near (painter's algorithm), then the lines, points and labels over them.
// The same procs and signatures as box3d/samples/gfx/draw.h, so a sample reads the same.

import "core:math"
import b3 "box3d"
import rp "../rendering/projected"

Vec4 :: [4]f32

MAX_TRIANGLES :: 1 << 18
MAX_LINES :: 1 << 16
MAX_POINTS :: 1 << 13
MAX_LABELS :: 256
MAX_EDGES :: 1 << 17       // shape edges of a frame (debug_draw.odin), in storage of their own: a GPU drawer draws them before the transparent shapes
LABEL_LENGTH :: rp.LABEL_LENGTH

DrawTri :: rp.Tri
DrawSegment :: rp.Segment
DrawDot :: rp.Dot
DrawLabel :: rp.Label
DrawList :: rp.List

draw_list: DrawList
// the camera of the frame (nil outside of DrawBegin / DrawBegin(nil)): shapes ask it for their size on the screen
draw_camera: ^Camera

@(private="file")
draw_tris: [MAX_TRIANGLES]rp.Tri
@(private="file")
draw_lines: [MAX_LINES]rp.Segment
@(private="file")
draw_dots: [MAX_POINTS]rp.Dot
@(private="file")
draw_labels: [MAX_LABELS]rp.Label
@(private="file")
draw_overlays: [MAX_LINES + MAX_POINTS]rp.Overlay
@(private="file")
draw_edges: [MAX_EDGES]rp.Overlay
@(private="file")
draw_sort: [3 * MAX_TRIANGLES]u32
@(private="file")
draw_edge_count: int

DrawBegin :: proc(camera: ^Camera) {
    if draw_list.tris == nil { rp.ListInit(&draw_list, draw_tris[:], draw_lines[:], draw_dots[:], draw_labels[:], draw_sort[:]) }
    draw_camera = camera
    draw_edge_count = 0
    if gpu_scene.enabled { GpuSceneClear() }
    if camera == nil {
        rp.ListDisable(&draw_list)
        return
    }
    // the view looks along minus `forward` of the camera (it points from the pivot to the eye)
    rp.Begin(&draw_list, {
        eye = camera.eye, forward = -camera.forward, right = camera.right, up = camera.up,
        focal = camera.focal, near = camera.near, far = camera.far, size = camera.size,
    })
    // a drawer that loaded its overlay program draws the lines and points in the scene, hidden or dimmed behind the shapes (GpuOverlays)
    rp.ListOverlays(&draw_list, draw_overlays[:], gpu_scene.enabled && gpu_overlays)
    // a drawer that loaded its text program draws the labels in the scene from their world anchors, as the official samples
    rp.ListText(&draw_list, gpu_scene.enabled && gpu_text)
}

// The lines and points of the frame in world space, for a GPU drawer (empty unless `gpu_overlays` is set)
GpuOverlays :: proc() -> []rp.Overlay {
    if !draw_list.world { return nil }
    return draw_list.overlays[:draw_list.overlay_count]
}

// The list whose labels a GPU drawer lays out (`rp.TextGlyphs`) when `gpu_text` is set
GpuTextList :: proc() -> ^rp.List {
    return &draw_list
}

MakeColor :: proc "contextless" (hex: b3.HexColor) -> Vec4 {
    v: u32 = u32(hex)
    return {f32((v >> 16) & 255) / 255, f32((v >> 8) & 255) / 255, f32(v & 255) / 255, 1}
}

MakeColorAlpha :: proc "contextless" (hex: b3.HexColor, alpha: f32) -> Vec4 {
    color: Vec4 = MakeColor(hex)
    color.a = alpha
    return color
}

// A triangle of the world, cut into pieces when it is long compared to its distance from the eye (a floor must not be sorted as one piece)
DrawTriangleSolid :: proc(a, b, c: Vec3, color: Vec4, two_sided: bool = false) {
    if gpu_scene.enabled {
        GpuAppendTriangle(a, b, c, color)
        return
    }
    rp.TriangleSolid(&draw_list, a, b, c, color, two_sided)
}

DrawQuadSolid :: proc(a, b, c, d: Vec3, color: Vec4, two_sided: bool = false) {
    if gpu_scene.enabled {
        GpuAppendTriangle(a, b, c, color)
        GpuAppendTriangle(a, c, d, color)
        return
    }
    rp.QuadSolid(&draw_list, a, b, c, d, color, two_sided)
}

// Transform of a point with the quaternion of Box3D (x, y, z, w)
@(private="file")
place :: proc "contextless" (transform: b3.Transform, point: Vec3) -> Vec3 {
    return b3.TransformPoint(transform, point)
}

// ------------------------------------------------------------------------------------------------
// Solid shapes
// ------------------------------------------------------------------------------------------------

// Cube: `scale` is the full side length per axis
DrawCube :: proc(transform: b3.Transform, scale: Vec3, color: Vec4) {
    if gpu_scene.enabled {
        GpuAppendCube(transform, scale, color)
        return
    }
    h: Vec3 = scale * 0.5
    p: [8]Vec3
    for i in 0 ..< 8 {
        corner: Vec3 = {h.x if i & 1 != 0 else -h.x, h.y if i & 2 != 0 else -h.y, h.z if i & 4 != 0 else -h.z}
        p[i] = place(transform, corner)
    }
    // x-, x+, y-, y+, z-, z+, each counter clockwise from outside
    DrawQuadSolid(p[0], p[4], p[6], p[2], color)
    DrawQuadSolid(p[1], p[3], p[7], p[5], color)
    DrawQuadSolid(p[0], p[1], p[5], p[4], color)
    DrawQuadSolid(p[2], p[6], p[7], p[3], color)
    DrawQuadSolid(p[0], p[2], p[3], p[1], color)
    DrawQuadSolid(p[4], p[5], p[7], p[6], color)
}

// Unit sphere mesh: latitude / longitude with the number of rings by the size on screen
SPHERE_MAX_RINGS :: 16
SPHERE_MAX_SLICES :: 24

@(private="file")
levelOfDetail :: proc(center: Vec3, radius: f32) -> (rings, slices: int) {
    camera: ^Camera = draw_camera
    distance: f32 = max(Vec3Length(center - camera.eye), 0.01)
    pixels: f32 = radius / distance * camera.focal
    switch {
    case pixels < 6: return 4, 6
    case pixels < 20: return 6, 10
    case pixels < 60: return 10, 16
    }
    return SPHERE_MAX_RINGS, SPHERE_MAX_SLICES
}

// A sphere (or the two halves of a capsule): `center_a` shifts the upper half (along `axis`), `center_b` the lower half
@(private="file")
drawRounded :: proc(transform: b3.Transform, center_a, center_b: Vec3, axis: Vec3, radius: f32, color: Vec4, rings: int, slices: int) {
    // rings: latitude steps per hemisphere. The poles lie on `axis`, the other two axes of the basis come from the transform
    basis_u: Vec3 = b3.RotateVector(transform.q, perpendicular(axis))
    basis_v: Vec3 = Vec3Cross(b3.RotateVector(transform.q, axis), basis_u)
    up: Vec3 = b3.RotateVector(transform.q, axis)
    pa: Vec3 = place(transform, center_a)
    pb: Vec3 = place(transform, center_b)
    ring_a: [SPHERE_MAX_SLICES]Vec3
    ring_b: [SPHERE_MAX_SLICES]Vec3
    previous_a: [SPHERE_MAX_SLICES]Vec3
    previous_b: [SPHERE_MAX_SLICES]Vec3
    for k in 0 ..= rings {
        latitude: f32 = math.PI * 0.5 * f32(k) / f32(rings)          // 0 at the equator, 90 degrees at the pole
        cl: f32 = math.cos(latitude)
        sl: f32 = math.sin(latitude)
        for s in 0 ..< slices {
            angle: f32 = 2 * math.PI * f32(s) / f32(slices)
            around: Vec3 = (basis_u * math.cos(angle) + basis_v * math.sin(angle)) * (radius * cl)
            ring_a[s] = pa + around + up * (radius * sl)
            ring_b[s] = pb + around - up * (radius * sl)
        }
        if k > 0 || true {
            for s in 0 ..< slices {
                t: int = (s + 1) % slices
                if k > 0 {
                    // the upper half: from the previous (lower latitude) ring to this one
                    DrawTriangleSolid(previous_a[s], previous_a[t], ring_a[t], color)
                    DrawTriangleSolid(previous_a[s], ring_a[t], ring_a[s], color)
                    DrawTriangleSolid(previous_b[s], ring_b[t], previous_b[t], color)
                    DrawTriangleSolid(previous_b[s], ring_b[s], ring_b[t], color)
                }
            }
        }
        previous_a = ring_a
        previous_b = ring_b
        if k == 0 {
            // the belt between the two equator rings: nothing for a sphere (the rings are the same), a cylinder for a capsule
            for s in 0 ..< slices {
                t: int = (s + 1) % slices
                DrawTriangleSolid(ring_a[s], ring_b[s], ring_b[t], color)
                DrawTriangleSolid(ring_a[s], ring_b[t], ring_a[t], color)
            }
        }
    }
}

@(private="file")
perpendicular :: proc "contextless" (v: Vec3) -> Vec3 {
    if abs(v.x) < 0.7 {
        return Vec3Normalize(Vec3Cross(v, {1, 0, 0}))
    }
    return Vec3Normalize(Vec3Cross(v, {0, 1, 0}))
}

DrawSphere :: proc(transform: b3.Transform, radius: f32, color: Vec4) {
    if gpu_scene.enabled {
        GpuAppendSphere(transform.p, transform.q, radius, color)
        return
    }
    rings, slices := levelOfDetail(transform.p, radius)
    drawRounded(transform, {}, {}, {0, 1, 0}, radius, color, rings, slices)
}

DrawSolidSphere :: proc(transform: b3.Transform, sphere: b3.Sphere, color: Vec4) {
    if gpu_scene.enabled {
        GpuAppendSphere(place(transform, sphere.center), transform.q, sphere.radius, color)
        return
    }
    rings, slices := levelOfDetail(place(transform, sphere.center), sphere.radius)
    drawRounded(transform, sphere.center, sphere.center, {0, 1, 0}, sphere.radius, color, rings, slices)
}

// A capsule between two points of the local frame
DrawSolidCapsule :: proc(transform: b3.Transform, capsule: b3.Capsule, color: Vec4) {
    if gpu_scene.enabled {
        span: Vec3 = capsule.center2 - capsule.center1
        length: f32 = Vec3Length(span)
        local_axis: Vec3 = span / length if length > 1e-6 else {1, 0, 0}
        q: b3.Quat = transform.q * GpuAxisRotation(local_axis)
        GpuAppendCapsule(place(transform, (capsule.center1 + capsule.center2) * 0.5), q, length * 0.5, capsule.radius, color)
        return
    }
    axis: Vec3 = Vec3Normalize(capsule.center2 - capsule.center1)
    if Vec3Length(axis) < 0.5 { axis = {0, 1, 0} }
    middle: Vec3 = (capsule.center1 + capsule.center2) * 0.5
    rings, slices := levelOfDetail(place(transform, middle), capsule.radius + Vec3Length(capsule.center2 - capsule.center1) * 0.5)
    drawRounded(transform, capsule.center2, capsule.center1, axis, capsule.radius, color, max(rings / 2, 2), slices)
}

// Capsule along the local x axis (DrawCapsule of the C++ draw API)
DrawCapsule :: proc(transform: b3.Transform, half_length: f32, radius: f32, color: Vec4) {
    DrawSolidCapsule(transform, {center1 = {-half_length, 0, 0}, center2 = {half_length, 0, 0}, radius = radius}, color)
}

DrawTriangle :: proc(transform: b3.Transform, a, b, c: Vec3, color: Vec4) {
    DrawTriangleSolid(place(transform, a), place(transform, b), place(transform, c), color, true)
}

// A big quad on the plane through `point`
DrawPlane :: proc(normal: Vec3, point: Vec3, color: Vec4) {
    n: Vec3 = Vec3Normalize(normal)
    u: Vec3 = perpendicular(n) * 50
    v: Vec3 = Vec3Cross(n, Vec3Normalize(u)) * 50
    DrawQuadSolid(point - u - v, point + u - v, point + u + v, point - u + v, color, true)
}

// ------------------------------------------------------------------------------------------------
// Overlay: lines, points, labels
// ------------------------------------------------------------------------------------------------

DrawLine :: proc(a, b: Vec3, color: Vec4) {
    rp.Line(&draw_list, a, b, color)
}

// The size of a line or point (OverlayThicknessUnit of the C++): `.Pixels` on the screen, `.World` metres that thin with the distance
OverlayUnit :: rp.OverlayUnit
// What a line or point does behind the scene (OverlayOcclusionMode): `.Hide`, `.Dim` (a quarter strong) or `.Dashed`
OverlayOcclusion :: rp.OverlayOcclusion

LINE_THICKNESS :: rp.LINE_THICKNESS
ARROW_HEAD_FRACTION :: rp.ARROW_HEAD_FRACTION

DrawLineEx :: proc(a, b: Vec3, color: Vec4, thickness: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Hide) {
    rp.LineEx(&draw_list, a, b, color, thickness, unit, occlusion)
}

// An edge of a shape (the overlay of gfx/edges.c): only where a drawer keeps overlays, since it must hide behind the scene; MAX_EDGES a frame.
// The colour is linear light: the official renderer draws the edges into its HDR target before the tone map (GpuEdges)
DrawEdge :: proc(a, b: Vec3, color: Vec4) {
    if !draw_list.world || !draw_list.active { return }
    if draw_edge_count >= MAX_EDGES {
        draw_list.dropped += 1
        return
    }
    draw_edges[draw_edge_count] = rp.OverlayMake(a, b, EDGE_THICKNESS, color, false, .Pixels, .Hide)
    draw_edge_count += 1
}

// The shape edges of the frame so far (a script asks whether the overlay drew any)
DrawEdgeCount :: proc() -> int {
    return draw_edge_count
}

// The shape edges of the frame for a GPU drawer, in linear light: into the float scene target after the opaque shapes, before the transparent
// ones (Box3D's debug shapes are opaque, so every edge is one of `gfx/edges.c`'s opaque arena); without the target, over the tone mapped scene
GpuEdges :: proc() -> []rp.Overlay {
    if !draw_list.world { return nil }
    return draw_edges[:draw_edge_count]
}

// Are edges drawn this frame: the debug draw asks once per shape instead of walking its edges for nothing
DrawEdgesOn :: proc() -> bool {
    return draw_list.world && draw_list.active && draw_edge_count < MAX_EDGES
}

// `size` is the diameter in pixels
DrawPoint :: proc(p: Vec3, size: f32, color: Vec4) {
    rp.Point(&draw_list, p, size, color)
}

// The argument order of the C++ (colour before size); dimmed behind the scene by default, as DrawPoint
DrawPointEx :: proc(p: Vec3, color: Vec4, size: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Dim) {
    rp.PointEx(&draw_list, p, size, color, unit, occlusion)
}

// Text at a point of the world
DrawString3D :: proc(point: Vec3, color: Vec4, format: string, args: ..any) {
    rp.Text3D(&draw_list, point, color, format, ..args)
}

DrawArrow :: proc(a, b: Vec3, color: Vec4) {
    rp.Arrow(&draw_list, a, b, color)
}

DrawArrowEx :: proc(a, b: Vec3, color: Vec4, thickness: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Hide, head_fraction: f32 = ARROW_HEAD_FRACTION) {
    rp.ArrowEx(&draw_list, a, b, color, thickness, unit, occlusion, head_fraction)
}

DrawCross :: proc(center: Vec3, size: f32, color: Vec4) {
    rp.Cross(&draw_list, center, size, color)
}

DrawCrossEx :: proc(center: Vec3, size: f32, color: Vec4, thickness: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Hide) {
    rp.CrossEx(&draw_list, center, size, color, thickness, unit, occlusion)
}

DrawAabb :: proc(low, high: Vec3, color: Vec4) {
    rp.Aabb(&draw_list, low, high, color)
}

DrawAabbEx :: proc(low, high: Vec3, color: Vec4, thickness: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Hide) {
    rp.AabbEx(&draw_list, low, high, color, thickness, unit, occlusion)
}

DrawBounds :: proc(bounds: b3.AABB, extension: f32, color: Vec4) {
    e: Vec3 = {extension, extension, extension}
    DrawAabb(bounds.lowerBound - e, bounds.upperBound + e, color)
}

DrawAxes :: proc(transform: b3.Transform, size: f32) {
    DrawAxesEx(transform, size, LINE_THICKNESS)
}

DrawAxesEx :: proc(transform: b3.Transform, size: f32, thickness: f32, unit: OverlayUnit = .Pixels, occlusion: OverlayOcclusion = .Hide) {
    o: Vec3 = transform.p
    DrawLineEx(o, o + b3.RotateVector(transform.q, {size, 0, 0}), MakeColor(.Red), thickness, unit, occlusion)
    DrawLineEx(o, o + b3.RotateVector(transform.q, {0, size, 0}), MakeColor(.Green), thickness, unit, occlusion)
    DrawLineEx(o, o + b3.RotateVector(transform.q, {0, 0, size}), MakeColor(.Blue), thickness, unit, occlusion)
}

// A square grid in the plane through `center`
DrawGrid :: proc(center: Vec3, normal: Vec3, half_extent: f32, divisions: int, color: Vec4) {
    n: Vec3 = Vec3Normalize(normal)
    u: Vec3 = perpendicular(n)
    v: Vec3 = Vec3Cross(n, u)
    for i in 0 ..= divisions {
        t: f32 = -half_extent + 2 * half_extent * f32(i) / f32(divisions)
        DrawLine(center + u * t - v * half_extent, center + u * t + v * half_extent, color)
        DrawLine(center + v * t - u * half_extent, center + v * t + u * half_extent, color)
    }
}

DrawGroundGrid :: proc(size: int) {
    DrawGrid({}, {0, 1, 0}, f32(size), size, {0.35, 0.35, 0.38, 0.6})
}

DrawWireSphere :: proc(transform: b3.Transform, sphere: b3.Sphere, segments: int, color: Vec4) {
    center: Vec3 = place(transform, sphere.center)
    // three great circles in the local axes
    axes: [3][2]Vec3 = {{{1, 0, 0}, {0, 1, 0}}, {{0, 1, 0}, {0, 0, 1}}, {{0, 0, 1}, {1, 0, 0}}}
    for pair in axes {
        u: Vec3 = b3.RotateVector(transform.q, pair[0])
        v: Vec3 = b3.RotateVector(transform.q, pair[1])
        previous: Vec3 = center + u * sphere.radius
        for i in 1 ..= segments {
            angle: f32 = 2 * math.PI * f32(i) / f32(segments)
            next: Vec3 = center + (u * math.cos(angle) + v * math.sin(angle)) * sphere.radius
            DrawLine(previous, next, color)
            previous = next
        }
    }
}

DrawWireCapsule :: proc(transform: b3.Transform, capsule: b3.Capsule, segments: int, color: Vec4) {
    DrawWireSphere(transform, {center = capsule.center1, radius = capsule.radius}, segments, color)
    DrawWireSphere(transform, {center = capsule.center2, radius = capsule.radius}, segments, color)
    axis: Vec3 = Vec3Normalize(capsule.center2 - capsule.center1)
    u: Vec3 = perpendicular(axis)
    v: Vec3 = Vec3Cross(axis, u)
    for offset in ([4]Vec3{u, -u, v, -v}) {
        DrawLine(place(transform, capsule.center1 + offset * capsule.radius), place(transform, capsule.center2 + offset * capsule.radius), color)
    }
}

// Far to near order of the triangles in draw_list.order
DrawSort :: proc() {
    if gpu_scene.enabled && draw_camera != nil { GpuSceneFinish(draw_camera.eye) }
    rp.Sort(&draw_list)
}

// Variants of the C++ draw API that only differ by the material (metallic, roughness, shadow casting): the same drawing with the basic parameters
DrawSphereEx :: proc(transform: b3.Transform, radius: f32, color: Vec4) {
    DrawSphere(transform, radius, color)
}

DrawCubeEx :: proc(transform: b3.Transform, scale: Vec3, color: Vec4) {
    DrawCube(transform, scale, color)
}

DrawCapsuleEx :: proc(transform: b3.Transform, half_length: f32, radius: f32, color: Vec4) {
    DrawCapsule(transform, half_length, radius, color)
}




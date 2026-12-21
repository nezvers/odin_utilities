package box3d_odin

// The 3D drawing of the samples, framework agnostic and software projected: every call projects with the camera of `DrawBegin` at once and stores
// flat lit screen space triangles, lines, points and labels in fixed arrays (nothing allocates). A frame ends with `DrawSort`, then the glue of a
// framework (kit/) walks `draw_list` and draws the triangles far to near (painter's algorithm), then the lines, points and labels over them.
// Big flat faces are cut into smaller triangles near the camera so the sorting by depth keeps a floor behind the things that stand on it.
// The same procs and signatures as box3d/samples/gfx/draw.h, so a sample reads the same.

import "core:fmt"
import "core:math"
import b3 "vendor:box3d"

Vec4 :: [4]f32

MAX_TRIANGLES :: 1 << 18
MAX_LINES :: 1 << 16
MAX_POINTS :: 1 << 13
MAX_LABELS :: 256
LABEL_LENGTH :: 64

DrawTri :: struct {
    a, b, c: Vec2,          // pixels
    depth: f32,             // distance in front of the eye
    color: [4]u8,
}

DrawSegment :: struct {
    a, b: Vec2,
    depth: f32,
    thickness: f32,
    color: [4]u8,
}

DrawDot :: struct {
    position: Vec2,
    depth: f32,
    size: f32,
    color: [4]u8,
}

DrawLabel :: struct {
    position: Vec2,
    text: [LABEL_LENGTH]u8,
    length: int,
    color: [4]u8,
}

DrawList :: struct {
    camera: ^Camera,
    tris: [MAX_TRIANGLES]DrawTri,
    tri_count: int,
    lines: [MAX_LINES]DrawSegment,
    line_count: int,
    dots: [MAX_POINTS]DrawDot,
    dot_count: int,
    labels: [MAX_LABELS]DrawLabel,
    label_count: int,
    // what did not fit
    dropped: int,
    // the order of the triangles, far first (DrawSort)
    order: [MAX_TRIANGLES]u32,
    keys: [MAX_TRIANGLES]u32,
    scratch: [MAX_TRIANGLES]u32,
    light: Vec3,
}

draw_list: DrawList

DrawBegin :: proc(camera: ^Camera) {
    draw_list.camera = camera
    draw_list.tri_count = 0
    draw_list.line_count = 0
    draw_list.dot_count = 0
    draw_list.label_count = 0
    draw_list.dropped = 0
    draw_list.light = Vec3Normalize({0.45, 0.8, 0.35})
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

@(private="file")
toBytes :: proc "contextless" (color: Vec4) -> [4]u8 {
    return {u8(clamp(color.r, 0, 1) * 255 + 0.5), u8(clamp(color.g, 0, 1) * 255 + 0.5), u8(clamp(color.b, 0, 1) * 255 + 0.5), u8(clamp(color.a, 0, 1) * 255 + 0.5)}
}

// ------------------------------------------------------------------------------------------------
// Triangles
// ------------------------------------------------------------------------------------------------

// One triangle with the shade of its normal. Corners are counter clockwise seen from the front. A triangle that is turned away is dropped
// unless `two_sided`. Not cut: DrawTriangleSolid cuts big ones before it gets here.
@(private="file")
emitTriangle :: proc(a, b, c: Vec3, color: Vec4, two_sided: bool) {
    list: ^DrawList = &draw_list
    camera: ^Camera = list.camera
    if camera == nil { return }
    normal: Vec3 = Vec3Cross(b - a, c - a)
    length: f32 = Vec3Length(normal)
    if length < 1e-12 { return }
    normal /= length
    to_eye: Vec3 = camera.eye - (a + b + c) / 3
    facing: f32 = Vec3Dot(normal, to_eye)
    if facing < 0 {
        if !two_sided { return }
        normal = -normal
    }
    // flat shade: a sun, a fill from the eye and an ambient floor
    eye_direction: Vec3 = Vec3Normalize(to_eye)
    shade: f32 = 0.32 + 0.62 * max(Vec3Dot(normal, list.light), 0) + 0.18 * max(Vec3Dot(normal, eye_direction), 0)
    lit: Vec4 = {color.r * shade, color.g * shade, color.b * shade, color.a}

    va: Vec3 = CameraToView(camera, a)
    vb: Vec3 = CameraToView(camera, b)
    vc: Vec3 = CameraToView(camera, c)
    near: f32 = camera.near
    // view space looks along minus z: a corner is in front when -z > near
    in_a: bool = -va.z > near
    in_b: bool = -vb.z > near
    in_c: bool = -vc.z > near
    count: int = int(in_a) + int(in_b) + int(in_c)
    if count == 0 { return }
    if count == 3 {
        emitProjected(va, vb, vc, lit)
        return
    }
    // clip against the near plane: a polygon of 3 or 4 corners
    corners: [4]Vec3
    n: int
    points: [3]Vec3 = {va, vb, vc}
    inside: [3]bool = {in_a, in_b, in_c}
    for i in 0 ..< 3 {
        p: Vec3 = points[i]
        q: Vec3 = points[(i + 1) % 3]
        if inside[i] {
            corners[n] = p
            n += 1
        }
        if inside[i] != inside[(i + 1) % 3] {
            t: f32 = (-near - p.z) / (q.z - p.z)
            corners[n] = p + (q - p) * t
            corners[n].z = -near
            n += 1
        }
    }
    if n >= 3 { emitProjected(corners[0], corners[1], corners[2], lit) }
    if n == 4 { emitProjected(corners[0], corners[2], corners[3], lit) }
}

@(private="file")
emitProjected :: proc(va, vb, vc: Vec3, color: Vec4) {
    list: ^DrawList = &draw_list
    camera: ^Camera = list.camera
    if list.tri_count >= MAX_TRIANGLES {
        list.dropped += 1
        return
    }
    a, da := CameraViewToScreen(camera, va)
    b, db := CameraViewToScreen(camera, vb)
    c, dc := CameraViewToScreen(camera, vc)
    // outside of the screen on one side
    w: f32 = camera.size.x
    h: f32 = camera.size.y
    if (a.x < 0 && b.x < 0 && c.x < 0) || (a.x > w && b.x > w && c.x > w) || (a.y < 0 && b.y < 0 && c.y < 0) || (a.y > h && b.y > h && c.y > h) { return }
    list.tris[list.tri_count] = {a, b, c, (da + db + dc) / 3, toBytes(color)}
    list.tri_count += 1
}

// A triangle of the world, cut into pieces when it is long compared to its distance from the eye (a floor must not be sorted as one piece)
DrawTriangleSolid :: proc(a, b, c: Vec3, color: Vec4, two_sided: bool = false) {
    camera: ^Camera = draw_list.camera
    if camera == nil { return }
    center: Vec3 = (a + b + c) / 3
    distance: f32 = Vec3Length(center - camera.eye)
    limit: f32 = clamp(distance * 0.3, 1.5, 12)
    subdivide(a, b, c, color, two_sided, limit * limit, 0)
}

@(private="file")
subdivide :: proc(a, b, c: Vec3, color: Vec4, two_sided: bool, limit_squared: f32, depth: int) {
    ab: f32 = Vec3Dot(b - a, b - a)
    bc: f32 = Vec3Dot(c - b, c - b)
    ca: f32 = Vec3Dot(a - c, a - c)
    longest: f32 = max(ab, bc, ca)
    if longest <= limit_squared || depth >= 7 {
        emitTriangle(a, b, c, color, two_sided)
        return
    }
    // split the longest edge
    if ab == longest {
        m: Vec3 = (a + b) * 0.5
        subdivide(a, m, c, color, two_sided, limit_squared, depth + 1)
        subdivide(m, b, c, color, two_sided, limit_squared, depth + 1)
    } else if bc == longest {
        m: Vec3 = (b + c) * 0.5
        subdivide(a, b, m, color, two_sided, limit_squared, depth + 1)
        subdivide(a, m, c, color, two_sided, limit_squared, depth + 1)
    } else {
        m: Vec3 = (c + a) * 0.5
        subdivide(a, b, m, color, two_sided, limit_squared, depth + 1)
        subdivide(m, b, c, color, two_sided, limit_squared, depth + 1)
    }
}

DrawQuadSolid :: proc(a, b, c, d: Vec3, color: Vec4, two_sided: bool = false) {
    DrawTriangleSolid(a, b, c, color, two_sided)
    DrawTriangleSolid(a, c, d, color, two_sided)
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
    camera: ^Camera = draw_list.camera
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
    rings, slices := levelOfDetail(transform.p, radius)
    drawRounded(transform, {}, {}, {0, 1, 0}, radius, color, rings, slices)
}

DrawSolidSphere :: proc(transform: b3.Transform, sphere: b3.Sphere, color: Vec4) {
    rings, slices := levelOfDetail(place(transform, sphere.center), sphere.radius)
    drawRounded(transform, sphere.center, sphere.center, {0, 1, 0}, sphere.radius, color, rings, slices)
}

// A capsule between two points of the local frame
DrawSolidCapsule :: proc(transform: b3.Transform, capsule: b3.Capsule, color: Vec4) {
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
    DrawLineEx(a, b, color, 1.5)
}

DrawLineEx :: proc(a, b: Vec3, color: Vec4, thickness: f32) {
    list: ^DrawList = &draw_list
    camera: ^Camera = list.camera
    if camera == nil { return }
    va: Vec3 = CameraToView(camera, a)
    vb: Vec3 = CameraToView(camera, b)
    near: f32 = camera.near
    in_a: bool = -va.z > near
    in_b: bool = -vb.z > near
    if !in_a && !in_b { return }
    if !in_a {
        t: f32 = (-near - va.z) / (vb.z - va.z)
        va = va + (vb - va) * t
        va.z = -near
    } else if !in_b {
        t: f32 = (-near - vb.z) / (va.z - vb.z)
        vb = vb + (va - vb) * t
        vb.z = -near
    }
    if list.line_count >= MAX_LINES {
        list.dropped += 1
        return
    }
    sa, da := CameraViewToScreen(camera, va)
    sb, db := CameraViewToScreen(camera, vb)
    w: f32 = camera.size.x
    h: f32 = camera.size.y
    if (sa.x < 0 && sb.x < 0) || (sa.x > w && sb.x > w) || (sa.y < 0 && sb.y < 0) || (sa.y > h && sb.y > h) { return }
    list.lines[list.line_count] = {sa, sb, (da + db) * 0.5, thickness, toBytes(color)}
    list.line_count += 1
}

// `size` is the diameter in pixels
DrawPoint :: proc(p: Vec3, size: f32, color: Vec4) {
    list: ^DrawList = &draw_list
    camera: ^Camera = list.camera
    if camera == nil { return }
    v: Vec3 = CameraToView(camera, p)
    if -v.z <= camera.near { return }
    if list.dot_count >= MAX_POINTS {
        list.dropped += 1
        return
    }
    s, d := CameraViewToScreen(camera, v)
    list.dots[list.dot_count] = {s, d, size, toBytes(color)}
    list.dot_count += 1
}

// Text at a point of the world
DrawString3D :: proc(point: Vec3, color: Vec4, format: string, args: ..any) {
    list: ^DrawList = &draw_list
    camera: ^Camera = list.camera
    if camera == nil || list.label_count >= MAX_LABELS { return }
    v: Vec3 = CameraToView(camera, point)
    if -v.z <= camera.near { return }
    s, _ := CameraViewToScreen(camera, v)
    label: ^DrawLabel = &list.labels[list.label_count]
    text: string = fmt.bprintf(label.text[:], format, ..args)
    label.length = len(text)
    label.position = s
    label.color = toBytes(color)
    list.label_count += 1
}

DrawArrow :: proc(a, b: Vec3, color: Vec4) {
    DrawLine(a, b, color)
    length: Vec3 = b - a
    size: f32 = Vec3Length(length)
    if size < 1e-6 { return }
    direction: Vec3 = length / size
    side: Vec3 = perpendicular(direction)
    other: Vec3 = Vec3Cross(direction, side)
    head: f32 = size * 0.15
    base: Vec3 = b - direction * head
    for offset in ([4]Vec3{side, -side, other, -other}) {
        DrawLine(b, base + offset * (head * 0.4), color)
    }
}

DrawCross :: proc(center: Vec3, size: f32, color: Vec4) {
    h: f32 = size * 0.5
    DrawLine(center - {h, 0, 0}, center + {h, 0, 0}, color)
    DrawLine(center - {0, h, 0}, center + {0, h, 0}, color)
    DrawLine(center - {0, 0, h}, center + {0, 0, h}, color)
}

DrawAabb :: proc(low, high: Vec3, color: Vec4) {
    c: [8]Vec3
    for i in 0 ..< 8 {
        c[i] = {high.x if i & 1 != 0 else low.x, high.y if i & 2 != 0 else low.y, high.z if i & 4 != 0 else low.z}
    }
    edges: [12][2]int = {{0, 1}, {2, 3}, {4, 5}, {6, 7}, {0, 2}, {1, 3}, {4, 6}, {5, 7}, {0, 4}, {1, 5}, {2, 6}, {3, 7}}
    for e in edges { DrawLine(c[e[0]], c[e[1]], color) }
}

DrawBounds :: proc(bounds: b3.AABB, extension: f32, color: Vec4) {
    e: Vec3 = {extension, extension, extension}
    DrawAabb(bounds.lowerBound - e, bounds.upperBound + e, color)
}

DrawAxes :: proc(transform: b3.Transform, size: f32) {
    o: Vec3 = transform.p
    DrawLine(o, o + b3.RotateVector(transform.q, {size, 0, 0}), MakeColor(.Red))
    DrawLine(o, o + b3.RotateVector(transform.q, {0, size, 0}), MakeColor(.Green))
    DrawLine(o, o + b3.RotateVector(transform.q, {0, 0, size}), MakeColor(.Blue))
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

// ------------------------------------------------------------------------------------------------
// Sorting
// ------------------------------------------------------------------------------------------------

// Far to near order of the triangles in draw_list.order (radix sort on the depth, 16 bits)
DrawSort :: proc() {
    list: ^DrawList = &draw_list
    count: int = list.tri_count
    if count == 0 { return }
    far: f32 = max(list.camera.far, 1)
    for i in 0 ..< count {
        // nearer is smaller; the key is reversed below so that far comes first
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

// Variants of the C++ draw API that only differ by the look (thickness unit, occlusion, material): the same drawing with the basic parameters
DrawArrowEx :: proc(a, b: Vec3, color: Vec4, thickness: f32 = 1.5) {
    DrawArrow(a, b, color)
}

DrawPointEx :: proc(p: Vec3, color: Vec4, size: f32 = 4) {
    DrawPoint(p, size, color)
}

DrawSphereEx :: proc(transform: b3.Transform, radius: f32, color: Vec4) {
    DrawSphere(transform, radius, color)
}

DrawCubeEx :: proc(transform: b3.Transform, scale: Vec3, color: Vec4) {
    DrawCube(transform, scale, color)
}

DrawCapsuleEx :: proc(transform: b3.Transform, half_length: f32, radius: f32, color: Vec4) {
    DrawCapsule(transform, half_length, radius, color)
}

DrawCrossEx :: proc(center: Vec3, size: f32, color: Vec4, thickness: f32 = 1.5) {
    DrawCross(center, size, color)
}

DrawAabbEx :: proc(low, high: Vec3, color: Vec4, thickness: f32 = 1.5) {
    DrawAabb(low, high, color)
}

DrawAxesEx :: proc(transform: b3.Transform, size: f32, thickness: f32 = 1.5) {
    DrawAxes(transform, size)
}

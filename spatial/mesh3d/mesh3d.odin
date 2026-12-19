package mesh3d

import "core:math"
import geo "../geometry3d"

// Meshes as triangle lists in the caller's storage, and the generators for the shapes of `geometry3d`: box, oriented box, sphere, capsule, cylinder, ground.
// Every closed shape has its fronts (the side a counter clockwise triangle faces, as `bsp3d`, `csg3d` and the navmesh baker read them) pointing outward. A
// generator that does not fit its buffer adds nothing and sets `overflow`, so a half shape never ends up in a mesh. Nothing allocates, it builds for the web.

Triangle :: geo.Triangle
vec3 :: geo.vec3

// The caller's array and how much of it is used. `overflow` is set when something did not fit.
Buffer :: struct {
    triangles: []Triangle,
    count:     int,
    overflow:  bool,
}

BufferMake :: proc(storage: []Triangle) -> Buffer {
    return Buffer{triangles = storage}
}

BufferClear :: proc(buffer: ^Buffer) {
    buffer.count = 0
    buffer.overflow = false
}

// The triangles written so far
BufferTriangles :: proc(buffer: ^Buffer) -> []Triangle {
    return buffer.triangles[:buffer.count]
}

BufferAdd :: proc(buffer: ^Buffer, triangle: Triangle) -> bool {
    if buffer.count >= len(buffer.triangles) {
        buffer.overflow = true
        return false
    }
    buffer.triangles[buffer.count] = triangle
    buffer.count += 1
    return true
}

// Room for `count` more triangles; sets `overflow` when there is not
BufferReserve :: proc(buffer: ^Buffer, count: int) -> bool {
    if buffer.count + count > len(buffer.triangles) {
        buffer.overflow = true
        return false
    }
    return true
}

// ------------------------------------------------------------------------------------------------------------------------
// Tools on a list of triangles

// The box round every triangle; an empty list gives an inverted box (min above max)
Bounds :: proc(triangles: []Triangle) -> geo.Box {
    box: geo.Box = {{max(f32), max(f32), max(f32)}, {min(f32), min(f32), min(f32)}}
    for t in triangles {
        for p in ([3]vec3{t.a, t.b, t.c}) {
            box.min = {min(box.min.x, p.x), min(box.min.y, p.y), min(box.min.z, p.z)}
            box.max = {max(box.max.x, p.x), max(box.max.y, p.y), max(box.max.z, p.z)}
        }
    }
    return box
}

// Turn every triangle round: the fronts face the other way (a mesh meant to be seen from the inside)
FlipWinding :: proc(triangles: []Triangle) {
    for &t in triangles {
        t.b, t.c = t.c, t.b
    }
}

Translate :: proc(triangles: []Triangle, offset: vec3) {
    for &t in triangles {
        t.a += offset
        t.b += offset
        t.c += offset
    }
}

// The volume a closed mesh with outward fronts encloses (negative for a mesh turned inside out); the sum of the signed tetrahedra to the origin
Volume :: proc(triangles: []Triangle) -> f32 {
    sum: f32 = 0
    for t in triangles {
        sum += dot3(t.a, cross3(t.b, t.c))
    }
    return sum / 6
}

Area :: proc(triangles: []Triangle) -> f32 {
    sum: f32 = 0
    for t in triangles {
        n: vec3 = cross3(t.b - t.a, t.c - t.a)
        sum += math.sqrt(dot3(n, n)) * 0.5
    }
    return sum
}

cross3 :: proc(a, b: vec3) -> vec3 {
    return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x}
}

dot3 :: proc(a, b: vec3) -> f32 {
    return a.x * b.x + a.y * b.y + a.z * b.z
}

// A triangle turned so that its front points away from `inside`; a sliver (no area) is dropped. Gives whether one was added.
addOutward :: proc(buffer: ^Buffer, t: Triangle, inside: vec3) -> bool {
    n: vec3 = cross3(t.b - t.a, t.c - t.a)
    if dot3(n, n) < 1e-12 {
        return false
    }
    out: Triangle = t
    if dot3(n, (t.a + t.b + t.c) / 3 - inside) < 0 {
        out.b, out.c = t.c, t.b
    }
    return BufferAdd(buffer, out)
}

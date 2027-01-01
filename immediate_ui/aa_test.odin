#+build !js

package ui

import "core:math"
import "core:testing"

// What a mesh covers: every triangle's area times the mean coverage of its corners (coverage is linear inside a triangle, so this is the exact integral)
@(private = "file")
covered :: proc(mesh: ^AaMesh) -> f32 {
    total: f32
    for i := 0; i + 2 < mesh.count; i += 3 {
        a, b, c: AaVertex = mesh.vertices[i], mesh.vertices[i + 1], mesh.vertices[i + 2]
        area: f32 = abs((b.position.x - a.position.x) * (c.position.y - a.position.y) - (c.position.x - a.position.x) * (b.position.y - a.position.y)) * 0.5
        total += area * (a.coverage + b.coverage + c.coverage) / 3
    }
    return total
}

@(private = "file")
sane :: proc(mesh: ^AaMesh) -> bool {
    for i in 0 ..< mesh.count {
        v: AaVertex = mesh.vertices[i]
        if math.is_nan(v.position.x) || math.is_nan(v.position.y) || v.coverage < 0 || v.coverage > 1 { return false }
    }
    return true
}

@(test)
AaStrokeCoversItsWidthTest :: proc(t: ^testing.T) {
    storage: [4096]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    for width in ([]f32{4, 1.5, 10.25}) {
        AaMeshClear(&mesh)
        points: [2]Vec2 = {{10, 10}, {110, 10}}
        AaStroke(&mesh, points[:], false, width, 1)
        testing.expect(t, sane(&mesh))
        testing.expect(t, abs(covered(&mesh) - width * 100) < width * 1.5, "the area of a straight stroke is its width times its length (the soft ends add up to a pixel)")
    }
    // diagonal and in logical units that are two pixels
    AaMeshClear(&mesh)
    diagonal: [2]Vec2 = {{0, 0}, {30, 40}}
    AaStroke(&mesh, diagonal[:], false, 3, 0.5, .ROUND)
    testing.expect(t, sane(&mesh))
    expected: f32 = 3 * 50 + math.PI * 1.5 * 1.5
    testing.expect(t, abs(covered(&mesh) - expected) < expected * 0.03, "round ends add a disc")
}

@(test)
AaThinStrokeIsFainterTest :: proc(t: ^testing.T) {
    storage: [512]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    points: [2]Vec2 = {{0, 0}, {100, 0}}
    AaStroke(&mesh, points[:], false, 0.25, 1)
    testing.expect(t, sane(&mesh))
    testing.expect(t, abs(covered(&mesh) - 25) < 2.5, "a quarter pixel line has a quarter of the coverage")
}

@(test)
AaRoundedAreaTest :: proc(t: ^testing.T) {
    storage: [4096]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    AaRounded(&mesh, {5, 5, 80, 40}, {12, 12, 12, 12}, 1)
    testing.expect(t, sane(&mesh))
    expected: f32 = 80 * 40 - (4 - math.PI) * 144
    testing.expect(t, abs(covered(&mesh) - expected) < expected * 0.01, "area of a rounded rectangle")
    // sharp corners are a plain rectangle
    AaMeshClear(&mesh)
    AaRounded(&mesh, {0, 0, 10, 10}, {}, 1)
    testing.expect(t, abs(covered(&mesh) - 100) < 1, "a sharp rectangle")
}

@(test)
AaRingAndDiscTest :: proc(t: ^testing.T) {
    storage: [8192]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    AaRoundedRing(&mesh, {0, 0, 60, 40}, 10, 2, 1)
    testing.expect(t, sane(&mesh))
    outer: f32 = 60 * 40 - (4 - math.PI) * 100
    inner: f32 = 56 * 36 - (4 - math.PI) * 64
    testing.expect(t, abs(covered(&mesh) - (outer - inner)) < (outer - inner) * 0.03, "a ring is the difference of two rounded rectangles")
    AaMeshClear(&mesh)
    AaDisc(&mesh, {0, 0}, 20, 1)
    testing.expect(t, abs(covered(&mesh) - math.PI * 400) < math.PI * 400 * 0.01, "a disc")
}

@(test)
AaClosedStrokeAndCurveTest :: proc(t: ^testing.T) {
    storage: [8192]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    square: [5]Vec2 = {{0, 0}, {20, 0}, {20, 20}, {20, 20}, {0, 20}}      // one repeated point
    AaStroke(&mesh, square[:], true, 2, 1)
    testing.expect(t, sane(&mesh))
    testing.expect(t, abs(covered(&mesh) - 2 * 80) < 8, "a closed stroke covers its width times its perimeter (corners cut by the miter)")
    // a curve: the points stay near the curve and a straight one needs two points only
    AaMeshClear(&mesh)
    points: [256]Vec2
    straight: int = AaFlattenCubic({{0, 0}, {10, 0}, {20, 0}, {30, 0}}, AA_TOLERANCE, points[:])
    testing.expect_value(t, straight, 2)
    count: int = AaFlattenCubic({{0, 0}, {0, 100}, {100, 100}, {100, 0}}, AA_TOLERANCE, points[:])
    testing.expect(t, count > 10 && count < 100, "a bent curve gets more points")
    AaStroke(&mesh, points[:count], false, 3, 1, .ROUND)
    testing.expect(t, sane(&mesh) && !mesh.overflow)
}

@(test)
AaMeshOverflowTest :: proc(t: ^testing.T) {
    storage: [30]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    AaRounded(&mesh, {0, 0, 50, 50}, {10, 10, 10, 10}, 1)
    testing.expect(t, mesh.overflow, "a full storage drops the rest and says so")
    testing.expect(t, mesh.count <= 30 && mesh.count % 3 == 0)
}

@(test)
AaFrameTest :: proc(t: ^testing.T) {
    storage: [8192]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    rect: Rect = {0, 0, 80, 60}
    // a radius for each corner, a width for each side: the area is the one of the outer shape less the one of the inner
    cases := []struct { radii: [4]f32, widths: Padding }{
        {{12, 12, 12, 12}, {2, 2, 2, 2}},
        {{20, 0, 8, 30}, {4, 1, 2, 6}},
        {{12, 12, 0, 0}, {0, 0, 5, 0}},             // a border on one side gets thinner around the corners
        {{10, 10, 10, 10}, {3, 0, 0, 0}},
        {{4, 4, 4, 4}, {8, 8, 8, 8}},               // sharp inside
    }
    for wanted in cases {
        AaMeshClear(&mesh)
        inner, inner_radii := CornersInside(rect, wanted.radii, wanted.widths)
        outer_radii: [4]Vec2
        for radius, i in wanted.radii { outer_radii[i] = {radius, radius} }
        AaFrame(&mesh, rect, outer_radii, inner, inner_radii, 16, 1)
        expected: f32 = rect.z * rect.w - inner.z * inner.w
        for i in 0 ..< 4 { expected -= (1 - math.PI / 4) * (outer_radii[i].x * outer_radii[i].y - inner_radii[i].x * inner_radii[i].y) }
        testing.expect(t, sane(&mesh) && !mesh.overflow)
        testing.expectf(t, abs(covered(&mesh) - expected) < expected * 0.03, "%v: %f, not %f", wanted, covered(&mesh), expected)
        // nothing where there is no border
        if wanted.widths == {3, 0, 0, 0} {
            for vertex in AaMeshTriangles(&mesh) { testing.expect(t, vertex.coverage == 0 || vertex.position.x <= 10.01) }
        }
    }
}

// The four sides are the frame: together as much as it, each one what CSS gives it
@(test)
AaFrameSideTest :: proc(t: ^testing.T) {
    storage: [8192]AaVertex
    mesh: AaMesh
    AaMeshInit(&mesh, storage[:])
    rect: Rect = {0, 0, 80, 60}
    steps: [FRAME_SIDE_STEPS]FrameStep
    cases := []struct { radii: [4]f32, widths: Padding }{
        {{0, 0, 0, 0}, {4, 6, 10, 2}},
        {{12, 12, 12, 12}, {2, 2, 2, 2}},
        {{20, 0, 8, 30}, {4, 1, 2, 6}},
        {{12, 12, 0, 0}, {0, 0, 5, 0}},
        {{10, 10, 10, 10}, {3, 0, 8, 0}},
        {{4, 4, 4, 4}, {8, 8, 8, 8}},
        {{30, 30, 30, 30}, {5, 5, 20, 5}},
    }
    for wanted, number in cases {
        inner, inner_radii := CornersInside(rect, wanted.radii, wanted.widths)
        outer_radii: [4]Vec2
        for radius, i in wanted.radii { outer_radii[i] = {radius, radius} }
        expected: f32 = rect.z * rect.w - inner.z * inner.w
        for i in 0 ..< 4 { expected -= (1 - math.PI / 4) * (outer_radii[i].x * outer_radii[i].y - inner_radii[i].x * inner_radii[i].y) }
        total: f32
        widths: [4]f32 = transmute([4]f32)wanted.widths
        for side in PartEdge {
            if widths[int(side)] == 0 { continue }
            AaMeshClear(&mesh)
            edge: []FrameStep = FrameSide(rect, outer_radii, inner, inner_radii, side, 16, steps[:])
            AaFrameSide(&mesh, edge, false, false, 1)
            testing.expect(t, sane(&mesh) && !mesh.overflow)
            area: f32 = covered(&mesh)
            total += area
            // a trapezoid between the corners of the two rectangles
            if number == 0 {
                long: f32 = (rect.z + inner.z) * 0.5 if side == .TOP || side == .BOTTOM else (rect.w + inner.w) * 0.5
                testing.expectf(t, abs(area - long * widths[int(side)]) < 1, "%v: %f, not %f", side, area, long * widths[int(side)])
            }
            // the ends are on the line between the corners: at the left top one for the side above
            if side == .TOP && widths[0] > 0 {
                for point in ([2]Vec2{edge[0].outside, edge[0].inside}) { testing.expectf(t, abs(point.x * widths[2] - point.y * widths[0]) < 0.05, "%v: %v", wanted, point) }
            }
            // drawn over its neighbors it gets a soft end (where there are any)
            if min(widths[0], widths[1], widths[2], widths[3]) == 0 { continue }
            before: int = mesh.count
            AaMeshClear(&mesh)
            AaFrameSide(&mesh, edge, true, true, 1)
            testing.expect(t, sane(&mesh) && mesh.count > before)
        }
        testing.expectf(t, abs(total - expected) < expected * 0.03, "%v: %f, not %f", wanted, total, expected)
    }
}

// The numbers of the rule in CSS: every radius times the smallest of side / (sum of its two corners)
@(test)
CornersFitTest :: proc(t: ^testing.T) {
    testing.expect_value(t, CornersFit({0, 0, 100, 30}, {20, 20, 0, 0}), [4]f32{20, 20, 0, 0})
    testing.expect_value(t, CornersFit({0, 0, 100, 40}, {40, 40, 40, 40}), [4]f32{20, 20, 20, 20})
    testing.expect_value(t, CornersFit({0, 0, 100, 40}, {80, 0, 0, 0}), [4]f32{40, 0, 0, 0})
    testing.expect_value(t, CornersFit({0, 0, 60, 100}, {90, 30, 10, -5}), [4]f32{45, 15, 5, 0})
}

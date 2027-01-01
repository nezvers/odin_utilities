package ui

// Rounded rectangles for styles. Pure geometry: the radius of a corner and the polygon of the shape, written to a buffer of the caller.
// Rounding is a part of the shortest side: 0 is a sharp rectangle, 1 is the full round (a circle for a square, a pill for a bar), and the
// radius never goes over half of the shortest side or over the limit in pixels the caller gives.

import "core:math"

ROUNDED_MAX_SEGMENTS :: 16

// Radius of the corners from `rounding` (0 .. 1 of half the shortest side). `max_radius` (pixels) limits it, 0 or less means no limit.
RoundedRadius :: proc(rect: Rect, rounding: f32, max_radius: f32 = 0) -> f32 {
    half: f32 = min(rect.z, rect.w) * 0.5
    radius: f32 = half * clamp(rounding, 0, 1)
    if max_radius > 0 { radius = min(radius, max_radius) }
    return max(radius, 0)
}

// Radius per corner: top left, top right, bottom right, bottom left. Each is clamped so two corners on one side never overlap.
RoundedRadii :: proc(rect: Rect, radii: [4]f32) -> [4]f32 {
    half: f32 = min(rect.z, rect.w) * 0.5
    result: [4]f32
    for i in 0 ..< 4 {
        result[i] = clamp(radii[i], 0, half)
    }
    return result
}

// How many segments a corner of this radius needs to look round: more for a big radius, 1 for a sharp corner
RoundedSegments :: proc(radius: f32) -> int {
    if radius <= 0.5 { return 1 }
    return clamp(int(math.sqrt(radius) * 1.6) + 2, 2, ROUNDED_MAX_SEGMENTS)
}

// The most points RoundedPoints writes
RoundedPointCount :: proc(segments: int) -> int {
    return 4 * (segments + 1)
}

// A buffer for the points of any rounded rectangle: `buffer: ui.RoundedBuffer` then `ui.RoundedPointsUniform(rect, 0.3, buffer[:])`
RoundedBuffer :: [4 * (ROUNDED_MAX_SEGMENTS + 1)]Vec2

// The outline of the rounded rectangle, clockwise from the top left, as points of a convex polygon: a triangle fan around any point inside
// of it fills the shape. The points are written to `out` (it must hold RoundedPointCount(segments)), the used part is returned.
RoundedPoints :: proc(rect: Rect, radii: [4]f32, segments: int, out: []Vec2) -> []Vec2 {
    assert(segments >= 1 && segments <= ROUNDED_MAX_SEGMENTS)
    assert(len(out) >= RoundedPointCount(segments))
    clamped: [4]f32 = RoundedRadii(rect, radii)
    // the center of each corner arc, and the angle where it starts (radians, y down: 0 is right, a quarter turn goes clockwise)
    centers: [4]Vec2 = {
        {rect.x + clamped[0], rect.y + clamped[0]},
        {rect.x + rect.z - clamped[1], rect.y + clamped[1]},
        {rect.x + rect.z - clamped[2], rect.y + rect.w - clamped[2]},
        {rect.x + clamped[3], rect.y + rect.w - clamped[3]},
    }
    starts: [4]f32 = {math.PI, math.PI * 1.5, 0, math.PI * 0.5}
    count: int = 0
    for corner in 0 ..< 4 {
        for step in 0 ..= segments {
            angle: f32 = starts[corner] + f32(step) / f32(segments) * math.PI * 0.5
            out[count] = centers[corner] + Vec2{math.cos(angle), math.sin(angle)} * clamped[corner]
            count += 1
        }
    }
    return out[:count]
}

// The radii of a rectangle as CSS has them: when two corners do not fit on a side together, all four are made smaller by the same share. Unlike RoundedRadii a corner alone on its side may
// take all of it.
CornersFit :: proc(rect: Rect, radii: [4]f32) -> [4]f32 {
    result: [4]f32
    for radius, i in radii { result[i] = max(radius, 0) }
    share: f32 = 1
    for side in ([4][3]f32{{result[0], result[1], rect.z}, {result[1], result[2], rect.w}, {result[2], result[3], rect.z}, {result[3], result[0], rect.w}}) {
        if side.x + side.y > side.z { share = min(share, max(side.z, 0) / (side.x + side.y)) }
    }
    return result * share
}

// The rectangle and the corners inside of a border with a width for each side. Between two widths a corner is a part of an ellipse.
CornersInside :: proc(rect: Rect, radii: [4]f32, widths: Padding) -> (inner: Rect, corners: [4]Vec2) {
    inner = {rect.x + widths.left, rect.y + widths.top, max(rect.z - widths.left - widths.right, 0), max(rect.w - widths.top - widths.bottom, 0)}
    sides: [4]Vec2 = {{widths.left, widths.top}, {widths.right, widths.top}, {widths.right, widths.bottom}, {widths.left, widths.bottom}}
    for i in 0 ..< 4 {
        corners[i] = {radii[i] - sides[i].x, radii[i] - sides[i].y}
        if corners[i].x <= 0 || corners[i].y <= 0 { corners[i] = {} }
    }
    return
}

// RoundedPoints with corners that are parts of ellipses, taken as they are (CornersFit, CornersInside)
CornerPoints :: proc(rect: Rect, radii: [4]Vec2, segments: int, out: []Vec2) -> []Vec2 {
    assert(segments >= 1 && segments <= ROUNDED_MAX_SEGMENTS)
    assert(len(out) >= RoundedPointCount(segments))
    centers: [4]Vec2 = {
        {rect.x + radii[0].x, rect.y + radii[0].y},
        {rect.x + rect.z - radii[1].x, rect.y + radii[1].y},
        {rect.x + rect.z - radii[2].x, rect.y + rect.w - radii[2].y},
        {rect.x + radii[3].x, rect.y + rect.w - radii[3].y},
    }
    count: int
    for corner in 0 ..< 4 {
        for step in 0 ..= segments {
            out[count] = centers[corner] + CornerWay(corner, step, segments) * radii[corner]
            count += 1
        }
    }
    return out[:count]
}

// Which way a point of a corner looks from the middle of its arc
CornerWay :: proc(corner: int, step: int, segments: int) -> Vec2 {
    angle: f32 = (f32(corner) * 0.5 + 1 + f32(step) / f32(segments) * 0.5) * math.PI
    return {math.cos(angle), math.sin(angle)}
}

// A place on one side of a frame: a point of its outer edge, the one of its inner edge, which way each edge looks, and how wide the frame is there
FrameStep :: struct {
    outside, inside: Vec2,
    way_out, way_in: Vec2,
    past_out, past_in: Vec2,            // from the first and the last step: where the edges go on into the side beside this one
    width: f32,
}

FRAME_SIDE_STEPS :: 2 * (ROUNDED_MAX_SEGMENTS + 1)

@(private, rodata)
SIDE_CORNER := [PartEdge]int{.TOP = 0, .RIGHT = 1, .BOTTOM = 2, .LEFT = 3}        // where a side begins, clockwise

// One side of the frame between two rectangles (CornersFit, CornersInside), clockwise. It meets the sides beside it on the line from the corner of the outer rectangle to the one of the inner, as the
// border of CSS does: at a round corner that line cuts both arcs, each at a place of its own.
FrameSide :: proc(outer: Rect, outer_radii: [4]Vec2, inner: Rect, inner_radii: [4]Vec2, side: PartEdge, segments: int, out: []FrameStep) -> []FrameStep {
    assert(segments >= 1 && segments <= ROUNDED_MAX_SEGMENTS && len(out) >= FRAME_SIDE_STEPS)
    corner_of :: proc(rect: Rect, corner: int) -> Vec2 { return {rect.x + (rect.z if corner == 1 || corner == 2 else 0), rect.y + (rect.w if corner >= 2 else 0)} }
    // the way a side goes on, and the way it looks, by the corner it begins at
    along: [4]Vec2 = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}}
    looks: [4]Vec2 = {{0, -1}, {1, 0}, {0, 1}, {-1, 0}}
    signs: [4]Vec2 = AA_CORNER_SIGNS
    begin: int = SIDE_CORNER[side]
    count: int
    for end in 0 ..< 2 {
        corner: int = (begin + end) % 4
        // into the side beside: back along the one before, on along the one after
        past: Vec2 = -along[(begin + 3) % 4] if end == 0 else along[corner]
        outer_point, inner_point: Vec2 = corner_of(outer, corner), corner_of(inner, corner)
        outer_radius, inner_radius: Vec2 = outer_radii[corner], inner_radii[corner]
        if outer_radius.x <= 0 || outer_radius.y <= 0 {
            step: FrameStep = {outside = outer_point, inside = inner_point, way_out = signs[corner], way_in = signs[corner], past_out = past, past_in = past}
            step.width = max((outer_point.x - inner_point.x) * looks[begin].x + (outer_point.y - inner_point.y) * looks[begin].y, 0)
            out[count] = step
            count += 1
            continue
        }
        widths: Vec2 = {abs(inner_point.x - outer_point.x), abs(inner_point.y - outer_point.y)}
        outer_cut, inner_cut: f32 = cornerCut(corner, outer_radius, widths), cornerCut(corner, inner_radius, widths)
        steps: int = (segments + 1) / 2 if outer_cut > 0.001 && outer_cut < 0.999 else segments
        // all of the corner is the one of the side beside
        if (end == 0 && outer_cut >= 0.999) || (end == 1 && outer_cut <= 0.001) { steps = 0 }
        for i in 0 ..= steps {
            part: f32 = f32(i) / f32(steps) if steps > 0 else f32(1 - end)
            outer_at: f32 = outer_cut + (1 - outer_cut) * part if end == 0 else outer_cut * part
            inner_at: f32 = inner_cut + (1 - inner_cut) * part if end == 0 else inner_cut * part
            way, inner_way: Vec2 = cornerWayAt(corner, outer_at), cornerWayAt(corner, inner_at)
            turn: f32 = -1 if end == 0 else 1
            step: FrameStep = {way_out = way, past_out = Vec2{-way.y, way.x} * turn, inside = inner_point, way_in = signs[corner], past_in = past}
            step.outside = outer_point + (way - signs[corner]) * outer_radius
            if inner_radius.x > 0 && inner_radius.y > 0 {
                step.inside = inner_point + (inner_way - signs[corner]) * inner_radius
                step.way_in, _ = aaNormalize(inner_way / inner_radius)
                step.past_in = Vec2{-step.way_in.y, step.way_in.x} * turn
            }
            step.width = max((step.outside.x - step.inside.x) * way.x + (step.outside.y - step.inside.y) * way.y, 0)
            out[count] = step
            count += 1
        }
    }
    return out[:count]
}

// How far along the arc of a corner (0 to 1, clockwise) the line between two sides of a border is. With the angle from the end that looks left or right, the line cuts the arc where
// radius.x * (1 - cos) * width.y = radius.y * (1 - sin) * width.x
@(private)
cornerCut :: proc(corner: int, radius: Vec2, widths: Vec2) -> f32 {
    a, b: f32 = radius.x * widths.y, radius.y * widths.x
    reach: f32 = math.sqrt(a * a + b * b)
    if reach <= 0 { return 0.5 }
    angle: f32 = math.acos(clamp((a - b) / reach, -1, 1)) - math.atan2(b, a)
    part: f32 = clamp(angle / (math.PI * 0.5), 0, 1)
    return part if corner % 2 == 0 else 1 - part
}

@(private)
cornerWayAt :: proc(corner: int, part: f32) -> Vec2 {
    angle: f32 = (f32(corner) * 0.5 + 1 + part * 0.5) * math.PI
    return {math.cos(angle), math.sin(angle)}
}

// The same radius on all corners from a rounding part, the common case
RoundedPointsUniform :: proc(rect: Rect, rounding: f32, out: []Vec2, max_radius: f32 = 0) -> []Vec2 {
    radius: f32 = RoundedRadius(rect, rounding, max_radius)
    return RoundedPoints(rect, {radius, radius, radius, radius}, RoundedSegments(radius), out)
}

package impostor

import "core:math"
import geo "../geometry3d"

// The bake: the views of a plant drawn by a small orthographic rasterizer into two atlases of the same grid, on the CPU with the caller's storage, so the pictures are the same on every
// framework and no scene light leaks in. The color atlas holds the unlit color (sRGB, alpha = coverage), the surface atlas holds the normal in the plant's own frame (octahedral, R and
// G; a turned copy still lights right), the depth (B, 0 at the front of the view, 1 at the back, 0.5 is the card plane) and the coverage (A). Both are RGBA8, row 0 on top, cell
// (col, row) at (col * texels, row * texels). No mip levels: a mip would mix the neighbouring views.
//
// Limits: flat colors per triangle and flat normals (no textures, no smooth shading), no alpha cut out leaves, no ambient occlusion, no roughness.

BAKE_EDGE_RINGS :: 2 // empty texels next to a drawn one take its color for this many rings, so bilinear filtering finds no dark halo

BakeParams :: struct {
    grid:         Grid,
    texels:       int,        // a view is texels x texels
    samples:      int,        // samples per texel side, 1..8: the view is drawn at texels * samples and folded down
    double_sided: bool,       // draw back faces too (a leaf), their normal turned to the viewer
}

// One drawn sample of the working picture of a view
BakeSample :: struct {
    depth:  f32,              // larger is nearer the viewer; -inf where nothing is drawn
    color:  [3]u8,
    normal: vec3,
}

// The storage a bake needs: `samples` has `BakeSampleCount` entries, `valid` has `BakeTexelCount`.
BakeScratch :: struct {
    samples: []BakeSample,
    valid:   []u8,
}

BakeSampleCount :: proc(params: BakeParams) -> int { return params.texels * params.samples * params.texels * params.samples }
BakeTexelCount :: proc(params: BakeParams) -> int { return GridViews(params.grid) * params.texels * params.texels }

// Pixels of one atlas, width and height
AtlasSize :: proc(params: BakeParams) -> [2]int {
    return {params.grid.cols * params.texels, params.grid.rows * params.texels}
}

// bytes of one atlas: 4 per texel
AtlasBytes :: proc(params: BakeParams) -> int { return BakeTexelCount(params) * 4 }

// Bake `triangles` (`colors` has one sRGB color per triangle) into `color_atlas` and `surface_atlas` (each `AtlasBytes` long). Returns the card the views were taken of; false when the
// storage does not fit or the plant has no extent. Front faces are the counter clockwise ones as seen from outside.
Bake :: proc(params: BakeParams, triangles: []geo.Triangle, colors: [][3]u8, scratch: BakeScratch, color_atlas, surface_atlas: []u8) -> (card: Card, ok: bool) {
    assert(params.texels >= 1 && params.samples >= 1 && params.samples <= 8, "texels >= 1, samples 1..8")
    assert(len(colors) >= len(triangles), "one color per triangle")
    if len(scratch.samples) < BakeSampleCount(params) || len(scratch.valid) < BakeTexelCount(params) { return {}, false }
    if len(color_atlas) < AtlasBytes(params) || len(surface_atlas) < AtlasBytes(params) { return {}, false }
    if len(triangles) == 0 { return {}, false }
    low: vec3 = triangles[0].a
    high: vec3 = low
    for t in triangles {
        for p in ([3]vec3{t.a, t.b, t.c}) {
            low = {min(low.x, p.x), min(low.y, p.y), min(low.z, p.z)}
            high = {max(high.x, p.x), max(high.y, p.y), max(high.z, p.z)}
        }
    }
    center: vec3 = (low + high) * 0.5
    half: vec3 = (high - low) * 0.5
    reach: f32 = max(math.sqrt(half.x * half.x + half.z * half.z), 1e-6)
    radius: f32 = math.sqrt(reach * reach + half.y * half.y)
    if radius < 1e-6 { return {}, false }
    card = {offset = center, reach = reach, radius = radius}
    for i in 0 ..< AtlasBytes(params) { color_atlas[i] = 0; surface_atlas[i] = 0 }
    for i in 0 ..< BakeTexelCount(params) { scratch.valid[i] = 0 }
    for frame in 0 ..< GridViews(params.grid) {
        drawView(params, card, frame, triangles, colors, scratch.samples)
        foldView(params, card, frame, scratch, color_atlas, surface_atlas)
    }
    fillEdges(params, scratch.valid, color_atlas, surface_atlas)
    return card, true
}

@(private)
drawView :: proc(params: BakeParams, card: Card, frame: int, triangles: []geo.Triangle, colors: [][3]u8, samples: []BakeSample) {
    side: int = params.texels * params.samples
    for i in 0 ..< side * side { samples[i] = {depth = math.inf_f32(-1)} }
    direction: vec3 = FrameDirection(params.grid, frame)
    right, up := ViewAxes(direction)
    project :: proc(p, center, right, up, direction: vec3, reach, radius: f32, side: int) -> vec3 {
        d: vec3 = p - center
        sx: f32 = dot(d, right) / reach
        sy: f32 = dot(d, up) / (2 * radius) + 0.5
        return {(sx * 0.5 + 0.5) * f32(side), (1 - sy) * f32(side), dot(d, direction)}
    }
    for t, index in triangles {
        n: vec3 = cross(t.b - t.a, t.c - t.a)
        length: f32 = math.sqrt(dot(n, n))
        if length < 1e-12 { continue }
        n = n / length
        if dot(n, direction) < 0 {
            if !params.double_sided { continue }
            n = -n
        }
        a: vec3 = project(t.a, card.offset, right, up, direction, card.reach, card.radius, side)
        b: vec3 = project(t.b, card.offset, right, up, direction, card.reach, card.radius, side)
        c: vec3 = project(t.c, card.offset, right, up, direction, card.reach, card.radius, side)
        area: f32 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        if abs(area) < 1e-9 { continue }
        x0: int = max(int(math.floor(min(a.x, b.x, c.x))), 0)
        x1: int = min(int(math.ceil(max(a.x, b.x, c.x))), side - 1)
        y0: int = max(int(math.floor(min(a.y, b.y, c.y))), 0)
        y1: int = min(int(math.ceil(max(a.y, b.y, c.y))), side - 1)
        for y in y0 ..= y1 {
            for x in x0 ..= x1 {
                px: f32 = f32(x) + 0.5
                py: f32 = f32(y) + 0.5
                w0: f32 = ((b.x - px) * (c.y - py) - (b.y - py) * (c.x - px)) / area
                w1: f32 = ((c.x - px) * (a.y - py) - (c.y - py) * (a.x - px)) / area
                w2: f32 = 1 - w0 - w1
                // a point on an edge counts as inside
                if w0 < -1e-6 || w1 < -1e-6 || w2 < -1e-6 { continue }
                z: f32 = w0 * a.z + w1 * b.z + w2 * c.z
                s: ^BakeSample = &samples[y * side + x]
                if z > s.depth { s^ = {depth = z, color = colors[index], normal = n} }
            }
        }
    }
}

@(private)
dot :: proc(a, b: vec3) -> f32 { return a.x * b.x + a.y * b.y + a.z * b.z }

@(private)
srgbToLinear :: proc(c: u8) -> f32 {
    v: f32 = f32(c) / 255
    return v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4)
}

@(private)
linearToSrgb :: proc(v: f32) -> u8 {
    c: f32 = clamp(v, 0, 1)
    s: f32 = c <= 0.0031308 ? c * 12.92 : 1.055 * math.pow(c, 1 / 2.4) - 0.055
    return u8(math.round(s * 255))
}

@(private)
toByte :: proc(a: f32) -> u8 { return u8(math.round(clamp(a, 0, 1) * 255)) }

// Fold the samples of a view down to its texels: color averaged in linear light, normals summed and turned back to unit length, depth averaged, coverage as the share of samples drawn.
// The coverage is then made binary with a per texel ordered threshold, so a sparse crown keeps its true share at the 0.5 cut of the draw (a plain cut would drop all of a thin leaf).
@(private)
foldView :: proc(params: BakeParams, card: Card, frame: int, scratch: BakeScratch, color_atlas, surface_atlas: []u8) {
    side: int = params.texels * params.samples
    atlas: [2]int = AtlasSize(params)
    cell_x: int = (frame % params.grid.cols) * params.texels
    cell_y: int = (frame / params.grid.cols) * params.texels
    per: int = params.samples * params.samples
    for ty in 0 ..< params.texels {
        for tx in 0 ..< params.texels {
            covered: int = 0
            lin: [3]f32
            normal: vec3
            depth_sum: f32 = 0
            for sy in 0 ..< params.samples {
                for sx in 0 ..< params.samples {
                    s: BakeSample = scratch.samples[(ty * params.samples + sy) * side + tx * params.samples + sx]
                    if s.depth == math.inf_f32(-1) { continue }
                    covered += 1
                    for k in 0 ..< 3 { lin[k] += srgbToLinear(s.color[k]) }
                    normal += s.normal
                    depth_sum += s.depth
                }
            }
            if covered == 0 { continue }
            x: int = cell_x + tx
            y: int = cell_y + ty
            at: int = (y * atlas.x + x) * 4
            for k in 0 ..< 3 { color_atlas[at + k] = linearToSrgb(lin[k] / f32(covered)) }
            share: f32 = f32(covered) / f32(per)
            threshold: f32 = fract(0.5 + f32(x) * 0.7548776662466927 + f32(y) * 0.5698402909980532)
            alpha: u8 = share > threshold ? 255 : 0
            color_atlas[at + 3] = alpha
            length: f32 = math.sqrt(dot(normal, normal))
            n: vec3 = length < 1e-9 ? vec3{0, 1, 0} : normal / length
            code: [2]f32 = OctEncode(n)
            mean_z: f32 = depth_sum / f32(covered)
            surface_atlas[at + 0] = toByte(code.x * 0.5 + 0.5)
            surface_atlas[at + 1] = toByte(code.y * 0.5 + 0.5)
            surface_atlas[at + 2] = toByte(0.5 - mean_z / (2 * card.radius))
            surface_atlas[at + 3] = alpha
            scratch.valid[y * atlas.x + x] = 1
        }
    }
}

// Texels of no coverage next to a drawn one take the mean color and surface of the drawn neighbours (3 x 3, inside the same view), alpha 0: bilinear filtering at an outline then
// blends the plant's color and not black.
@(private)
fillEdges :: proc(params: BakeParams, valid: []u8, color_atlas, surface_atlas: []u8) {
    atlas: [2]int = AtlasSize(params)
    for ring in 1 ..= BAKE_EDGE_RINGS {
        for frame in 0 ..< GridViews(params.grid) {
            cell_x: int = (frame % params.grid.cols) * params.texels
            cell_y: int = (frame / params.grid.cols) * params.texels
            for ty in 0 ..< params.texels {
                for tx in 0 ..< params.texels {
                    x: int = cell_x + tx
                    y: int = cell_y + ty
                    if valid[y * atlas.x + x] != 0 { continue }
                    sum: [8]int
                    count: int = 0
                    for dy in -1 ..= 1 {
                        for dx in -1 ..= 1 {
                            nx: int = tx + dx
                            ny: int = ty + dy
                            if nx < 0 || ny < 0 || nx >= params.texels || ny >= params.texels { continue }
                            v: u8 = valid[(cell_y + ny) * atlas.x + cell_x + nx]
                            if v == 0 || int(v) > ring { continue }
                            at: int = ((cell_y + ny) * atlas.x + cell_x + nx) * 4
                            for k in 0 ..< 3 { sum[k] += int(color_atlas[at + k]); sum[4 + k] += int(surface_atlas[at + k]) }
                            count += 1
                        }
                    }
                    if count == 0 { continue }
                    at: int = (y * atlas.x + x) * 4
                    for k in 0 ..< 3 { color_atlas[at + k] = u8(sum[k] / count); surface_atlas[at + k] = u8(sum[4 + k] / count) }
                    valid[y * atlas.x + x] = u8(ring + 1)
                }
            }
        }
    }
}

// What a texel holds
Texel :: struct {
    color:  [3]u8,
    normal: vec3,          // in the plant's own frame
    depth:  f32,           // 0 front, 1 back
    alpha:  u8,
}

// The texel of a view at (u, v), both 0..1 across the picture, v down. Nearest texel.
AtlasRead :: proc(params: BakeParams, color_atlas, surface_atlas: []u8, frame: int, u, v: f32) -> Texel {
    tx: int = clamp(int(u * f32(params.texels)), 0, params.texels - 1)
    ty: int = clamp(int(v * f32(params.texels)), 0, params.texels - 1)
    atlas: [2]int = AtlasSize(params)
    x: int = (frame % params.grid.cols) * params.texels + tx
    y: int = (frame / params.grid.cols) * params.texels + ty
    at: int = (y * atlas.x + x) * 4
    code: [2]f32 = {f32(surface_atlas[at]) / 255 * 2 - 1, f32(surface_atlas[at + 1]) / 255 * 2 - 1}
    return {
        color = {color_atlas[at], color_atlas[at + 1], color_atlas[at + 2]},
        normal = OctDecode(code),
        depth = f32(surface_atlas[at + 2]) / 255,
        alpha = color_atlas[at + 3],
    }
}

// The CPU reference of what a card shows at a point: the three views of `blend` read at (u, v) and blended, color in linear light, normals summed, depth by weight; the coverage comes
// from one view only (`AlphaPick` at the pixel `(x, y)`). The result's normal is in the plant's frame: turn it with `Turned(n, placement.turn)` for light.
AtlasReadBlend :: proc(params: BakeParams, color_atlas, surface_atlas: []u8, blend: Blend, u, v: f32, x, y: int) -> Texel {
    result: Texel
    lin: [3]f32
    normal: vec3
    for i in 0 ..< 3 {
        if blend.weights[i] <= 0 { continue }
        t: Texel = AtlasRead(params, color_atlas, surface_atlas, blend.frames[i], u, v)
        for k in 0 ..< 3 { lin[k] += srgbToLinear(t.color[k]) * blend.weights[i] }
        normal += t.normal * blend.weights[i]
        result.depth += t.depth * blend.weights[i]
    }
    for k in 0 ..< 3 { result.color[k] = linearToSrgb(lin[k]) }
    length: f32 = math.sqrt(dot(normal, normal))
    result.normal = length < 1e-9 ? vec3{0, 1, 0} : normal / length
    pick: int = AlphaPick(blend, x, y)
    result.alpha = AtlasRead(params, color_atlas, surface_atlas, blend.frames[pick], u, v).alpha
    return result
}

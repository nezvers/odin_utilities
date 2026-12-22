package impostor

import "core:math"
import geo "../geometry3d"

// The bake: the views of a plant drawn by a small orthographic rasterizer into two atlases of the same grid, on the CPU with the caller's storage, so the pictures are the same on every
// framework and no scene light leaks in. The color atlas holds the unlit color (sRGB, alpha = coverage), the surface atlas holds the normal in the plant's own frame (octahedral, R and
// G; a turned copy still lights right), the depth (B, 0 at the front of the view, 1 at the back, 0.5 is the card plane) and the coverage (A). Both are RGBA8, row 0 on top, cell
// (col, row) at (col * texels, row * texels). No mip levels: a mip would mix the neighbouring views.
//
// Two sources: `Bake` takes triangles with one flat color each; `BakeTextured` takes triangles with uvs, smooth normals and materials (a base color texture, a tint, an alpha cut off for
// leaves: a texel below it is a hole, nothing is drawn, so the crown keeps its see through gaps).
//
// Limits: no normal maps (the normal is the vertex one or the face one), no vertex colors, no emissive, no ambient occlusion, no roughness, blended materials are cut at 0.5 like a mask.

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

// One triangle of a textured source: the corners, the uv of each, the normal of each (all three zero: the face normal) and the material it uses (out of range: flat white).
BakeTriangle :: struct {
    corners:  geo.Triangle,
    uv:       [3][2]f32,
    normals:  [3]vec3,
    material: int,
}

// What a textured triangle looks like. `pixels` is RGBA8 in sRGB, row 0 on top, `width` x `height`; empty means no texture (the tint alone). The texture repeats and is read with
// bilinear filtering. `tint` multiplies the texture in linear light (glTF's base color factor), `alpha_cutoff` above 0 makes every point whose alpha is below it a hole.
BakeMaterial :: struct {
    pixels:       []u8,
    width, height: int,
    tint:         [4]f32,
    alpha_cutoff: f32,
    double_sided: bool,
}

// A material with a white tint, opaque, one sided: the zero value would be a transparent black one
BakeMaterialMake :: proc(pixels: []u8, width, height: int, alpha_cutoff: f32 = 0, double_sided: bool = false) -> BakeMaterial {
    return {pixels = pixels, width = width, height = height, tint = {1, 1, 1, 1}, alpha_cutoff = alpha_cutoff, double_sided = double_sided}
}

// The two kinds of source that the rasterizer reads: flat colored triangles, or textured ones
@(private)
BakeSource :: struct {
    flat:      []geo.Triangle,
    colors:    [][3]u8,
    textured:  []BakeTriangle,
    materials: []BakeMaterial,
}

@(private)
sourceCount :: proc(source: BakeSource) -> int { return len(source.textured) if source.textured != nil else len(source.flat) }

@(private)
sourceCorners :: proc(source: BakeSource, i: int) -> geo.Triangle { return source.textured[i].corners if source.textured != nil else source.flat[i] }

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
    assert(len(colors) >= len(triangles), "one color per triangle")
    return bakeRun(params, {flat = triangles, colors = colors}, scratch, color_atlas, surface_atlas)
}

// The same bake for textured triangles (see `BakeTriangle`, `BakeMaterial`): leaves cut out by their alpha, bark and leaf textures, smooth normals. The storage is the same.
BakeTextured :: proc(params: BakeParams, triangles: []BakeTriangle, materials: []BakeMaterial, scratch: BakeScratch, color_atlas, surface_atlas: []u8) -> (card: Card, ok: bool) {
    return bakeRun(params, {textured = triangles, materials = materials}, scratch, color_atlas, surface_atlas)
}

@(private)
bakeRun :: proc(params: BakeParams, source: BakeSource, scratch: BakeScratch, color_atlas, surface_atlas: []u8) -> (card: Card, ok: bool) {
    assert(params.texels >= 1 && params.samples >= 1 && params.samples <= 8, "texels >= 1, samples 1..8")
    if len(scratch.samples) < BakeSampleCount(params) || len(scratch.valid) < BakeTexelCount(params) { return {}, false }
    if len(color_atlas) < AtlasBytes(params) || len(surface_atlas) < AtlasBytes(params) { return {}, false }
    if sourceCount(source) == 0 { return {}, false }
    low: vec3 = sourceCorners(source, 0).a
    high: vec3 = low
    for i in 0 ..< sourceCount(source) {
        t: geo.Triangle = sourceCorners(source, i)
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
        drawView(params, card, frame, source, scratch.samples)
        foldView(params, card, frame, scratch, color_atlas, surface_atlas)
    }
    fillEdges(params, scratch.valid, color_atlas, surface_atlas)
    return card, true
}

@(private)
drawView :: proc(params: BakeParams, card: Card, frame: int, source: BakeSource, samples: []BakeSample) {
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
    for index in 0 ..< sourceCount(source) {
        t: geo.Triangle = sourceCorners(source, index)
        n: vec3 = cross(t.b - t.a, t.c - t.a)
        length: f32 = math.sqrt(dot(n, n))
        if length < 1e-12 { continue }
        n = n / length
        flipped: bool = false
        if dot(n, direction) < 0 {
            if !params.double_sided && !(source.textured != nil && materialOf(source, index).double_sided) { continue }
            n = -n
            flipped = true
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
                if z <= s.depth { continue }
                color: [3]u8
                normal: vec3 = n
                if source.textured == nil {
                    color = source.colors[index]
                } else {
                    // the sample's color and alpha from the material, its normal from the corners when they have one
                    visible: bool
                    color, visible = shadeTextured(source, index, {w0, w1, w2})
                    if !visible { continue }
                    smooth: vec3 = source.textured[index].normals[0] * w0 + source.textured[index].normals[1] * w1 + source.textured[index].normals[2] * w2
                    smooth_length: f32 = math.sqrt(dot(smooth, smooth))
                    if smooth_length > 1e-9 { normal = smooth / smooth_length * (-1 if flipped else 1) }
                }
                s^ = {depth = z, color = color, normal = normal}
            }
        }
    }
}

@(private)
white_material: BakeMaterial = {tint = {1, 1, 1, 1}}

@(private)
materialOf :: proc(source: BakeSource, index: int) -> BakeMaterial {
    m: int = source.textured[index].material
    return source.materials[m] if m >= 0 && m < len(source.materials) else white_material
}

// Linear color and alpha of a material at uv: the texture read bilinearly with repeat, times the tint (the texture is sRGB, the tint linear)
@(private)
sampleMaterial :: proc(m: BakeMaterial, uv: [2]f32) -> (lin: [3]f32, alpha: f32) {
    lin, alpha = {1, 1, 1}, 1
    if m.width > 0 && m.height > 0 && len(m.pixels) >= m.width * m.height * 4 {
        x: f32 = uv.x * f32(m.width) - 0.5
        y: f32 = uv.y * f32(m.height) - 0.5
        x0: int = int(math.floor(x))
        y0: int = int(math.floor(y))
        fx: f32 = x - f32(x0)
        fy: f32 = y - f32(y0)
        lin, alpha = {}, 0
        for k in 0 ..< 4 {
            tx: int = ((x0 + (k & 1)) % m.width + m.width) % m.width
            ty: int = ((y0 + (k >> 1)) % m.height + m.height) % m.height
            weight: f32 = (fx if k & 1 == 1 else 1 - fx) * (fy if k >> 1 == 1 else 1 - fy)
            at: int = (ty * m.width + tx) * 4
            // colors average in linear light, alpha as it is; a transparent texel must not drag a leaf's edge to its hidden color, so the color is weighted by alpha
            a: f32 = f32(m.pixels[at + 3]) / 255
            for c in 0 ..< 3 { lin[c] += srgbToLinear(m.pixels[at + c]) * weight * a }
            alpha += a * weight
        }
        if alpha > 1e-6 { lin = lin / alpha }
    }
    for c in 0 ..< 3 { lin[c] *= m.tint[c] }
    alpha *= m.tint[3]
    return
}

// One sRGB color for a triangle of a textured source, for a caller that draws it flat (the near mesh of a plant that is a card farther away): the material read at the centre and at three points
// between the centre and the corners, weighted by alpha so the holes of a leaf texture do not darken it
BakeTriangleColor :: proc(triangle: BakeTriangle, materials: []BakeMaterial) -> [3]u8 {
    m: BakeMaterial = materials[triangle.material] if triangle.material >= 0 && triangle.material < len(materials) else white_material
    centre: [2]f32 = (triangle.uv[0] + triangle.uv[1] + triangle.uv[2]) / 3
    sum: [3]f32
    weight: f32
    first: [3]f32
    for k in 0 ..< 4 {
        uv: [2]f32 = centre if k == 3 else (centre + triangle.uv[k]) * 0.5
        lin, alpha := sampleMaterial(m, uv)
        if k == 0 { first = lin }
        sum += lin * alpha
        weight += alpha
    }
    lin: [3]f32 = sum / weight if weight > 1e-6 else first
    return {linearToSrgb(lin[0]), linearToSrgb(lin[1]), linearToSrgb(lin[2])}
}

@(private)
shadeTextured :: proc(source: BakeSource, index: int, w: [3]f32) -> (color: [3]u8, visible: bool) {
    t: BakeTriangle = source.textured[index]
    m: BakeMaterial = materialOf(source, index)
    uv: [2]f32 = {t.uv[0][0] * w[0] + t.uv[1][0] * w[1] + t.uv[2][0] * w[2], t.uv[0][1] * w[0] + t.uv[1][1] * w[1] + t.uv[2][1] * w[2]}
    lin, alpha := sampleMaterial(m, uv)
    if m.alpha_cutoff > 0 && alpha < m.alpha_cutoff { return {}, false }
    for c in 0 ..< 3 { color[c] = linearToSrgb(lin[c]) }
    return color, true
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
// from one view only (`AlphaPick` at the pixel `(x, y)`). The result's normal is in the plant's frame: turn it with `Turned(n, placement.turn)` for light. `top` is `placement.top`: the card's uv turned for the view from straight above.
AtlasReadBlend :: proc(params: BakeParams, color_atlas, surface_atlas: []u8, blend: Blend, u, v: f32, x, y: int, top: [4]f32 = {1, 0, 0, 1}) -> Texel {
    top_frame: int = TopFrame(params.grid)
    top_uv: [2]f32 = TopUv(top, {u, v})
    result: Texel
    lin: [3]f32
    normal: vec3
    for i in 0 ..< 3 {
        if blend.weights[i] <= 0 { continue }
        t: Texel = AtlasReadFrom(params, color_atlas, surface_atlas, blend.frames[i], u, v, top_frame, top_uv)
        for k in 0 ..< 3 { lin[k] += srgbToLinear(t.color[k]) * blend.weights[i] }
        normal += t.normal * blend.weights[i]
        result.depth += t.depth * blend.weights[i]
    }
    for k in 0 ..< 3 { result.color[k] = linearToSrgb(lin[k]) }
    length: f32 = math.sqrt(dot(normal, normal))
    result.normal = length < 1e-9 ? vec3{0, 1, 0} : normal / length
    pick: int = AlphaPick(blend, x, y)
    result.alpha = AtlasReadFrom(params, color_atlas, surface_atlas, blend.frames[pick], u, v, top_frame, top_uv).alpha
    return result
}

// `AtlasRead`, with the view from straight above read at its own uv
@(private)
AtlasReadFrom :: proc(params: BakeParams, color_atlas, surface_atlas: []u8, frame: int, u, v: f32, top_frame: int, top_uv: [2]f32) -> Texel {
    if frame == top_frame { return AtlasRead(params, color_atlas, surface_atlas, frame, top_uv.x, top_uv.y) }
    return AtlasRead(params, color_atlas, surface_atlas, frame, u, v)
}

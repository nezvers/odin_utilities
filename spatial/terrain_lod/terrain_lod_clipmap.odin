package terrain_lod

// A geometry clipmap with the pieces of Terrain3D: a fixed set of flat meshes (tiles, edge strips, fills, trims) that is laid out again around the camera whenever it crosses a vertex step,
// each ring twice as coarse as the one inside it, so the terrain costs the same triangles wherever the camera is. This is the layout only: the library tells you which mesh goes where, the
// vertex shader reads the heights and morphs the vertices of a ring toward the coarser grid near its outer edge (`ClipmapMorph` is the factor it uses).
//
//   pieces: [ClipmapPieceCapacity(LODS)]ClipmapPiece
//   n := terrain_lod.ClipmapLayout(camera_xz, 1, 48, LODS, pieces[:])         // spacing 1 m, a mesh of 48 quads, LODS rings
//   for piece in pieces[:n] { ... draw mesh (piece.kind) at piece.origin, scaled by piece.scale ... }
//
// The seven kinds of mesh are grids of quads (`GridIndices`) whose size comes from `ClipmapPieceSize`: one mesh per kind is shared by every ring, every instance is that mesh scaled by the
// ring's vertex spacing (`scale`) and moved to `origin` (the corner with the lowest x and z; the mesh grows along +x and +z).
//
// How the ring fits: ring l is centred on the camera snapped to a whole `2^(l+1)` vertex steps. Its 4 x 4 tiles leave a gap of 2 quads on each axis, filled by `Fill` meshes (ring 0 has
// no gap: its tiles are a full 4 x 4 grid with `Trim` meshes around it). The ring l + 1 is centred on a coarser grid, so the ring inside it is off its centre by 0, one or two steps: two
// `Edge` strips of 2 quads, one per axis, slide to the side that the smaller ring leaves uncovered (`test` of `snap()` in the original). Ring l's tiles then touch the strips, the strips touch
// ring l + 1's tiles, and every point of the plane near the camera is under exactly one piece (a test counts that for many camera positions).
//
// Limits: the layout only (the mesh data and the vertex shift are in terrain_lod_clipmap_mesh.odin; no height reading); the camera is the clipmap's centre in x and z, and a layout is made again only
// when `ClipmapLayoutNeeded` says the camera crossed a vertex step.

import "core:math"

ClipmapKind :: enum u8 {
    Tile,
    EdgeA,    // 2 quads wide along x, long along z: bridges the transition on the +x / -x sides
    EdgeB,    // long along x, 2 quads along z
    FillA,    // 4 x mesh_size quads
    FillB,    // mesh_size x 4 quads
    TrimA,    // ring 0 only: 2 x (4 * mesh_size + 2)
    TrimB,    // ring 0 only: (4 * mesh_size + 2) x 2
}

// One instance of a mesh: ring `lod`, mesh `kind`, the world x, z of its lowest corner, the vertex spacing `scale` (each quad of the mesh is this long).
ClipmapPiece :: struct {
    kind:   ClipmapKind,
    lod:    u8,
    origin: [2]f32,
    scale:  f32,
}

// Quads (x, z) of the mesh of a kind for a clipmap of `mesh_size` (Terrain3D's default is 48).
ClipmapPieceSize :: proc(kind: ClipmapKind, mesh_size: int) -> [2]int {
    n: int = mesh_size
    switch kind {
    case .Tile:  return {n, n}
    case .EdgeA: return {2, 4 * n + 8}
    case .EdgeB: return {4 * n + 4, 2}
    case .FillA: return {4, n}
    case .FillB: return {n, 4}
    case .TrimA: return {2, 4 * n + 2}
    case .TrimB: return {4 * n + 2, 2}
    }
    return {}
}

// The most pieces `ClipmapLayout` writes for `lods` rings: 24 for ring 0 and 20 for each other.
ClipmapPieceCapacity :: proc(lods: int) -> int {
    return lods > 0 ? 24 + 20 * (lods - 1) : 0
}

// C's round: half away from zero (math.round is the same in Odin)
@(private)
roundC :: proc(v: f32) -> f32 { return math.round(v) }

// The pieces of a clipmap of `lods` rings around `camera` (x, z), finest ring first; returns how many. Ring l has the vertex spacing `spacing * 2^l`.
ClipmapLayout :: proc(camera: [2]f32, spacing: f32, mesh_size: int, lods: int, out: []ClipmapPiece) -> int {
    assert(mesh_size >= 4 && mesh_size % 2 == 0 && lods >= 1, "terrain_lod: even mesh size of at least 4 and a ring")
    assert(len(out) >= ClipmapPieceCapacity(lods), "terrain_lod: output smaller than ClipmapPieceCapacity")
    n: f32 = f32(mesh_size)
    offset_a: f32 = n * 2 + 2
    offset_b: f32 = n * 2 + 4
    offset_c: f32 = n * 2 + 6
    // the strips take one of three places along their axis, by how the ring sits in the next one
    edge_pos: [2][3]f32 = {{offset_a, offset_a, -offset_b}, {offset_b, -offset_b, -offset_c}}
    // ring 0: a full 4 x 4 grid of tiles (x, z of each corner, in mesh units) and the trims around it
    tile0: [16][2]f32 = {
        {0, n}, {n, n}, {n, 0}, {n, -n}, {n, -n * 2}, {0, -n * 2}, {-n, -n * 2}, {-n * 2, -n * 2}, {-n * 2, -n}, {-n * 2, 0}, {-n * 2, n}, {-n, n},
        {0, 0}, {-n, 0}, {0, -n}, {-n, -n},
    }
    trim_a: [2][2]f32 = {{n * 2, -n * 2}, {-n * 2 - 2, -n * 2 - 2}}
    trim_b: [2][2]f32 = {{-n * 2, -n * 2 - 2}, {-n * 2 - 2, n * 2}}
    // ring 1 and up: a 4 x 4 ring of tiles with a gap of 2 on each axis, and the fills in the gaps
    tile: [12][2]f32 = {
        {2, n + 2}, {n + 2, n + 2}, {n + 2, -2}, {n + 2, -n - 2}, {n + 2, -n * 2 - 2}, {-2, -n * 2 - 2},
        {-n - 2, -n * 2 - 2}, {-n * 2 - 2, -n * 2 - 2}, {-n * 2 - 2, -n + 2}, {-n * 2 - 2, 2}, {-n * 2 - 2, n + 2}, {-n + 2, n + 2},
    }
    fill_a: [2][2]f32 = {{n - 2, -n * 2 - 2}, {-n - 2, n + 2}}
    fill_b: [2][2]f32 = {{n + 2, n - 2}, {-n * 2 - 2, -n - 2}}

    snapped: [2]f32 = {math.floor(camera.x / spacing), math.floor(camera.y / spacing)} * spacing
    count: int = 0
    for lod in 0 ..< lods {
        scale: f32 = spacing * f32(int(1) << uint(lod))
        step: f32 = spacing * f32(int(2) << uint(lod))
        next_step: f32 = step * 2
        pos: [2]f32 = {roundC(snapped.x / step) * step, roundC(snapped.y / step) * step}
        next: [2]f32 = {roundC(snapped.x / next_step) * next_step, roundC(snapped.y / next_step) * next_step}
        test_x: int = clamp(int(roundC((pos.x - next.x) / step)) + 1, 0, 2)
        test_z: int = clamp(int(roundC((pos.y - next.y) / step)) + 1, 0, 2)
        add :: proc(out: []ClipmapPiece, count: ^int, kind: ClipmapKind, lod: int, local: [2]f32, pos: [2]f32, scale: f32) {
            out[count^] = {kind = kind, lod = u8(lod), origin = local * scale + pos, scale = scale}
            count^ += 1
        }
        if lod == 0 {
            for t in tile0 { add(out, &count, .Tile, lod, t, pos, scale) }
        } else {
            for t in tile { add(out, &count, .Tile, lod, t, pos, scale) }
        }
        for i in 0 ..< 2 { add(out, &count, .EdgeA, lod, {edge_pos[i][test_x], -(offset_a + f32(test_z) * 2)}, pos, scale) }
        for i in 0 ..< 2 { add(out, &count, .EdgeB, lod, {-offset_a, edge_pos[i][test_z]}, pos, scale) }
        if lod == 0 {
            for t in trim_a { add(out, &count, .TrimA, lod, t, pos, scale) }
            for t in trim_b { add(out, &count, .TrimB, lod, t, pos, scale) }
        } else {
            for t in fill_a { add(out, &count, .FillA, lod, t, pos, scale) }
            for t in fill_b { add(out, &count, .FillB, lod, t, pos, scale) }
        }
    }
    return count
}

// true when the camera is a whole vertex step away from where the last layout was made: the layout only changes then, so a renderer keeps its instance transforms until it is true.
ClipmapLayoutNeeded :: proc(camera, last: [2]f32, spacing: f32) -> bool {
    return max(abs(camera.x - last.x), abs(camera.y - last.y)) >= spacing
}

// 0 near the middle of a ring, 1 at its outer edge: how far the vertex shader moves a vertex toward the coarser grid. `max_xz` is the larger of the vertex's distances to the camera along x
// and z in world units, `scale` the ring's vertex spacing (smoothstep over the last `mesh_size - 4` quads of the ring, as in the original shader).
ClipmapMorph :: proc(max_xz, scale: f32, mesh_size: int) -> f32 {
    n: f32 = f32(mesh_size)
    t: f32 = clamp((max_xz / scale - n - 4) / (n - 4), 0, 1)
    return t * t * (3 - 2 * t)
}

// The triangles of a grid mesh of `width` x `depth` quads, vertex (x, z) at index z * (width + 1) + x, normals +y. `alternate` flips the diagonal of every other quad (Terrain3D's
// non standard grid: the diagonals of neighbours meet in a point, which makes the morph to the coarser ring smoother); false gives one diagonal everywhere. Returns the indices written
// (`width * depth * 6`).
GridIndices :: proc(width, depth: int, alternate: bool, out: []u32) -> int {
    assert(len(out) >= width * depth * 6, "terrain_lod: index buffer smaller than width * depth * 6")
    stride: int = width + 1
    count: int = 0
    for z in 0 ..< depth {
        for x in 0 ..< width {
            a: u32 = u32(z * stride + x)             // lowest x, lowest z
            b: u32 = a + 1
            c: u32 = a + u32(stride)
            d: u32 = c + 1
            if !alternate || (x + z) % 2 == 0 {
                out[count + 0], out[count + 1], out[count + 2] = a, c, d
                out[count + 3], out[count + 4], out[count + 5] = a, d, b
            } else {
                out[count + 0], out[count + 1], out[count + 2] = a, c, b
                out[count + 3], out[count + 4], out[count + 5] = c, d, b
            }
            count += 6
        }
    }
    return count
}

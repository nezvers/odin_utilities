package terrain_lod

// The rest of the clipmap that Terrain3D keeps in its shader and mesher: the vertex shift of the morph and the vertex and index data of the seven meshes, written into the caller's buffers.
//
//   shift := terrain_lod.ClipmapMorphed(world_xz, camera_xz, piece.scale, mesh_size, piece.lod == 0)   // where the vertex goes, and how far along
//   height := mix(h(shift.start), h(shift.end), shift.t)                                                // the shader's height blend
//   vertices: [N]terrain_lod.ClipmapVertex, indices: [M]u32 with N, M from ClipmapMeshCapacity
//   terrain_lod.ClipmapMeshes(mesh_size, vertices[:], indices[:], &meshes)                              // all seven kinds, regular and alternating
//   mesh := meshes[terrain_lod.ClipmapPieceVariant(piece)][piece.kind]                                  // ranges into the two buffers
//
// Transcribed from `main.glsl` `vertex()` (`vertex_lerp`, `vertex_fract`, `shift`) and `terrain_3d_mesher.cpp` (`_generate_mesh_types`). The shader's `round` of a half is the one
// case the GLSL spec leaves open: here it is round half to even, what the GPUs do.
//
// Limits: the shift is the geometry only (the caller reads the heights at `start` and `end`); the meshes are flat grids at y = 0 in mesh units (x, z in quads: the vertex shader scales them by
// the ring's spacing and moves them to the piece's origin); one shared vertex set per variant, not per ring.

import "core:math"

// where a vertex of a ring is drawn: `start` is its own place, `end` the place on the coarser ring's grid it is morphed toward, `t` how far it has gone (`ClipmapMorph`)
ClipmapShift :: struct {
    start, end: [2]f32,
    t:          f32,
}

@(private)
roundEven :: proc(v: f32) -> f32 {
    r: f32 = math.floor(v + 0.5)
    // a half goes to the even neighbour
    if v + 0.5 == r && math.mod(r, 2) != 0 { r -= 1 }
    return r
}

@(private)
modPositive :: proc(i, m: int) -> int { return ((i % m) + m) % m }

// The morph of one vertex. `world` is its x, z in the ring's mesh at rest (the vertex of a piece at its origin, scaled), `camera` the clipmap's centre, `scale` the ring's vertex spacing,
// `first_ring` true for ring 0 (`piece.lod == 0`). An odd vertex of a ring moves onto an even one, the coarser ring's grid, by `t` of the way; an even vertex stays.
ClipmapMorphed :: proc(world, camera: [2]f32, scale: f32, mesh_size: int, first_ring: bool) -> ClipmapShift {
    inverse: f32 = 1 / scale
    max_xz: f32 = max(abs(world.x - camera.x), abs(world.y - camera.y))
    index: [2]int = {int(math.round(world.x * inverse)), int(math.round(world.y * inverse))}
    odd: [2]f32 = {f32(modPositive(index.x, 2)), f32(modPositive(index.y, 2))}     // `vertex_fract`
    shift: [2]f32
    if first_ring {
        // from a regular grid to an alternating one that lines up with ring 1: the sign of the z shift follows the product of the two indices mod 4
        a: f32 = f32(modPositive(index.y, 4))
        b: f32 = f32(modPositive(index.x, 4))
        flip: f32 = roundEven(math.mod(a * b * 0.25, 1))
        shift = {odd.x, odd.y * (1 - 2 * flip)}
    } else {
        // symmetric: the vertex at 1 mod 4 moves up one, at 3 mod 4 down one, so both land on the even vertex between them
        pick :: proc(i: int) -> f32 {
            switch modPositive(i, 4) {
            case 0: return -2
            case 1: return -1
            case 2: return 0
            }
            return 1
        }
        shift = {odd.x * pick(index.x), odd.y * pick(index.y)}
    }
    return {start = world, end = world - shift * scale, t = ClipmapMorph(max_xz, scale, mesh_size)}
}

ClipmapVertex :: [3]f32

// One mesh inside the shared buffers: `first_index` and `index_count` into the indices, and the vertex `first_vertex` that its indices count from (add it, or draw with a base vertex).
ClipmapMeshRange :: struct {
    first_vertex, vertex_count: int,
    first_index, index_count:   int,
}

// 0 for the regular diagonals (ring 0), 1 for the alternating ones (ring 1 and up)
ClipmapPieceVariant :: proc(piece: ClipmapPiece) -> int { return 0 if piece.lod == 0 else 1 }

// The vertices and indices that `ClipmapMeshes` writes for a `mesh_size`: both variants of the seven kinds.
ClipmapMeshCapacity :: proc(mesh_size: int) -> (vertices, indices: int) {
    for kind in ClipmapKind {
        size: [2]int = ClipmapPieceSize(kind, mesh_size)
        vertices += 2 * (size.x + 1) * (size.y + 1)
        indices += 2 * size.x * size.y * 6
    }
    return
}

// Writes the seven kinds of mesh twice (regular and alternating diagonals) one after the other into `vertices` and `indices` (sizes from `ClipmapMeshCapacity`) and says where each one is:
// `meshes[variant][kind]`. A vertex (x, z) of a mesh of `w` x `d` quads is (x, 0, z) at `first_vertex + z * (w + 1) + x`; the indices count from the mesh's own first vertex, so one buffer pair
// serves every piece (draw with a base vertex of `first_vertex`). Returns false when a buffer is too short, writing nothing.
ClipmapMeshes :: proc(mesh_size: int, vertices: []ClipmapVertex, indices: []u32, meshes: ^[2][ClipmapKind]ClipmapMeshRange) -> bool {
    need_vertices, need_indices: int = ClipmapMeshCapacity(mesh_size)
    if len(vertices) < need_vertices || len(indices) < need_indices { return false }
    at_vertex, at_index: int = 0, 0
    for variant in 0 ..< 2 {
        for kind in ClipmapKind {
            size: [2]int = ClipmapPieceSize(kind, mesh_size)
            count: int = (size.x + 1) * (size.y + 1)
            for z in 0 ..= size.y {
                for x in 0 ..= size.x { vertices[at_vertex + z * (size.x + 1) + x] = {f32(x), 0, f32(z)} }
            }
            written: int = GridIndices(size.x, size.y, variant == 1, indices[at_index:])
            meshes[variant][kind] = {first_vertex = at_vertex, vertex_count = count, first_index = at_index, index_count = written}
            at_vertex += count
            at_index += written
        }
    }
    return true
}

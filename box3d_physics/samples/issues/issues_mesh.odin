// Port of the SBoxMover, CapsuleMeshBug and SBoxGhostCollisions samples of box3d/samples/sample_issues.cpp
package box3d_sample_issues

import b3 "../../box3d"
import b3o "../.."
import shared "../../shared"
import meshopt "../../../meshoptimizer"

// ------------------------------------------------------------------------------------------------
// s&box mover
// ------------------------------------------------------------------------------------------------

@(private = "file") mover_box_mesh: ^b3.MeshData
@(private = "file") mover_height_field: ^b3.HeightFieldData
@(private = "file") mover_grid_mesh: ^b3.MeshData

sbox_mover_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 45, 30, 12, b3.Vec3_zero)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {-10, 0, -10}
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        mover_height_field = b3.CreateGrid(40, 40, {0.5, 1, 0.5}, false)
        _ = b3.CreateHeightFieldShape(ground_id, shape_def, mover_height_field)

        // made but not used as a shape in the C++ file either (the mesh shape line is commented out)
        mover_grid_mesh = b3.CreateGridMesh(40, 40, 0.5, 1, true)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        ground_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        mover_box_mesh = b3.CreatePlatformMesh({0, 0.5, 0}, 1, 2, 5)
        _ = b3.CreateMeshShape(ground_id, shape_def, mover_box_mesh, b3.Vec3_one)
    }

    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 3.5, 0}
        body_def.fixedRotation = true
        body_def.enableContactRecycling = false
        body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        box: b3.BoxHull = b3.MakeBoxHull(0.25, 1, 0.25)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)
    }
}

sbox_mover_destroy :: proc(ctx: ^b3o.SampleContext) {
    b3.DestroyMesh(mover_box_mesh)
    b3.DestroyHeightField(mover_height_field)
    b3.DestroyMesh(mover_grid_mesh)
    mover_box_mesh = nil
    mover_height_field = nil
    mover_grid_mesh = nil
}

sbox_mover_render :: proc(ctx: ^b3o.SampleContext) {
    transform: b3.Transform = {{0, 1.1, 0}, b3.Quat_identity}
    b3o.DrawAxes(transform, 3)
}

// ------------------------------------------------------------------------------------------------
// Capsule Mesh
// ------------------------------------------------------------------------------------------------

@(private = "file") capsule_building: ^b3.MeshData

capsule_mesh_create :: proc(ctx: ^b3o.SampleContext) {
    capsule_building = nil

    if !ctx.restart {
        b3o.SetView(ctx, 20, 10, 30, {0, 2, 0})
    }

    // --- Ground plane ---
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        ground: b3.BoxHull = b3.MakeBoxHull(50, 0.1, 50)
        _ = b3.CreateHullShape(body, shape_def, &ground.base)
    }

    // --- Building mesh on top of ground ---
    buffer: [128]u8
    path: string = shared.MeshPath("building.obj", buffer[:])
    capsule_building = shared.CreateMeshData(path, 1, false, false, true, true)
    if capsule_building != nil {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.position = {0, 0.1, 0}
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateMeshShape(body, shape_def, capsule_building, b3.Vec3_one)
    }

    // --- Locked capsule (same setup as player controller body) ---
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {0, 4, 10}
        body_def.fixedRotation = true
        body_def.enableSleep = false
        body_def.enableContactRecycling = false
        body: b3.BodyId = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.friction = 0.3
        shape_def.baseMaterial.customColor = u32(b3.HexColor.Magenta)

        capsule: b3.Capsule = {{0, -0.5, 0}, {0, 0.5, 0}, 0.3}
        _ = b3.CreateCapsuleShape(body, shape_def, &capsule)
    }
}

capsule_mesh_destroy :: proc(ctx: ^b3o.SampleContext) {
    shared.DestroyMeshData(capsule_building)
    capsule_building = nil
}

// ------------------------------------------------------------------------------------------------
// s&box Ghost Collisions
// ------------------------------------------------------------------------------------------------
// Reproduces s&box rigid body character ghost collisions on a FLAT floor (concrete slabs and a run of parallel chamfered beams over deep
// pits, every walkable vertex at y = 0). The character is a fixed rotation dynamic body moved by setting velocity; any upward velocity
// spike while walking is a ghost collision from speculative hull vs triangle contacts against below-plane geometry.

// s&box works in inches: 1 unit = 0.0254 m (40 units per meter)
GHOST_SRC :: 0.0254

// Floor layout (s&box inches)
GHOST_HALF_LENGTH_U :: 256 // strip half length along x
GHOST_HALF_WIDTH_U :: 64 // strip half width along z
GHOST_TILE_SIZE_U :: 32 // slab tile stride

// Beam section: beams run along z, the character walks along x across them. Tops are 12 wide with 1.5 chamfers, pits between are 10 wide
// and 24 deep. The 16 wide hull always spans the 13 gap between flat tops.
GHOST_BEAM_PITCH_U :: 22.0
GHOST_BEAM_WIDTH_U :: 12.0
GHOST_CHAMFER_WIDTH_U :: 1.5
GHOST_CHAMFER_DROP_U :: 1.0
GHOST_PIT_DEPTH_U :: 24.0
GHOST_BEAM_COUNT :: 9
GHOST_BEAM_REGION0 :: -94.0 // first beam start
GHOST_BEAM_REGION1 :: 94.0 // last beam end

// Character (s&box player: 16 wide zero radius box hull, 72 tall, mass 500)
GHOST_BODY_HALF_WIDTH :: 16.0 * GHOST_SRC
GHOST_BODY_HALF_HEIGHT :: 36.0 * GHOST_SRC
GHOST_CHARACTER_MASS :: 500.0

GHOST_WALK_RANGE_X :: 3.5 // turn around beyond +/- this x (meters)
GHOST_WALK_RANGE_Z :: 0.5 // turn around beyond +/- this z (meters)
GHOST_LAUNCH_THRESHOLD :: 0.5 // upward m/s counted as a ghost launch (~20 inch/s)
GHOST_MARKER_CAPACITY :: 64

@(private = "file") ghost_chunk_mesh: [2]^b3.MeshData
@(private = "file") ghost_chunk_body: [2]b3.BodyId
@(private = "file") ghost_fix_winding: bool
@(private = "file") ghost_combine_chunks: bool
@(private = "file") ghost_remesh: bool
@(private = "file") ghost_simplify_error_mm: f32
@(private = "file") ghost_repeat_simplify: bool
@(private = "file") ghost_simplify_pass_count: [2]int
@(private = "file") ghost_chunk_triangle_count: [2]int
@(private = "file") ghost_character: b3.BodyId
@(private = "file") ghost_walk_dir_x: f32
@(private = "file") ghost_walk_dir_z: f32
@(private = "file") ghost_walk_speed_x: f32
@(private = "file") ghost_walk_speed_z: f32
@(private = "file") ghost_launch_count: int
@(private = "file") ghost_max_launch_speed: f32
@(private = "file") ghost_was_launched: bool
@(private = "file") ghost_launch_markers: [GHOST_MARKER_CAPACITY]b3.Pos
@(private = "file") ghost_launch_marker_count: int

ghost_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, 90, 25, 10, {0, 1, 0})
    }

    ghost_chunk_mesh = {}
    ghost_chunk_body = {b3.nullBodyId, b3.nullBodyId}
    ghost_simplify_pass_count = {}
    ghost_chunk_triangle_count = {}
    ghost_fix_winding = true
    ghost_combine_chunks = true
    ghost_remesh = true
    ghost_simplify_error_mm = 10
    ghost_repeat_simplify = true
    ghost_floor_create(ctx)

    // Character
    {
        body_def: b3.BodyDef = b3.DefaultBodyDef()
        body_def.type = .dynamicBody
        body_def.position = {-GHOST_WALK_RANGE_X, GHOST_BODY_HALF_HEIGHT + 0.1, 0}
        body_def.fixedRotation = true
        body_def.enableSleep = false

        // With current ghost mitigation enableContactRecycling = false seems unnecessary

        body_def.gravityScale = 2.03 // s&box gravity: 800 inch/s^2
        body_def.name = "character"
        body_def.safetyFactor = 0.05
        ghost_character = b3.CreateBody(ctx.world, body_def)

        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        shape_def.baseMaterial.friction = 0
        shape_def.baseMaterial.restitution = 0

        volume: f32 = 8 * GHOST_BODY_HALF_WIDTH * GHOST_BODY_HALF_HEIGHT * GHOST_BODY_HALF_WIDTH
        shape_def.density = GHOST_CHARACTER_MASS / volume

        box: b3.BoxHull = b3.MakeBoxHull(GHOST_BODY_HALF_WIDTH, GHOST_BODY_HALF_HEIGHT, GHOST_BODY_HALF_WIDTH)
        _ = b3.CreateHullShape(ghost_character, shape_def, &box.base)
    }

    ghost_walk_dir_x = 1
    ghost_walk_dir_z = 1
    ghost_walk_speed_x = 350 * GHOST_SRC // s&box run speed
    ghost_walk_speed_z = 20 * GHOST_SRC
    ghost_launch_count = 0
    ghost_max_launch_speed = 0
    ghost_launch_marker_count = 0
    ghost_was_launched = false

    // not ported: m_stepWhilePaused = true (the host has no such mode)
}

ghost_destroy :: proc(ctx: ^b3o.SampleContext) {
    for i in 0 ..< 2 {
        if ghost_chunk_mesh[i] != nil {
            b3.DestroyMesh(ghost_chunk_mesh[i])
            ghost_chunk_mesh[i] = nil
        }
    }
}

@(private = "file")
ghost_floor_create :: proc(ctx: ^b3o.SampleContext) {
    ghost_chunk_triangle_count[1] = 0
    ghost_simplify_pass_count[1] = 0

    if ghost_combine_chunks {
        ghost_chunk_create(ctx, 0, -GHOST_HALF_LENGTH_U, GHOST_HALF_LENGTH_U)
        return
    }

    // Two chunks meeting at x = 0, each its own body and mesh shape, so seam contacts live in separate contact pairs like s&box world
    // mesh chunks. A beam top straddles the seam.
    ghost_chunk_create(ctx, 0, -GHOST_HALF_LENGTH_U, 0)
    ghost_chunk_create(ctx, 1, 0, GHOST_HALF_LENGTH_U)
}

@(private = "file")
ghost_floor_destroy :: proc() {
    for i in 0 ..< 2 {
        if b3.IS_NON_NULL(ghost_chunk_body[i]) {
            b3.DestroyBody(ghost_chunk_body[i])
            b3.DestroyMesh(ghost_chunk_mesh[i])
        }

        ghost_chunk_body[i] = b3.nullBodyId
        ghost_chunk_mesh[i] = nil
    }
}

// Deterministic integer hash for tile tessellation selection
@(private = "file")
ghost_hash :: proc(x_in: u32) -> u32 {
    x: u32 = x_in
    x ~= x >> 16
    x *= 0x7feb352d
    x ~= x >> 15
    x *= 0x846ca68b
    x ~= x >> 16
    return x
}

@(private = "file")
ghost_emit_triangle :: proc(vertices: ^[dynamic]b3.Vec3, indices: ^[dynamic]i32, a, b, c: b3.Vec3) {
    base: i32 = i32(len(vertices))
    append(vertices, a)
    append(vertices, b)
    append(vertices, c)
    append(indices, base)
    append(indices, base + 1)
    append(indices, base + 2)
}

// Horizontal patch at height y spanning [x0,x1]x[z0,z1] (inches), normal +y
@(private = "file")
ghost_emit_patch :: proc(vertices: ^[dynamic]b3.Vec3, indices: ^[dynamic]i32, x0, x1, z0, z1, y, cell: f32) {
    if x1 - x0 < 0.01 {
        return
    }

    count_x: int = int((x1 - x0) / cell + 0.99)
    count_z: int = int((z1 - z0) / cell + 0.99)

    for ix in 0 ..< count_x {
        for iz in 0 ..< count_z {
            cx0: f32 = x0 + (x1 - x0) * f32(ix) / f32(count_x)
            cx1: f32 = x0 + (x1 - x0) * f32(ix + 1) / f32(count_x)
            cz0: f32 = z0 + (z1 - z0) * f32(iz) / f32(count_z)
            cz1: f32 = z0 + (z1 - z0) * f32(iz + 1) / f32(count_z)

            a: b3.Vec3 = {GHOST_SRC * cx0, GHOST_SRC * y, GHOST_SRC * cz0}
            b: b3.Vec3 = {GHOST_SRC * cx1, GHOST_SRC * y, GHOST_SRC * cz0}
            c: b3.Vec3 = {GHOST_SRC * cx1, GHOST_SRC * y, GHOST_SRC * cz1}
            d: b3.Vec3 = {GHOST_SRC * cx0, GHOST_SRC * y, GHOST_SRC * cz1}

            // Alternate the split diagonal like typical cooked map data
            if (ix + iz) & 1 != 0 {
                ghost_emit_triangle(vertices, indices, a, d, c)
                ghost_emit_triangle(vertices, indices, a, c, b)
            } else {
                ghost_emit_triangle(vertices, indices, a, d, b)
                ghost_emit_triangle(vertices, indices, b, d, c)
            }
        }
    }
}

// Sloped strip from edge (x_low, y_low) to edge (x_high, y_high) spanning the full z width
@(private = "file")
ghost_emit_slope :: proc(vertices: ^[dynamic]b3.Vec3, indices: ^[dynamic]i32, x_low, y_low, x_high, y_high, z_cell: f32, fix_winding: bool) {
    // The original winding only faces out for a slope rising toward +x
    flip: bool = fix_winding && x_high < x_low

    count_z: int = int(2 * f32(GHOST_HALF_WIDTH_U) / z_cell + 0.99)
    for iz in 0 ..< count_z {
        z0: f32 = -f32(GHOST_HALF_WIDTH_U) + 2 * f32(GHOST_HALF_WIDTH_U) * f32(iz) / f32(count_z)
        z1: f32 = -f32(GHOST_HALF_WIDTH_U) + 2 * f32(GHOST_HALF_WIDTH_U) * f32(iz + 1) / f32(count_z)

        l0: b3.Vec3 = {GHOST_SRC * x_low, GHOST_SRC * y_low, GHOST_SRC * z0}
        l1: b3.Vec3 = {GHOST_SRC * x_low, GHOST_SRC * y_low, GHOST_SRC * z1}
        h0: b3.Vec3 = {GHOST_SRC * x_high, GHOST_SRC * y_high, GHOST_SRC * z0}
        h1: b3.Vec3 = {GHOST_SRC * x_high, GHOST_SRC * y_high, GHOST_SRC * z1}

        if flip {
            ghost_emit_triangle(vertices, indices, l0, h1, l1)
            ghost_emit_triangle(vertices, indices, l0, h0, h1)
        } else {
            ghost_emit_triangle(vertices, indices, l0, l1, h1)
            ghost_emit_triangle(vertices, indices, l0, h1, h0)
        }
    }
}

// Vertical wall at x from y0 (bottom) to y1 (top). facing = +1 faces +x, -1 faces -x
@(private = "file")
ghost_emit_wall :: proc(vertices: ^[dynamic]b3.Vec3, indices: ^[dynamic]i32, x, y0, y1: f32, facing: int, z_cell: f32, fix_winding: bool) {
    // The original winding faced every wall into the solid
    face_negative_x: bool = facing < 0 if fix_winding else facing > 0

    count_z: int = int(2 * f32(GHOST_HALF_WIDTH_U) / z_cell + 0.99)
    for iz in 0 ..< count_z {
        z0: f32 = -f32(GHOST_HALF_WIDTH_U) + 2 * f32(GHOST_HALF_WIDTH_U) * f32(iz) / f32(count_z)
        z1: f32 = -f32(GHOST_HALF_WIDTH_U) + 2 * f32(GHOST_HALF_WIDTH_U) * f32(iz + 1) / f32(count_z)

        b0: b3.Vec3 = {GHOST_SRC * x, GHOST_SRC * y0, GHOST_SRC * z0}
        b1: b3.Vec3 = {GHOST_SRC * x, GHOST_SRC * y0, GHOST_SRC * z1}
        t0: b3.Vec3 = {GHOST_SRC * x, GHOST_SRC * y1, GHOST_SRC * z0}
        t1: b3.Vec3 = {GHOST_SRC * x, GHOST_SRC * y1, GHOST_SRC * z1}

        if face_negative_x {
            ghost_emit_triangle(vertices, indices, b0, b1, t1)
            ghost_emit_triangle(vertices, indices, b0, t1, t0)
        } else {
            ghost_emit_triangle(vertices, indices, b0, t0, t1)
            ghost_emit_triangle(vertices, indices, b0, t1, b1)
        }
    }
}

// Clip [a0,a1] to [c0,c1]
@(private = "file")
ghost_clip_span :: proc(a0, a1, c0, c1: f32) -> (o0: f32, o1: f32, ok: bool) {
    o0 = a0 if a0 > c0 else c0
    o1 = a1 if a1 < c1 else c1
    return o0, o1, o1 - o0 > 0.01
}

// Remesh of the C++ file: weld exact duplicates, then let meshoptimizer collapse every edge that leaves the surface in place, which closes the
// t-junction seams. The error limit is absolute (meters). Locked border vertices are fixed per call, so a corner held by a t-junction stays locked
// after its seam closes: repeating reclassifies, but the limit applies per pass, so the deviation can accumulate. Winding is not repaired.
// Returns the number of passes.
@(private = "file")
ghost_remesh_weld :: proc(vertices: ^[dynamic]b3.Vec3, indices: ^[dynamic]i32, error_limit: f32, repeat: bool) -> int {
    index_count: uint = uint(len(indices))
    source: [^]u32 = cast([^]u32)raw_data(indices^)
    remap: []u32 = make([]u32, len(vertices))
    defer delete(remap)
    vertex_count: uint = meshopt.GenerateVertexRemap(raw_data(remap), source, index_count, raw_data(vertices^), uint(len(vertices)), size_of(b3.Vec3))

    welded: []u32 = make([]u32, index_count)
    defer delete(welded)
    meshopt.RemapIndexBuffer(raw_data(welded), source, index_count, raw_data(remap))
    positions: []b3.Vec3 = make([]b3.Vec3, vertex_count)
    defer delete(positions)
    meshopt.RemapVertexBuffer(raw_data(positions), raw_data(vertices^), uint(len(vertices)), size_of(b3.Vec3), raw_data(remap))

    simplified: []u32 = make([]u32, index_count)
    defer delete(simplified)
    welded_count: uint = index_count
    pass_count: int
    for {
        simplified_count: uint = meshopt.Simplify(raw_data(simplified), raw_data(welded), welded_count, &positions[0][0], vertex_count, size_of(b3.Vec3), 0, error_limit, {.ErrorAbsolute}, nil)
        pass_count += 1
        reduced: bool = simplified_count < welded_count
        copy(welded[:simplified_count], simplified[:simplified_count])
        welded_count = simplified_count
        if !repeat || !reduced {
            break
        }
    }

    // keep the vertices that are still used, in order of first use
    used: []b3.Vec3 = make([]b3.Vec3, vertex_count)
    defer delete(used)
    used_count: uint = meshopt.OptimizeVertexFetch(raw_data(used), raw_data(welded), welded_count, raw_data(positions), vertex_count, size_of(b3.Vec3))

    resize(vertices, int(used_count))
    copy(vertices[:], used[:used_count])
    resize(indices, int(welded_count))
    for i in 0 ..< int(welded_count) {
        indices[i] = i32(welded[i])
    }
    return pass_count
}

@(private = "file")
ghost_chunk_create :: proc(ctx: ^b3o.SampleContext, chunk: int, x0_u, x1_u: f32) {
    // Scratch for the mesh build only: the mesh copies what it needs, so these are freed at the end of the call
    vertices: [dynamic]b3.Vec3
    indices: [dynamic]i32
    defer delete(vertices)
    defer delete(indices)

    // --- Concrete slabs at y = 0 outside the beam region ---
    // Tiles tessellate at a hash-picked resolution so neighbors meet with T-junctions, like cooked s&box map collision.
    slab_spans: [2][2]f32 = {{-f32(GHOST_HALF_LENGTH_U), GHOST_BEAM_REGION0}, {GHOST_BEAM_REGION1, f32(GHOST_HALF_LENGTH_U)}}
    for i in 0 ..< 2 {
        s0, s1, ok := ghost_clip_span(slab_spans[i][0], slab_spans[i][1], x0_u, x1_u)
        if !ok {
            continue
        }

        for tx: f32 = s0; tx < s1; tx += f32(GHOST_TILE_SIZE_U) {
            tx1: f32 = min(tx + f32(GHOST_TILE_SIZE_U), s1)
            for tz: i32 = -GHOST_HALF_WIDTH_U; tz < GHOST_HALF_WIDTH_U; tz += GHOST_TILE_SIZE_U {
                // Seeded by side rather than chunk so combined and split floors tessellate the same
                side: u32 = 0 if tx < 0 else 1
                h: u32 = ghost_hash(u32(i32(tx) * 73856093) ~ u32(tz * 19349663) ~ (side * 2654435761))
                cells: [3]f32 = {4, 8, 16}
                ghost_emit_patch(&vertices, &indices, tx, tx1, f32(tz), f32(tz + GHOST_TILE_SIZE_U), 0, cells[h % 3])
            }
        }
    }

    // --- Beam section: flat tops at y = 0, chamfers dropping to pits ---
    pit_top: f32 = -GHOST_CHAMFER_DROP_U
    pit_bottom: f32 = -GHOST_PIT_DEPTH_U

    // Coarse walls and pit floors leave t-junctions against the 8 inch chamfer cells
    well_cell: f32 = 16

    for k in 0 ..< GHOST_BEAM_COUNT {
        bx: f32 = GHOST_BEAM_REGION0 + GHOST_BEAM_PITCH_U * f32(k)
        pit_left: bool = k > 0
        pit_right: bool = k < GHOST_BEAM_COUNT - 1

        // Flat top (flush with the slab on outer sides)
        top0: f32 = bx + GHOST_CHAMFER_WIDTH_U if pit_left else bx
        top1: f32 = bx + GHOST_BEAM_WIDTH_U - GHOST_CHAMFER_WIDTH_U if pit_right else bx + GHOST_BEAM_WIDTH_U
        if s0, s1, ok := ghost_clip_span(top0, top1, x0_u, x1_u); ok {
            ghost_emit_patch(&vertices, &indices, s0, s1, -f32(GHOST_HALF_WIDTH_U), f32(GHOST_HALF_WIDTH_U), 0, 8)
        }

        // Chamfers sloping below the walkable plane
        if pit_left && bx >= x0_u && bx < x1_u {
            ghost_emit_slope(&vertices, &indices, bx, pit_top, bx + GHOST_CHAMFER_WIDTH_U, 0, 8, ghost_fix_winding)
        }
        if pit_right && bx + GHOST_BEAM_WIDTH_U > x0_u && bx + GHOST_BEAM_WIDTH_U <= x1_u {
            ghost_emit_slope(&vertices, &indices, bx + GHOST_BEAM_WIDTH_U, pit_top, bx + GHOST_BEAM_WIDTH_U - GHOST_CHAMFER_WIDTH_U, 0, 8, ghost_fix_winding)
        }

        // Pit to the right of this beam
        if pit_right {
            pit_l: f32 = bx + GHOST_BEAM_WIDTH_U
            pit_r: f32 = bx + GHOST_BEAM_PITCH_U
            if pit_l >= x0_u && pit_l < x1_u {
                ghost_emit_wall(&vertices, &indices, pit_l, pit_bottom, pit_top, +1, well_cell, ghost_fix_winding)
            }
            if pit_r > x0_u && pit_r <= x1_u {
                ghost_emit_wall(&vertices, &indices, pit_r, pit_bottom, pit_top, -1, well_cell, ghost_fix_winding)
            }
            if s0, s1, ok := ghost_clip_span(pit_l, pit_r, x0_u, x1_u); ok {
                ghost_emit_patch(&vertices, &indices, s0, s1, -f32(GHOST_HALF_WIDTH_U), f32(GHOST_HALF_WIDTH_U), pit_bottom, well_cell)
            }
        }
    }

    if ghost_remesh {
        ghost_simplify_pass_count[chunk] = ghost_remesh_weld(&vertices, &indices, 0.001 * ghost_simplify_error_mm, ghost_repeat_simplify)
    }

    ghost_chunk_triangle_count[chunk] = len(indices) / 3

    mesh_def: b3.MeshDef
    mesh_def.vertices = raw_data(vertices)
    mesh_def.indices = raw_data(indices)
    mesh_def.vertexCount = i32(len(vertices))
    mesh_def.triangleCount = i32(len(indices) / 3)
    mesh_def.weldVertices = true
    mesh_def.weldTolerance = 0.005 // == LINEAR_SLOP, same as s&box
    mesh_def.identifyEdges = true

    ghost_chunk_mesh[chunk] = b3.CreateMesh(mesh_def, nil, 0)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    ghost_chunk_body[chunk] = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    _ = b3.CreateMeshShape(ghost_chunk_body[chunk], shape_def, ghost_chunk_mesh[chunk], b3.Vec3_one)
}

ghost_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    // Drive the character with pure velocity control: keep the solver's vertical velocity, set the horizontal velocity. This is how the
    // s&box player controller moves.
    position: b3.Pos = b3.Body_GetPosition(ghost_character)
    if position.x > GHOST_WALK_RANGE_X {
        ghost_walk_dir_x = -1
    } else if position.x < -GHOST_WALK_RANGE_X {
        ghost_walk_dir_x = 1
    }

    if position.z > GHOST_WALK_RANGE_Z {
        ghost_walk_dir_z = -1
    } else if position.z < -GHOST_WALK_RANGE_Z {
        ghost_walk_dir_z = 1
    }

    velocity: b3.Vec3 = b3.Body_GetLinearVelocity(ghost_character)
    velocity.x = ghost_walk_dir_x * ghost_walk_speed_x
    velocity.z = ghost_walk_dir_z * ghost_walk_speed_z
    b3.Body_SetLinearVelocity(ghost_character, velocity)
}

ghost_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        // The walkable plane is exactly y = 0, so the grounded body center never rises above rest height. Any upward velocity spike
        // while grounded is a ghost collision: there is nothing to climb and nothing to bounce off.
        position: b3.Pos = b3.Body_GetPosition(ghost_character)
        velocity: b3.Vec3 = b3.Body_GetLinearVelocity(ghost_character)

        grounded: bool = position.y < GHOST_BODY_HALF_HEIGHT + 0.01 + 4 * GHOST_SRC
        launched: bool = velocity.y > GHOST_LAUNCH_THRESHOLD

        if grounded && launched && !ghost_was_launched {
            ghost_launch_count += 1
            ghost_max_launch_speed = max(ghost_max_launch_speed, velocity.y)

            if ghost_launch_marker_count < GHOST_MARKER_CAPACITY {
                ghost_launch_markers[ghost_launch_marker_count] = position
                ghost_launch_marker_count += 1
            }
        }

        ghost_was_launched = launched
    }

    for i in 0 ..< ghost_launch_marker_count {
        b3o.DrawPoint(ghost_launch_markers[i], 8, b3o.MakeColor(.Red))
    }

    current_velocity: b3.Vec3 = b3.Body_GetLinearVelocity(ghost_character)
    b3o.DrawTextLine(ctx, "ghost launches: %d, worst: %.2f m/s (%.0f inch/s)", ghost_launch_count, ghost_max_launch_speed, ghost_max_launch_speed / GHOST_SRC)
    b3o.DrawTextLine(ctx, "vertical velocity: %.2f m/s", current_velocity.y)
    if ghost_combine_chunks {
        b3o.DrawTextLine(ctx, "floor triangles: %d", ghost_chunk_triangle_count[0])
    } else {
        b3o.DrawTextLine(ctx, "floor triangles: %d (chunks %d + %d)", ghost_chunk_triangle_count[0] + ghost_chunk_triangle_count[1], ghost_chunk_triangle_count[0], ghost_chunk_triangle_count[1])
    }

    if ghost_remesh {
        if ghost_combine_chunks {
            b3o.DrawTextLine(ctx, "simplify passes: %d", ghost_simplify_pass_count[0])
        } else {
            b3o.DrawTextLine(ctx, "simplify passes: %d + %d", ghost_simplify_pass_count[0], ghost_simplify_pass_count[1])
        }
    }
}

ghost_controls :: proc(ctx: ^b3o.SampleContext) {
    speed_ux: f32 = ghost_walk_speed_x / GHOST_SRC
    if b3o.UiSlider(ctx.ui, "Walk Speed X (inch/s)", &speed_ux, 100, 400) {
        ghost_walk_speed_x = speed_ux * GHOST_SRC
    }

    speed_uz: f32 = ghost_walk_speed_z / GHOST_SRC
    if b3o.UiSlider(ctx.ui, "Walk Speed Z (inch/s)", &speed_uz, 10, 100) {
        ghost_walk_speed_z = speed_uz * GHOST_SRC
    }

    rebuild: bool = b3o.UiCheckbox(ctx.ui, "Fix Winding", &ghost_fix_winding)
    rebuild = b3o.UiCheckbox(ctx.ui, "Combine Chunks", &ghost_combine_chunks) || rebuild
    rebuild = b3o.UiCheckbox(ctx.ui, "Remesh (meshoptimizer)", &ghost_remesh) || rebuild

    _ = b3o.UiSlider(ctx.ui, "Simplify Error (mm)", &ghost_simplify_error_mm, 0.1, 50)
    rebuild = (b3o.UiSliderReleased(ctx.ui, &ghost_simplify_error_mm) && ghost_remesh) || rebuild

    rebuild = (b3o.UiCheckbox(ctx.ui, "Repeat Simplify", &ghost_repeat_simplify) && ghost_remesh) || rebuild

    if rebuild {
        ghost_floor_destroy()
        ghost_floor_create(ctx)
    }

    if b3o.UiButton(ctx.ui, "Reset Counters") || rebuild {
        ghost_launch_count = 0
        ghost_max_launch_speed = 0
        ghost_launch_marker_count = 0
    }

    b3o.UiLabelf(ctx.ui, "Launches: %d", ghost_launch_count)
}

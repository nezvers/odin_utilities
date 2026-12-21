// Port of box3d/shared/ghost_collisions.c and .h
package box3d_shared

// Ghost collision scenes, shared by the Ghost / Scenarios sample and a headless scan. Each ground is a profile in the xy-plane extruded along z and
// finely tessellated, so a sliding body crosses many internal edges. A manifold that pushes on the body is a ghost when its normal points outside the
// span of face normals under the body. Those are the ones that block or launch a body.

import "core:sync"
import "core:math"
import "core:testing"
import b3 "vendor:box3d"

// GHOST_RAIL_HEIGHT and GHOST_RAIL_THICKNESS (a conveyor side rail along x, the floor is on the -z side) are declared in ghost_oracle.odin

// The beam ghost depends on how the body phases with the pits, at the default speed the box misses it
GHOST_BEAM_SPEED :: f32(8)

GhostScene :: enum i32 {
    Flat,
    Concave,
    Cliff,
    Crest,
    Bumps,
    Internal,
    Chamfer,
    Rail,
    Beams,
}

GhostBody :: enum i32 {
    Box,
    HCapsule,
    VCapsule,
    Sphere,
    Cylinder,
}

// Mesh variants of the PEEL InternalEdges presets
GHOST_PEEL_PRESET_COUNT :: 4

// Chamfer has the longest profile
GHOST_MAX_PROFILE_POINTS :: 128

// Capacities of the scratch storage: the finest cell size of the sample (0.1 m) on the longest profile needs about 40000 vertices
GHOST_MAX_VERTICES :: 65536
GHOST_MAX_TRIANGLES :: 131072
GHOST_MAX_STRIP_POINTS :: 2048
GHOST_MAX_HEIGHTS :: 65536

GHOST_SCENE_NAMES := [?]string{"Flat", "Concave", "Cliff", "Crest", "Bumps", "Internal", "Chamfer", "Rail", "Beams"}
GHOST_BODY_NAMES := [?]string{"Box", "H Capsule", "V Capsule", "Sphere", "Cylinder"}
GHOST_PEEL_PRESET_NAMES := [GHOST_PEEL_PRESET_COUNT]string{"4.1:-55", "4.1:-54", "4.01:-55", "16.01:-54"}

@(private = "file")
GHOST_HALF_LENGTH :: f32(20)
@(private = "file")
GHOST_HALF_WIDTH :: f32(3)
@(private = "file")
GHOST_START_X :: f32(-16)

// The rail deflects the body sideways and the floor is frictionless, so a narrow floor ends the run off the side instead of at the far end
@(private = "file")
GHOST_RAIL_HALF_LENGTH :: 0.5 * GHOST_HALF_LENGTH
@(private = "file")
GHOST_RAIL_HALF_WIDTH :: 2 * GHOST_HALF_WIDTH

// A run takes about 144 steps, clear of 150 where the 900 step scan would flip between 5 and 6 runs
@(private = "file")
GHOST_RAIL_START_X :: f32(-5.3)

// A 34 degree chamfer like the s&box beams
@(private = "file")
GHOST_CHAMFER_WIDTH :: f32(0.05)
@(private = "file")
GHOST_CHAMFER_DROP :: GHOST_CHAMFER_WIDTH / 1.5

@(private = "file")
GHOST_RAIL_SKIRT :: f32(0.4)

// The s&box beam floor at 1/30 m per inch, rounded to whole chamfer cells so a height field grid holds every vertex. Beams with chamfered tops over
// deep pits, the 0.8 m hull always spans a pit.
@(private = "file")
GHOST_BEAM_COUNT :: 20
@(private = "file")
GHOST_BEAM_START_X :: f32(-8)
@(private = "file")
GHOST_BEAM_PITCH :: f32(0.75)
@(private = "file")
GHOST_BEAM_WIDTH :: f32(0.4)
@(private = "file")
GHOST_BEAM_PIT_DEPTH :: f32(0.8)

@(private = "file")
PeelPreset :: struct {
    column_count: int,
    scale_x: f32,
    start_z: f32,
}

@(private = "file")
PEEL_PRESETS := [GHOST_PEEL_PRESET_COUNT]PeelPreset{{4, 0.1, -55}, {4, 0.1, -54}, {4, 0.01, -55}, {16, 0.01, -54}}

GhostSettings :: struct {
    scene: GhostScene,
    body: GhostBody,
    peel_preset: i32,
    mirror: bool,

    // Build the ground from height fields instead of meshes. Each height field is its own shape.
    height_field: bool,

    cell_size: f32,
    speed: f32,

    // Degrees
    yaw: f32,

    friction: f32,
    fixed_rotation: bool,
    speculative: bool,
}

GetDefaultGhostSettings :: proc() -> GhostSettings {
    return {scene = .Flat, body = .Box, peel_preset = 0, mirror = false, height_field = false, cell_size = 0.25, speed = 6, yaw = 0, friction = 0, fixed_rotation = false, speculative = true}
}

GhostReport :: struct {
    point: b3.Pos,
    normal: b3.Vec3,
    separation: f32,
    impulse: f32,
}

GhostCollisionsData :: struct {
    settings: GhostSettings,
    profile: [GHOST_MAX_PROFILE_POINTS]b3.Vec2,
    profile_count: int,

    // The ground spans x in [-half_length, half_length] and z in [-half_width, half_width]
    half_length: f32,
    half_width: f32,
    meshes: [2]^b3.MeshData,
    mesh_count: int,

    // A height field shape has no local transform, so each one gets its own static body
    height_fields: [2]^b3.HeightFieldData,
    height_body_ids: [2]b3.BodyId,
    height_field_count: int,
    cylinder: ^b3.HullData,
    peel_cylinder: ^b3.HullData,
    ground_id: b3.BodyId,
    body_id: b3.BodyId,
    shape_id: b3.ShapeId,

    // Body bounds at the start of the step, where the contacts were computed. A fast body can cross a fold within a step, so the bounds after the step
    // can miss the face a contact came from.
    contact_bounds: b3.AABB,

    // Steps in the current run
    run_steps: int,

    // Completed runs, each ending when the body reaches the end or falls off
    run_count: int,

    run_ghost_count: int,
    ghost_count: int,
}

// One scratch builder for the mesh of the ground: the mesh is copied by CreateMesh, so the storage is reused by every ground that is built
@(private = "file")
MeshBuilder :: struct {
    vertices: [GHOST_MAX_VERTICES]b3.Vec3,
    vertex_count: int,
    indices: [GHOST_MAX_TRIANGLES * 3]i32,
    index_count: int,
}

@(private = "file")
builder: MeshBuilder

@(private = "file")
strip_points: [GHOST_MAX_STRIP_POINTS]b3.Vec2

@(private = "file")
height_samples: [GHOST_MAX_HEIGHTS]f32

// The profile runs in +x with the solid below it. The mirror flips x in the data and the mesh scale flips it back, so the world geometry is the same
// either way.
@(private = "file")
addGrid :: proc(points: []b3.Vec2, half_width: f32, z_count: int, alternate: bool, mirror: bool) {
    sign: f32 = -1 if mirror else 1
    stride: int = z_count + 1
    base: int = builder.vertex_count
    point_count: int = len(points)

    assert(builder.vertex_count + point_count * stride <= GHOST_MAX_VERTICES, "ghost mesh vertex capacity")
    for i in 0 ..< point_count {
        for j in 0 ..= z_count {
            z: f32 = -half_width + 2 * half_width * f32(j) / f32(z_count)
            builder.vertices[builder.vertex_count] = {sign * points[i].x, points[i].y, z}
            builder.vertex_count += 1
        }
    }

    triangle_count: int = 2 * (point_count - 1) * z_count
    assert(builder.index_count + 3 * triangle_count <= len(builder.indices), "ghost mesh triangle capacity")
    for i in 0 ..< point_count - 1 {
        for j in 0 ..< z_count {
            a: int = base + i * stride + j
            b: int = a + 1
            c: int = a + stride + 1
            d: int = a + stride

            corners: [6]int = {a, b, c, c, d, a}

            // Alternate the diagonal like cooked level geometry
            if alternate && ((i + j) & 1) != 0 {
                corners = {a, b, d, b, c, d}
            }

            for k := 0; k < 6; k += 3 {
                builder.indices[builder.index_count] = i32(corners[k])
                builder.indices[builder.index_count + 1] = i32(corners[k + 2] if mirror else corners[k + 1])
                builder.indices[builder.index_count + 2] = i32(corners[k + 1] if mirror else corners[k + 2])
                builder.index_count += 3
            }
        }
    }
}

@(private = "file")
segmentCells :: proc(a, b: b3.Vec2, cell_size: f32) -> int {
    length: f32 = math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
    return max(1, int(math.ceil(length / cell_size - 0.01)))
}

@(private = "file")
addStrip :: proc(profile: []b3.Vec2, cell_size: f32, z_cell: f32, mirror: bool) {
    point_count: int = 1
    for k in 0 ..< len(profile) - 1 {
        point_count += segmentCells(profile[k], profile[k + 1], cell_size)
    }
    assert(point_count <= GHOST_MAX_STRIP_POINTS, "ghost strip point capacity")

    index: int = 0
    strip_points[index] = profile[0]
    index += 1
    for k in 0 ..< len(profile) - 1 {
        a: b3.Vec2 = profile[k]
        b: b3.Vec2 = profile[k + 1]
        n: int = segmentCells(a, b, cell_size)
        for s in 1 ..= n {
            t: f32 = f32(s) / f32(n)
            strip_points[index] = {a.x + t * (b.x - a.x), a.y + t * (b.y - a.y)}
            index += 1
        }
    }

    z_count: int = max(1, int(math.ceil(2 * GHOST_HALF_WIDTH / z_cell - 0.01)))
    addGrid(strip_points[:point_count], GHOST_HALF_WIDTH, z_count, true, mirror)
}

// The rail cross section is a profile in zy extruded along x. Each quad side is its edge direction along the section crossed with x, which is the
// outward normal for a section traversed with air on the left.
@(private = "file")
addRail :: proc(section: []b3.Vec2, half_length: f32, cell_size: f32, mirror: bool) {
    sign: f32 = -1 if mirror else 1
    count: int = len(section)
    x_count: int = max(1, int(math.ceil(2 * half_length / cell_size - 0.01)))
    stride: int = x_count + 1

    point_count: int = 1
    for k in 0 ..< count - 1 {
        point_count += segmentCells(section[k], section[k + 1], cell_size)
    }
    assert(point_count * stride <= GHOST_MAX_VERTICES, "ghost mesh vertex capacity")

    index: int = 0
    for k in 0 ..< count {
        n: int = 1
        if k + 1 < count {
            n = segmentCells(section[k], section[k + 1], cell_size)
        }

        // The last point only closes the final segment
        last: int = n if k + 1 < count else 1
        for s in 0 ..< last {
            t: f32 = f32(s) / f32(n) if k + 1 < count else 0
            a: b3.Vec2 = section[k]
            b: b3.Vec2 = section[k + 1] if k + 1 < count else a
            z: f32 = a.x + t * (b.x - a.x)
            y: f32 = a.y + t * (b.y - a.y)
            for j in 0 ..= x_count {
                x: f32 = -half_length + 2 * half_length * f32(j) / f32(x_count)
                builder.vertices[index] = {sign * x, y, z}
                index += 1
            }
        }
    }

    builder.vertex_count = index

    triangle_count: int = 2 * (point_count - 1) * x_count
    assert(3 * triangle_count <= len(builder.indices), "ghost mesh triangle capacity")
    builder.index_count = 0
    for i in 0 ..< point_count - 1 {
        for j in 0 ..< x_count {
            a: int = i * stride + j
            b: int = a + 1
            c: int = a + stride + 1
            d: int = a + stride

            corners: [6]int = {a, d, c, c, b, a}
            if ((i + j) & 1) != 0 {
                corners = {a, d, b, d, c, b}
            }

            for k := 0; k < 6; k += 3 {
                builder.indices[builder.index_count] = i32(corners[k])
                builder.indices[builder.index_count + 1] = i32(corners[k + 2] if mirror else corners[k + 1])
                builder.indices[builder.index_count + 2] = i32(corners[k + 1] if mirror else corners[k + 2])
                builder.index_count += 3
            }
        }
    }
}

@(private = "file")
evaluateRail :: proc(z: f32, cell_z: f32) -> f32 {
    if z < -0.5 * cell_z {
        return 0
    }
    return GHOST_RAIL_HEIGHT if z < 0.5 * cell_z else -GHOST_RAIL_SKIRT
}

@(private = "file")
addMesh :: proc(data: ^GhostCollisionsData, frictionless: bool) {
    mesh_def: b3.MeshDef
    mesh_def.vertices = &builder.vertices[0]
    mesh_def.indices = &builder.indices[0]
    mesh_def.vertexCount = i32(builder.vertex_count)
    mesh_def.triangleCount = i32(builder.index_count / 3)
    mesh_def.weldVertices = true
    mesh_def.weldTolerance = 0.001
    mesh_def.identifyEdges = true

    mesh: ^b3.MeshData = b3.CreateMesh(mesh_def, nil, 0)
    data.meshes[data.mesh_count] = mesh
    data.mesh_count += 1

    scale: b3.Vec3 = {-1, 1, 1} if data.settings.mirror else b3.Vec3_one
    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    if frictionless {
        shape_def.baseMaterial.friction = 0
    }
    _ = b3.CreateMeshShape(data.ground_id, shape_def, mesh, scale)

    builder.vertex_count = 0
    builder.index_count = 0
}

// The bodies holding height field shapes must go first
@(private = "file")
destroyGhostGroundData :: proc(data: ^GhostCollisionsData) {
    for i in 0 ..< data.mesh_count {
        b3.DestroyMesh(data.meshes[i])
        data.meshes[i] = nil
    }
    data.mesh_count = 0

    for i in 0 ..< data.height_field_count {
        b3.DestroyHeightField(data.height_fields[i])
        data.height_fields[i] = nil
    }
    data.height_field_count = 0
}

@(private = "file")
pushProfile :: proc(data: ^GhostCollisionsData, x, y: f32) {
    if data.profile_count < GHOST_MAX_PROFILE_POINTS {
        data.profile[data.profile_count] = {x, y}
        data.profile_count += 1
    }
}

// The profile is a function of x, a vertical step has two points at the same x
@(private = "file")
evaluateProfile :: proc(data: ^GhostCollisionsData, x: f32) -> f32 {
    profile: []b3.Vec2 = data.profile[:data.profile_count]
    for k in 0 ..< len(profile) - 1 {
        if x <= profile[k + 1].x {
            dx: f32 = profile[k + 1].x - profile[k].x
            t: f32 = clamp((x - profile[k].x) / dx, 0, 1) if dx > 0 else 1
            return profile[k].y + t * (profile[k + 1].y - profile[k].y)
        }
    }
    return profile[len(profile) - 1].y
}

@(private = "file")
getCellCount :: proc(length: f32, cell_size: f32) -> int {
    return max(1, int(math.ceil(length / cell_size - 0.01)))
}

// Samples the profile on a grid spanning x0 to x1. The mirror samples in reverse and turns the body half way around y, so the world geometry is the
// same either way. All tiles of a scene share one height range so their quantized heights line up at a seam.
@(private = "file")
addHeightField :: proc(world: b3.WorldId, data: ^GhostCollisionsData, x0, x1: f32, cell_count_x: int, half_width: f32, cell_count_z: int, frictionless: bool) {
    min_height: f32 = max(f32)
    max_height: f32 = -max(f32)
    for k in 0 ..< data.profile_count {
        min_height = min(min_height, data.profile[k].y)
        max_height = max(max_height, data.profile[k].y)
    }

    mirror: bool = data.settings.mirror
    count_x: int = cell_count_x + 1
    count_z: int = cell_count_z + 1
    assert(count_x * count_z <= GHOST_MAX_HEIGHTS, "ghost height field capacity")
    cell_x: f32 = (x1 - x0) / f32(cell_count_x)
    cell_z: f32 = 2 * half_width / f32(cell_count_z)

    // The mirror turns the body half way around y, which also reverses z
    rail: bool = data.settings.scene == .Rail
    for row in 0 ..< count_z {
        z: f32 = half_width - cell_z * f32(row) if mirror else -half_width + cell_z * f32(row)
        for column in 0 ..< count_x {
            x: f32 = x1 - cell_x * f32(column) if mirror else x0 + cell_x * f32(column)
            height_samples[row * count_x + column] = evaluateRail(z, cell_z) if rail else evaluateProfile(data, x)
        }
    }

    def: b3.HeightFieldDef
    def.heights = &height_samples[0]
    def.scale = {cell_x, 1, cell_z}
    def.countX = i32(count_x)
    def.countZ = i32(count_z)
    def.globalMinimumHeight = min_height
    def.globalMaximumHeight = max_height
    height_field: ^b3.HeightFieldData = b3.CreateHeightField(def)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    if mirror {
        body_def.position = {x1, 0, half_width}
        body_def.rotation = quaternion(x = 0, y = 1, z = 0, w = 0)
    } else {
        body_def.position = {x0, 0, -half_width}
    }

    body_id: b3.BodyId = b3.CreateBody(world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    if frictionless {
        shape_def.baseMaterial.friction = 0
    }
    _ = b3.CreateHeightFieldShape(body_id, shape_def, height_field)

    data.height_fields[data.height_field_count] = height_field
    data.height_body_ids[data.height_field_count] = body_id
    data.height_field_count += 1
}

// Rebuild the ground after a scene, preset, mirror, height field or cell size change. Relaunch after this.
CreateGhostGround :: proc(world: b3.WorldId, data: ^GhostCollisionsData) {
    if b3.IS_NON_NULL(data.ground_id) {
        b3.DestroyBody(data.ground_id)
    }

    for i in 0 ..< data.height_field_count {
        b3.DestroyBody(data.height_body_ids[i])
    }

    destroyGhostGroundData(data)

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    data.ground_id = b3.CreateBody(world, body_def)

    settings: GhostSettings = data.settings
    rail: bool = settings.scene == .Rail
    h: f32 = GHOST_RAIL_HALF_LENGTH if rail else GHOST_HALF_LENGTH
    data.profile_count = 0
    data.half_length = h
    data.half_width = GHOST_RAIL_HALF_WIDTH if rail else GHOST_HALF_WIDTH

    switch settings.scene {
    case .Flat:
        pushProfile(data, -h, 0)
        pushProfile(data, h, 0)
    case .Concave:
        slope: f32 = 8 * b3.PI / 180
        pushProfile(data, -h, h * math.tan(slope))
        pushProfile(data, 0, 0)
        pushProfile(data, h, 0)
    case .Cliff:
        // A height field cannot hold a vertical wall, so there the drop takes one cell
        pushProfile(data, -h, 3)
        pushProfile(data, 0, 3)
        pushProfile(data, settings.cell_size if settings.height_field else 0, 0)
        pushProfile(data, h, 0)
    case .Crest:
        pushProfile(data, -h, 0)
        pushProfile(data, -10, 0)
        pushProfile(data, 0, 1)
        pushProfile(data, 10, 0)
        pushProfile(data, h, 0)
    case .Bumps:
        // Gentle folds of a few degrees, the range that only flat edge suppression misses
        for i in 0 ..= 80 {
            x: f32 = -h + 0.5 * f32(i)
            y: f32 = 0 if x < -10 else 0.05 * (1 - math.cos(b3.PI * x))
            pushProfile(data, x, y)
        }
    case .Internal:
        // PEEL's curved mesh: 32 rows 4 m apart, each step up 1.25 times the last, sliding toward +x
        for i := 31; i >= 0; i -= 1 {
            pushProfile(data, 62 - 4 * f32(i), 1 + 0.1 * math.pow(f32(1.25), f32(i)))
        }
    case .Chamfer:
        // Flat tops at y = 0 with a chamfered notch every meter. A body crossing a notch overhangs both chamfers while its bottom rests on the convex top
        // edges.
        pushProfile(data, -h, 0)
        for i in 0 ..< 30 {
            x: f32 = -8 + f32(i)
            pushProfile(data, x, 0)
            pushProfile(data, x + GHOST_CHAMFER_WIDTH, -GHOST_CHAMFER_DROP)
            pushProfile(data, x + 2 * GHOST_CHAMFER_WIDTH, -GHOST_CHAMFER_DROP)
            pushProfile(data, x + 3 * GHOST_CHAMFER_WIDTH, 0)
        }
        pushProfile(data, h, 0)
    case .Rail:
        // Cross section in zy, from the floor up the inner wall, over the top and down the outer skirt
        pushProfile(data, -data.half_width, 0)
        pushProfile(data, 0, 0)
        pushProfile(data, 0, GHOST_RAIL_HEIGHT)
        pushProfile(data, GHOST_RAIL_THICKNESS, GHOST_RAIL_HEIGHT)
        pushProfile(data, GHOST_RAIL_THICKNESS, -GHOST_RAIL_SKIRT)
    case .Beams:
        // A height field cannot hold the vertical pit walls, so there each wall takes one cell
        wall_run: f32 = GHOST_CHAMFER_WIDTH if settings.height_field else 0
        pushProfile(data, -h, 0)
        for i in 0 ..< GHOST_BEAM_COUNT - 1 {
            pit_left: f32 = GHOST_BEAM_START_X + GHOST_BEAM_PITCH * f32(i) + GHOST_BEAM_WIDTH
            pit_right: f32 = GHOST_BEAM_START_X + GHOST_BEAM_PITCH * f32(i + 1)
            pushProfile(data, pit_left - GHOST_CHAMFER_WIDTH, 0)
            pushProfile(data, pit_left, -GHOST_CHAMFER_DROP)
            pushProfile(data, pit_left + wall_run, -GHOST_BEAM_PIT_DEPTH)
            pushProfile(data, pit_right - wall_run, -GHOST_BEAM_PIT_DEPTH)
            pushProfile(data, pit_right, -GHOST_CHAMFER_DROP)
            pushProfile(data, pit_right + GHOST_CHAMFER_WIDTH, 0)
        }
        pushProfile(data, h, 0)
    }

    builder.vertex_count = 0
    builder.index_count = 0
    cell_size: f32 = settings.cell_size
    mirror: bool = settings.mirror
    ground_half_width: f32 = data.half_width
    cell_count_z: int = getCellCount(2 * ground_half_width, cell_size)
    profile: []b3.Vec2 = data.profile[:data.profile_count]

    if settings.height_field {
        if settings.scene == .Internal {
            // One grid line per profile row, as in the mesh
            preset: PeelPreset = PEEL_PRESETS[settings.peel_preset]
            z_count: int = preset.column_count - 1
            data.half_width = 20 * preset.scale_x * f32(z_count)
            x0: f32 = data.profile[0].x
            x1: f32 = data.profile[data.profile_count - 1].x
            addHeightField(world, data, x0, x1, data.profile_count - 1, data.half_width, z_count, true)

            box: b3.BoxHull = b3.MakeOffsetBoxHull(140, 1, 30, {65, -1, 0})
            shape_def: b3.ShapeDef = b3.DefaultShapeDef()
            _ = b3.CreateHullShape(data.ground_id, shape_def, &box.base)
        } else if settings.scene == .Chamfer || settings.scene == .Beams {
            // One cell per chamfer puts every notch vertex on the grid
            addHeightField(world, data, -h, h, getCellCount(2 * h, GHOST_CHAMFER_WIDTH), ground_half_width, cell_count_z, false)
        } else {
            addHeightField(world, data, -h, h, getCellCount(2 * h, cell_size), ground_half_width, cell_count_z, false)
        }
    } else if settings.scene == .Rail {
        addRail(profile, h, cell_size, mirror)
        addMesh(data, false)
    } else if settings.scene == .Internal {
        // The mesh has no friction and the ground plane under it does, as in PEEL
        preset: PeelPreset = PEEL_PRESETS[settings.peel_preset]
        z_count: int = preset.column_count - 1
        half_width: f32 = 20 * preset.scale_x * f32(z_count)
        addGrid(profile, half_width, z_count, false, mirror)
        data.half_width = half_width
        addMesh(data, true)

        box: b3.BoxHull = b3.MakeOffsetBoxHull(140, 1, 30, {65, -1, 0})
        shape_def: b3.ShapeDef = b3.DefaultShapeDef()
        _ = b3.CreateHullShape(data.ground_id, shape_def, &box.base)
    } else {
        addStrip(profile, cell_size, cell_size, mirror)
        addMesh(data, false)
    }
}

// Launch a new body from the start, after a body, speed, yaw, friction or rotation change
LaunchGhostBody :: proc(world: b3.WorldId, data: ^GhostCollisionsData) {
    if b3.IS_NON_NULL(data.body_id) {
        b3.DestroyBody(data.body_id)
    }

    settings: GhostSettings = data.settings

    // PEEL drops its bodies from rest, sized in meters rather than tenths
    peel: bool = settings.scene == .Internal
    box_half: f32 = 1 if peel else 0.2
    capsule_radius: f32 = 1 if peel else 0.2
    capsule_half: f32 = 2 if peel else 0.4
    sphere_radius: f32 = 1 if peel else 0.25

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.enableContactRecycling = false
    yaw: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, settings.yaw * b3.PI / 180)

    if peel {
        body_def.position = {PEEL_PRESETS[settings.peel_preset].start_z, 80, 0}
        body_def.rotation = yaw
    } else if settings.scene == .Rail {
        // Dropped across the rail top, pitched so a box face sweeps into the rail edge at an angle. The real contact is edge on edge and perpendicular
        // to the rail, a face normal there leans along the rail and catches the body. Found in the Conveyor Circuit sample.
        pitch: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, 60 * b3.PI / 180)
        body_def.position = {GHOST_RAIL_START_X, GHOST_RAIL_HEIGHT + 0.45, -0.15}
        body_def.rotation = b3.MulQuat(pitch, yaw)
        body_def.linearVelocity = {settings.speed, 0, 0}
    } else {
        segment: int = 0
        for k in 0 ..< data.profile_count - 1 {
            if data.profile[k].x <= GHOST_START_X && GHOST_START_X < data.profile[k + 1].x {
                segment = k
                break
            }
        }

        a: b3.Vec2 = data.profile[segment]
        b: b3.Vec2 = data.profile[segment + 1]
        length: f32 = math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
        d: b3.Vec2 = {(b.x - a.x) / length, (b.y - a.y) / length}
        n: b3.Vec2 = {-d.y, d.x}
        y: f32 = a.y + (GHOST_START_X - a.x) * d.y / d.x

        lift: f32 = box_half
        if settings.body == .Sphere {
            lift = sphere_radius
        } else if settings.body == .VCapsule {
            lift = capsule_half + capsule_radius
        }
        lift += 0.01

        body_def.position = {GHOST_START_X + lift * n.x, y + lift * n.y, 0}
        slope: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisZ, math.atan2(d.y, d.x))
        body_def.rotation = b3.MulQuat(slope, yaw)
        body_def.linearVelocity = {settings.speed * d.x, settings.speed * d.y, 0}
    }

    if settings.fixed_rotation { body_def.motionLocks = {angularX = true, angularY = true, angularZ = true} }
    body_def.enableSleep = false
    body_def.name = "slider"
    data.body_id = b3.CreateBody(world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = settings.friction
    shape_def.enableSpeculativeContact = settings.speculative

    switch settings.body {
    case .Box:
        box: b3.BoxHull = b3.MakeBoxHull(1, 1, 1) if peel else b3.MakeBoxHull(0.4, 0.2, 0.4)
        data.shape_id = b3.CreateHullShape(data.body_id, shape_def, &box.base)
    case .HCapsule:
        capsule: b3.Capsule = {{0, 0, -capsule_half}, {0, 0, capsule_half}, capsule_radius}
        data.shape_id = b3.CreateCapsuleShape(data.body_id, shape_def, &capsule)
    case .VCapsule:
        capsule: b3.Capsule = {{0, -capsule_half, 0}, {0, capsule_half, 0}, capsule_radius}
        data.shape_id = b3.CreateCapsuleShape(data.body_id, shape_def, &capsule)
    case .Sphere:
        sphere: b3.Sphere = {b3.Vec3_zero, sphere_radius}
        data.shape_id = b3.CreateSphereShape(data.body_id, shape_def, &sphere)
    case .Cylinder:
        data.shape_id = b3.CreateHullShape(data.body_id, shape_def, data.peel_cylinder if peel else data.cylinder)
    }

    data.contact_bounds = b3.Shape_GetAABB(data.shape_id)
    data.run_ghost_count = 0
    data.run_steps = 0
}

// Creates the ground and launches the body
CreateGhostCollisions :: proc(world: b3.WorldId, settings: GhostSettings, data: ^GhostCollisionsData) {
    data^ = {}
    data.settings = settings
    data.cylinder = b3.CreateCylinder(0.4, 0.4, -0.2, 16)
    data.peel_cylinder = b3.CreateCylinder(2, 1, -1, 16)
    data.ground_id = b3.nullBodyId
    data.body_id = b3.nullBodyId
    data.shape_id = b3.nullShapeId

    CreateGhostGround(world, data)
    LaunchGhostBody(world, data)
}

@(private = "file")
segmentAngle :: proc(data: ^GhostCollisionsData, k: int) -> f32 {
    a: b3.Vec2 = data.profile[k]
    b: b3.Vec2 = data.profile[k + 1]
    return math.atan2(b.x - a.x, a.y - b.y)
}

// The normal points from the ground to the body. A hull face can be the reference face, so any normal within the span of face normals under the body
// is valid. At a side edge of the ground the normal may also lean off that side, perpendicular to the edge.
@(private = "file")
isGhost :: proc(data: ^GhostCollisionsData, normal: b3.Vec3, x_min, x_max, z_min, z_max: f32) -> bool {
    tolerance: f32 = 5 * b3.PI / 180
    sin_tolerance: f32 = math.sin(tolerance)
    if abs(normal.z) > sin_tolerance {
        // The manifold must reach the side it leans off
        margin: f32 = 0.05
        at_side: bool = z_min < -data.half_width + margin if normal.z < 0 else z_max > data.half_width - margin
        if !at_side {
            return true
        }
    }

    // A normal leaning off a side has a short projection, which leaves little room to lean along the edge
    planar_length: f32 = math.sqrt(normal.x * normal.x + normal.y * normal.y)
    if planar_length < sin_tolerance {
        return false
    }

    body: GhostBody = data.settings.body
    chamfer_scene: bool = data.settings.scene == .Chamfer || data.settings.scene == .Beams
    chamfer_hull: bool = chamfer_scene && (body == .Box || body == .Cylinder)

    lower: f32 = b3.PI
    upper: f32 = -b3.PI
    segment_count: int = data.profile_count - 1
    for k in 0 ..< segment_count {
        x0: f32 = min(data.profile[k].x, data.profile[k + 1].x)
        x1: f32 = max(data.profile[k].x, data.profile[k + 1].x)
        if x1 < x_min || x_max < x0 {
            continue
        }

        // A flat hull bottom resting on the top edges must keep its own normal, so for a hull only the tops count. A round body's normal comes from the
        // closest ground feature, which can be a top edge.
        if chamfer_hull && (data.profile[k].y < 0 || data.profile[k + 1].y < 0) {
            continue
        }

        angle: f32 = segmentAngle(data, k)
        lower = min(lower, angle)
        upper = max(upper, angle)
    }

    angle: f32 = math.atan2(normal.y, normal.x)
    deviation: f32 = max(lower - angle, angle - upper)
    if deviation <= 0 {
        return false
    }

    // Measure the lean outside the span in 3D so a steep side normal is not over counted
    return deviation > 0.5 * b3.PI || planar_length * math.sin(deviation) > sin_tolerance
}

// Call after each world step. Relaunches a body that finished its run, then counts the ghost manifolds on the body. Returns the ghost count for this
// step and writes up to len(reports) reports.
UpdateGhostCollisions :: proc(world: b3.WorldId, data: ^GhostCollisionsData, reports: []GhostReport) -> int {
    center: b3.Pos = b3.Body_GetWorldCenter(data.body_id)
    done: bool = center.x > data.half_length - 1 || center.y < -3
    if data.settings.scene == .Internal {
        // Run out onto the ground plane, or give up on a body knocked off the side
        done = center.x > 100 || center.y < -3 || data.run_steps > 900
    }

    if done {
        data.run_count += 1
        LaunchGhostBody(world, data)
        center = b3.Body_GetWorldCenter(data.body_id)
    }

    data.run_steps += 1

    bounds: b3.AABB = data.contact_bounds
    x_min: f32 = bounds.lowerBound.x - 0.1
    x_max: f32 = bounds.upperBound.x + 0.1
    data.contact_bounds = b3.Shape_GetAABB(data.shape_id)

    ghost_count: int = 0
    contacts: [8]b3.ContactData
    contact_count: int = int(b3.Body_GetContactData(data.body_id, &contacts[0], 8))
    for i in 0 ..< contact_count {
        body_is_a: bool = b3.ID_EQUALS(contacts[i].shapeIdA, data.shape_id)
        other_id: b3.ShapeId = contacts[i].shapeIdB if body_is_a else contacts[i].shapeIdA
        other_type: b3.ShapeType = b3.Shape_GetType(other_id)
        if other_type != .meshShape && other_type != .heightShape {
            continue
        }

        for j in 0 ..< int(contacts[i].manifoldCount) {
            manifold: ^b3.Manifold = &contacts[i].manifolds[j]

            // Speculative points that never pushed are harmless
            impulse: f32 = 0
            for k in 0 ..< int(manifold.pointCount) {
                impulse += manifold.points[k].totalNormalImpulse
            }

            if manifold.pointCount == 0 || impulse <= 0 {
                continue
            }

            z_min: f32 = max(f32)
            z_max: f32 = -max(f32)
            for k in 0 ..< int(manifold.pointCount) {
                anchor: b3.Vec3 = manifold.points[k].anchorA if body_is_a else manifold.points[k].anchorB
                z: f32 = center.z + anchor.z
                z_min = min(z_min, z)
                z_max = max(z_max, z)
            }

            normal: b3.Vec3 = -manifold.normal if body_is_a else manifold.normal
            if data.settings.scene == .Rail {
                // The rail is the same all along x, so no valid normal leans along it
                if abs(normal.x) <= math.sin(f32(5 * b3.PI / 180)) {
                    continue
                }
            } else if !isGhost(data, normal, x_min, x_max, z_min, z_max) {
                continue
            }

            if ghost_count < len(reports) {
                anchor: b3.Vec3 = manifold.points[0].anchorA if body_is_a else manifold.points[0].anchorB
                reports[ghost_count] = {point = b3.OffsetPos(center, anchor), normal = normal, separation = manifold.points[0].separation, impulse = impulse}
            }

            ghost_count += 1
        }
    }

    data.run_ghost_count += ghost_count
    data.ghost_count += ghost_count
    return ghost_count
}

DestroyGhostCollisions :: proc(data: ^GhostCollisionsData) {
    destroyGhostGroundData(data)
    b3.DestroyHull(data.cylinder)
    b3.DestroyHull(data.peel_cylinder)
    data.cylinder = nil
    data.peel_cylinder = nil
}

@(test)
GhostCollisionsTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    world_def: b3.WorldDef = b3.DefaultWorldDef()
    world_def.workerCount = 1
    world: b3.WorldId = b3.CreateWorld(world_def)
    defer b3.DestroyWorld(world)

    // every scene builds its ground (as a mesh and as a height field) and a body crosses it without the ghost scan failing
    data: GhostCollisionsData
    settings: GhostSettings = GetDefaultGhostSettings()
    CreateGhostCollisions(world, settings, &data)
    defer DestroyGhostCollisions(&data)
    reports: [4]GhostReport
    for scene in GhostScene {
        for height_field in 0 ..< 2 {
            data.settings.scene = scene
            data.settings.height_field = height_field == 1
            CreateGhostGround(world, &data)
            LaunchGhostBody(world, &data)
            for _ in 0 ..< 10 {
                b3.World_Step(world, 1.0 / 60, 4)
                _ = UpdateGhostCollisions(world, &data, reports[:])
            }
            testing.expect(t, data.profile_count >= 2, "scene has a profile")
            testing.expect(t, data.mesh_count + data.height_field_count > 0, "scene has a ground")
            pos: b3.Pos = b3.Body_GetPosition(data.body_id)
            testing.expect(t, pos.y > -3 || scene == .Cliff, "the body stays above the ground")
        }
    }
}

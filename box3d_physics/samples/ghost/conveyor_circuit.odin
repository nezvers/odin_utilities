package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"
import b3o "../.."

// A closed conveyor circuit swept from a cross section and finely tessellated, so every body slides over thousands of internal edges. Belts carry
// bodies over a washboard, up a spiral lift and a bumpy escalator, then off a sharp drop where gravity takes them down a banked trough spiral back to
// the start. A pushing manifold is counted as a ghost when its normal matches no nearby triangle and does not lie on the arc between two triangles that
// meet at a convex crease.

@(private = "file")
BodyType :: enum i32 {
    Mixed,
    Box,
    Capsule,
    Sphere,
    Cylinder,
}

@(private = "file")
BODY_TYPE_COUNT :: 5
@(private = "file")
BODY_NAMES := [?]string{"Mixed", "Box", "Capsule", "Sphere", "Cylinder"}

@(private = "file")
MAX_BODIES :: 300
@(private = "file")
MARKER_CAPACITY :: 256

// Material 0 is the rails and skirts, then the slide, then the belt directions
@(private = "file")
SLIDE_MATERIAL :: 1
@(private = "file")
FIRST_BELT_MATERIAL :: 2
@(private = "file")
YAW_BIN_COUNT :: 128
@(private = "file")
MATERIAL_COUNT :: FIRST_BELT_MATERIAL + YAW_BIN_COUNT

@(private = "file")
SEGMENT_COUNT :: 4
@(private = "file")
SLIDE_SEGMENT :: 3

// Skirt, lip, inner wall, floor, inner wall, lip, skirt
@(private = "file")
PROFILE_SEGMENT_COUNT :: 7
@(private = "file")
FLOOR_SEGMENT :: 3

// Half turns, so each spiral reverses the heading and the loop closes
@(private = "file")
LIFT_TURNS :: f32(2.5)
@(private = "file")
SLIDE_TURNS :: f32(1.5)

@(private = "file")
RADIUS :: f32(4.5)
@(private = "file")
STRAIGHT_LENGTH :: f32(16)
@(private = "file")
HALF_WIDTH :: f32(1)
@(private = "file")
RAIL_HEIGHT :: f32(0.35)
@(private = "file")
RAIL_THICKNESS :: f32(0.08)
@(private = "file")
SKIRT_DEPTH :: f32(0.4)
@(private = "file")
BASE_HEIGHT :: f32(1)
@(private = "file")
LIFT_HEIGHT :: f32(5)
@(private = "file")
BUMP_START :: f32(5)
@(private = "file")
BUMP_END :: f32(11)
@(private = "file")
BUMP_LENGTH :: f32(1)
@(private = "file")
BUMP_HEIGHT :: f32(0.06)
@(private = "file")
ESCALATOR_RISE :: f32(1.5)
@(private = "file")
STEP_LENGTH :: f32(1.5)
@(private = "file")
STEP_HEIGHT :: f32(0.15)
@(private = "file")
DROP_LENGTH :: f32(2.5)
@(private = "file")
TROUGH_BLEND_LENGTH :: f32(2)
@(private = "file")
FLOOR_ARC_ANGLE :: f32(55 * b3.DEG_TO_RAD)
@(private = "file")
BANK_ANGLE :: f32(20 * b3.DEG_TO_RAD)
@(private = "file")
BANK_RAMP_FRACTION :: f32(0.2)
@(private = "file")
SPAWN_DISTANCE :: f32(3)
@(private = "file")
HEAT_BIN_LENGTH :: f32(1)
@(private = "file")
TRACK_WINDOW :: 6

// The finest cell size of the slider (0.1 m) gives 1452 stations along 145 m, and 146 bins of one meter
@(private = "file")
MAX_STATIONS :: 1536
@(private = "file")
MAX_HEAT_BINS :: 256

@(private = "file")
FLAG_COUNT :: 3

@(private = "file")
Segment :: struct {
    length: f32,
    curvature: f32,
    name: string,
}

@(private = "file")
segments: [SEGMENT_COUNT]Segment
@(private = "file")
segment_start: [SEGMENT_COUNT]f32
@(private = "file")
total_length: f32

@(private = "file")
stations: [MAX_STATIONS]b3.Vec3
@(private = "file")
station_distances: [MAX_STATIONS]f32
@(private = "file")
tangents: [MAX_STATIONS]b3.Vec3
@(private = "file")
laterals: [MAX_STATIONS]b3.Vec3
@(private = "file")
ups: [MAX_STATIONS]b3.Vec3
@(private = "file")
troughs: [MAX_STATIONS]f32
@(private = "file")
lip_points: [MAX_STATIONS]b3.Vec3
@(private = "file")
station_count: int

@(private = "file")
heat_bin_count: int
@(private = "file")
bin_ghosts: [MAX_HEAT_BINS]int
@(private = "file")
bin_manifolds: [MAX_HEAT_BINS]int

@(private = "file")
ground_id: b3.BodyId
@(private = "file")
mesh: ^b3.MeshData
@(private = "file")
shape_id: b3.ShapeId
@(private = "file")
cylinder_hull: ^b3.HullData
@(private = "file")
materials: [MATERIAL_COUNT]b3.SurfaceMaterial

@(private = "file")
body_ids: [MAX_BODIES]b3.BodyId
@(private = "file")
contact_centers: [MAX_BODIES]b3.Pos
@(private = "file")
body_stations: [MAX_BODIES]int
@(private = "file")
body_count: int
@(private = "file")
spawn_index: int
@(private = "file")
spawn_timer: int

@(private = "file")
cell_size: f32
@(private = "file")
cell_size_edited: bool
@(private = "file")
belt_speed: f32
@(private = "file")
slide_friction: f32
@(private = "file")
target_count: i32
@(private = "file")
spawn_interval: i32
@(private = "file")
body_type: i32
@(private = "file")
tolerance_degrees: f32
@(private = "file")
contact_recycling: bool
@(private = "file")
draw_flow: bool
@(private = "file")
draw_ghosts_flag: bool
@(private = "file")
draw_heat: bool

@(private = "file")
class_counts: [GhostClass]int
@(private = "file")
flag_counts: [FLAG_COUNT]int
@(private = "file")
ghost_count: int
@(private = "file")
manifold_count: int
@(private = "file")
step_ghost_count: int
@(private = "file")
recycle_count: int
@(private = "file")
markers: [MARKER_CAPACITY]Marker
@(private = "file")
marker_count: int
@(private = "file")
marker_index: int

conveyor_circuit_create :: proc(ctx: ^b3o.SampleContext) {
    if !ctx.restart {
        b3o.SetView(ctx, -135, 35, 27.5, {0, -1, 2})
    }

    _ = b3o.AddGroundBox(ctx, 30)

    segments[0] = {STRAIGHT_LENGTH, 0, "bottom straight"}
    segments[1] = {2 * b3.PI * RADIUS * LIFT_TURNS, 1.0 / RADIUS, "spiral lift"}
    segments[2] = {STRAIGHT_LENGTH, 0, "escalator"}
    segments[SLIDE_SEGMENT] = {2 * b3.PI * RADIUS * SLIDE_TURNS, 1.0 / RADIUS, "slide"}

    total_length = 0
    for i in 0 ..< SEGMENT_COUNT {
        segment_start[i] = total_length
        total_length += segments[i].length
    }

    cylinder_hull = b3.CreateCylinder(0.4, 0.25, -0.2, 16)

    cell_size = 0.4
    cell_size_edited = false
    belt_speed = 5
    slide_friction = 0.01
    target_count = 120
    spawn_interval = 15
    body_type = i32(BodyType.Mixed)
    tolerance_degrees = 10
    contact_recycling = true
    draw_flow = true
    draw_ghosts_flag = false
    draw_heat = false

    ground_id = b3.nullBodyId
    mesh = nil
    shape_id = b3.nullShapeId
    body_count = 0
    spawn_index = 0
    spawn_timer = 0
    station_count = 0
    heat_bin_count = 1

    reset_counters()
    create_circuit(ctx)
}

conveyor_circuit_destroy :: proc(ctx: ^b3o.SampleContext) {
    destroy_circuit()
    if cylinder_hull != nil {
        b3.DestroyHull(cylinder_hull)
        cylinder_hull = nil
    }
    body_count = 0
}

@(private = "file")
smooth_step :: proc(x: f32) -> f32 {
    t: f32 = clamp(x, 0, 1)
    return t * t * (3 - 2 * t)
}

@(private = "file")
get_slide_start :: proc() -> f32 {
    return segment_start[SLIDE_SEGMENT]
}

@(private = "file")
evaluate_height :: proc(s: f32) -> f32 {
    lift0: f32 = segment_start[1]
    lift1: f32 = segment_start[2]
    slide0: f32 = get_slide_start()

    if s < lift0 {
        if BUMP_START <= s && s <= BUMP_END {
            phase: f32 = 2 * b3.PI * (s - BUMP_START) / BUMP_LENGTH
            return 0.5 * BUMP_HEIGHT * (1 - math.cos(phase))
        }

        return 0
    }

    if s < lift1 {
        return LIFT_HEIGHT * smooth_step((s - lift0) / (lift1 - lift0))
    }

    // Constant grade between parabolic blends, so every step sits on the same slope. The top blend levels out at the lip so belt speed bodies fly off
    // the edge instead of following the drop, and it shares its length with the trough blend so the steps stay on the flat channel floor.
    if s < slide0 {
        t: f32 = s - lift1
        length: f32 = slide0 - lift1
        blend: f32 = TROUGH_BLEND_LENGTH
        grade: f32 = ESCALATOR_RISE / (length - blend)

        height: f32 = LIFT_HEIGHT
        if t < blend {
            height += 0.5 * grade * t * t / blend
        } else if t < length - blend {
            height += grade * (t - 0.5 * blend)
        } else {
            r: f32 = length - t
            height += ESCALATOR_RISE - 0.5 * grade * r * r / blend
        }

        step_count: int = int((length - 2 * blend) / STEP_LENGTH)
        step_start: f32 = 0.5 * (length - f32(step_count) * STEP_LENGTH)
        if step_start <= t && t <= step_start + f32(step_count) * STEP_LENGTH {
            phase: f32 = 2 * b3.PI * (t - step_start) / STEP_LENGTH
            height += 0.5 * STEP_HEIGHT * (1 - math.cos(phase))
        }

        return height
    }

    // Steepest at the top so slow bodies leaving the belt keep moving, level at the bottom. The drop sheds the escalator rise and flattens out where
    // the base curve takes over.
    u: f32 = (s - slide0) / segments[SLIDE_SEGMENT].length
    height: f32 = LIFT_HEIGHT * (1 - 1.5 * u + 0.5 * u * u * u)

    x: f32 = (s - slide0) / DROP_LENGTH
    if x < 1 {
        height += ESCALATOR_RISE * (1 - math.sin(0.5 * b3.PI * x))
    }

    return height
}

// Zero for the belt channel and one for the slide trough, blended on the straights at either end
@(private = "file")
evaluate_trough :: proc(s: f32) -> f32 {
    slide0: f32 = get_slide_start()
    if s >= slide0 {
        return 1
    }

    entry: f32 = (s - (slide0 - TROUGH_BLEND_LENGTH)) / TROUGH_BLEND_LENGTH
    exit: f32 = 1 - s / TROUGH_BLEND_LENGTH
    return smooth_step(max(entry, exit))
}

// The slide only turns left, so a positive bank always lowers the inside of the turn
@(private = "file")
evaluate_bank :: proc(s: f32) -> f32 {
    slide0: f32 = get_slide_start()
    if s < slide0 {
        return 0
    }

    u: f32 = (s - slide0) / segments[SLIDE_SEGMENT].length
    return BANK_ANGLE * smooth_step(min(u, 1 - u) / BANK_RAMP_FRACTION)
}

// Cross section in lateral and up coordinates, traversed with air on the left. The trough bends the inner walls and floor onto one circular arc, so
// channel and trough share a grid and blend smoothly.
@(private = "file")
evaluate_profile :: proc(segment: int, alpha: f32, trough: f32) -> b3.Vec2 {
    inner: f32 = HALF_WIDTH
    outer: f32 = HALF_WIDTH + RAIL_THICKNESS

    channel: [PROFILE_SEGMENT_COUNT + 1]b3.Vec2 = {{-outer, -SKIRT_DEPTH}, {-outer, RAIL_HEIGHT}, {-inner, RAIL_HEIGHT}, {-inner, 0}, {inner, 0}, {inner, RAIL_HEIGHT}, {outer, RAIL_HEIGHT}, {outer, -SKIRT_DEPTH}}

    // The lips sit at the top of the arc
    trough_corners: [PROFILE_SEGMENT_COUNT + 1]b3.Vec2 = {{-outer, -SKIRT_DEPTH}, {-outer, inner}, {-inner, inner}, {}, {}, {inner, inner}, {outer, inner}, {outer, -SKIRT_DEPTH}}

    a: b3.Vec2 = channel[segment]
    b: b3.Vec2 = channel[segment + 1]
    p: b3.Vec2 = {a.x + alpha * (b.x - a.x), a.y + alpha * (b.y - a.y)}

    q: b3.Vec2
    if FLOOR_SEGMENT - 1 <= segment && segment <= FLOOR_SEGMENT + 1 {
        angles: [4]f32 = {-0.5 * b3.PI, -FLOOR_ARC_ANGLE, FLOOR_ARC_ANGLE, 0.5 * b3.PI}
        i: int = segment - (FLOOR_SEGMENT - 1)
        angle: f32 = angles[i] + alpha * (angles[i + 1] - angles[i])
        q = {inner * math.sin(angle), inner * (1 - math.cos(angle))}
    } else {
        ta: b3.Vec2 = trough_corners[segment]
        tb: b3.Vec2 = trough_corners[segment + 1]
        q = {ta.x + alpha * (tb.x - ta.x), ta.y + alpha * (tb.y - ta.y)}
    }

    return {p.x + trough * (q.x - p.x), p.y + trough * (q.y - p.y)}
}

@(private = "file")
get_profile_length :: proc(segment: int, trough: f32) -> f32 {
    sample_count: int = 8
    length: f32 = 0
    a: b3.Vec2 = evaluate_profile(segment, 0, trough)
    for i in 1 ..= sample_count {
        b: b3.Vec2 = evaluate_profile(segment, f32(i) / f32(sample_count), trough)
        length += math.sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
        a = b
    }

    return length
}

@(private = "file")
evaluate_center :: proc(s: f32) -> b3.Vec3 {
    x: f32 = -0.5 * STRAIGHT_LENGTH
    z: f32 = -RADIUS
    yaw: f32 = 0
    remaining: f32 = s

    for i := 0; i < SEGMENT_COUNT && remaining > 0; i += 1 {
        ds: f32 = min(remaining, segments[i].length)
        k: f32 = segments[i].curvature
        if k == 0 {
            x += ds * math.cos(yaw)
            z += ds * math.sin(yaw)
        } else {
            yaw1: f32 = yaw + k * ds
            x += (math.sin(yaw1) - math.sin(yaw)) / k
            z -= (math.cos(yaw1) - math.cos(yaw)) / k
            yaw = yaw1
        }

        remaining -= ds
    }

    return {x, BASE_HEIGHT + evaluate_height(s), z}
}

@(private = "file")
build_stations :: proc() {
    count: int = max(32, int(math.ceil(total_length / cell_size)))
    assert(count <= MAX_STATIONS, "conveyor station capacity")
    station_count = count

    for k in 0 ..< count {
        s: f32 = total_length * f32(k) / f32(count)
        station_distances[k] = s
        stations[k] = evaluate_center(s)
        troughs[k] = evaluate_trough(s)
    }

    // The chord across each station bisects a crease, so the rails stay square to the belt
    for k in 0 ..< count {
        next: b3.Vec3 = stations[(k + 1) % count]
        prev: b3.Vec3 = stations[(k + count - 1) % count]
        t: b3.Vec3 = b3.Normalize(next - prev)
        l: b3.Vec3 = b3.Normalize(b3.Cross(t, b3.Vec3_axisY))
        u: b3.Vec3 = b3.Cross(l, t)

        bank: f32 = evaluate_bank(station_distances[k])
        c: f32 = math.cos(bank)
        s: f32 = math.sin(bank)
        tangents[k] = t
        laterals[k] = c * l - s * u
        ups[k] = c * u + s * l
    }
}

@(private = "file")
make_material :: proc(index: int) -> b3.SurfaceMaterial {
    material: b3.SurfaceMaterial = b3.DefaultSurfaceMaterial()
    if index == 0 {
        material.friction = 0.2
        material.customColor = u32(b3.HexColor.CadetBlue)
        return material
    }

    if index == SLIDE_MATERIAL {
        material.friction = slide_friction
        material.customColor = u32(b3.HexColor.Silver)
        return material
    }

    // Horizontal is enough, the solver projects tangent velocity onto the contact plane
    yaw: f32 = -b3.PI + 2 * b3.PI * f32(index - FIRST_BELT_MATERIAL) / YAW_BIN_COUNT
    material.friction = 0.8
    material.tangentVelocity = {belt_speed * math.cos(yaw), 0, belt_speed * math.sin(yaw)}
    material.customColor = u32(b3.HexColor.LightSteelBlue)
    return material
}

@(private = "file")
get_station_material :: proc(station: int, profile_segment: int) -> int {
    slide: bool = station_distances[station] >= get_slide_start()
    if slide && FLOOR_SEGMENT - 1 <= profile_segment && profile_segment <= FLOOR_SEGMENT + 1 {
        return SLIDE_MATERIAL
    }

    if !slide && profile_segment == FLOOR_SEGMENT {
        direction: b3.Vec3 = stations[(station + 1) % station_count] - stations[station]
        yaw: f32 = math.atan2(direction.z, direction.x)
        bin: int = int(math.floor((yaw + b3.PI) / (2 * b3.PI) * YAW_BIN_COUNT + 0.5))
        return FIRST_BELT_MATERIAL + bin % YAW_BIN_COUNT
    }

    return 0
}

@(private = "file")
create_circuit :: proc(ctx: ^b3o.SampleContext) {
    build_stations()

    // The last row repeats the first station and welds to it, closing the loop
    // Every station shares one column layout, sized for the longer of the two sections
    column_counts: [PROFILE_SEGMENT_COUNT]int
    column_total: int = 0
    for j in 0 ..< PROFILE_SEGMENT_COUNT {
        length: f32 = max(get_profile_length(j, 0), get_profile_length(j, 1))
        column_counts[j] = max(1, int(math.ceil(length / cell_size - 0.01)))
        column_total += column_counts[j]
    }

    stride: int = column_total + 1
    assert((station_count + 1) * stride <= MESH_MAX_VERTICES, "conveyor mesh vertex capacity")
    assert(2 * station_count * column_total * 3 <= len(mb_indices), "conveyor mesh triangle capacity")

    mb_reset()
    for k in 0 ..= station_count {
        station: int = k % station_count
        center: b3.Vec3 = stations[station]
        lateral: b3.Vec3 = laterals[station]
        up: b3.Vec3 = ups[station]
        trough: f32 = troughs[station]

        p: b3.Vec2 = evaluate_profile(0, 0, trough)
        mb_vertices[mb_vertex_count] = center + p.x * lateral + p.y * up
        mb_vertex_count += 1

        for j in 0 ..< PROFILE_SEGMENT_COUNT {
            for i in 1 ..= column_counts[j] {
                p = evaluate_profile(j, f32(i) / f32(column_counts[j]), trough)
                mb_vertices[mb_vertex_count] = center + p.x * lateral + p.y * up
                mb_vertex_count += 1
            }
        }

        if k < station_count {
            p = evaluate_profile(1, 0, trough)
            lip_points[k] = center + p.x * lateral + p.y * up
        }
    }

    for k in 0 ..< station_count {
        column: int = 0
        for j in 0 ..< PROFILE_SEGMENT_COUNT {
            material: int = get_station_material(k, j)

            for _ in 0 ..< column_counts[j] {
                a: int = k * stride + column
                b: int = a + 1
                c: int = a + stride + 1
                d: int = a + stride

                // Air is on the left of the profile direction
                expected: b3.Vec3 = b3.Cross(mb_vertices[b] - mb_vertices[a], tangents[k])

                corners: [6]int = {a, b, c, c, d, a}
                if ((k + column) & 1) != 0 {
                    corners = {a, b, d, b, c, d}
                }

                for n := 0; n < 6; n += 3 {
                    v1: b3.Vec3 = mb_vertices[corners[n]]
                    v2: b3.Vec3 = mb_vertices[corners[n + 1]]
                    v3: b3.Vec3 = mb_vertices[corners[n + 2]]
                    reversed: bool = b3.Dot(b3.Cross(v2 - v1, v3 - v1), expected) < 0

                    mb_indices[mb_index_count] = i32(corners[n])
                    mb_indices[mb_index_count + 1] = i32(corners[n + 2] if reversed else corners[n + 1])
                    mb_indices[mb_index_count + 2] = i32(corners[n + 1] if reversed else corners[n + 2])
                    mb_materials[mb_index_count / 3] = u8(material)
                    mb_index_count += 3
                }

                column += 1
            }
        }
    }

    mesh_def: b3.MeshDef
    mesh_def.vertices = &mb_vertices[0]
    mesh_def.indices = &mb_indices[0]
    mesh_def.materialIndices = &mb_materials[0]
    mesh_def.vertexCount = i32(mb_vertex_count)
    mesh_def.triangleCount = i32(mb_index_count / 3)
    mesh_def.weldVertices = true
    mesh_def.weldTolerance = 0.001
    mesh_def.identifyEdges = true

    mesh = b3.CreateMesh(mesh_def, nil, 0)

    for i in 0 ..< MATERIAL_COUNT {
        materials[i] = make_material(i)
    }

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.name = "circuit"
    ground_id = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.materials = &materials[0]
    shape_def.materialCount = MATERIAL_COUNT
    shape_id = b3.CreateMeshShape(ground_id, shape_def, mesh, b3.Vec3_one)

    AdjacencyBuild(mesh)

    heat_bin_count = max(1, int(total_length / HEAT_BIN_LENGTH + 0.5))
    assert(heat_bin_count <= MAX_HEAT_BINS, "conveyor heat bin capacity")
    bin_ghosts = {}
    bin_manifolds = {}

    // Station indices changed, so every body needs a fresh search
    for i in 0 ..< body_count {
        body_stations[i] = b3.NULL_INDEX
    }

    marker_count = 0
    marker_index = 0
}

// The body holding the mesh shapes must go before the mesh data
@(private = "file")
destroy_circuit :: proc() {
    if b3.IS_NON_NULL(ground_id) {
        if b3.Body_IsValid(ground_id) {
            b3.DestroyBody(ground_id)
        }
        ground_id = b3.nullBodyId
    }

    if mesh != nil {
        b3.DestroyMesh(mesh)
        mesh = nil
    }
}

@(private = "file")
update_materials :: proc() {
    for i in 1 ..< MATERIAL_COUNT {
        b3.Shape_SetMeshMaterial(shape_id, make_material(i), i32(i))
    }
}

@(private = "file")
get_spawn_position :: proc() -> b3.Pos {
    center: b3.Vec3 = evaluate_center(SPAWN_DISTANCE)
    lateral: f32 = b3o.RandomFloatRange(-0.6, 0.6)
    return {center.x, center.y + 1.2, center.z + lateral}
}

@(private = "file")
spawn_body :: proc(ctx: ^b3o.SampleContext) {
    type: BodyType = BodyType(1 + spawn_index % (BODY_TYPE_COUNT - 1)) if BodyType(body_type) == .Mixed else BodyType(body_type)
    spawn_index += 1

    body_def: b3.BodyDef = b3.DefaultBodyDef()
    body_def.type = .dynamicBody
    body_def.position = get_spawn_position()
    body_def.rotation = b3o.RandomQuat()

    // A jammed body would fall asleep on a moving belt
    body_def.enableSleep = false
    body_def.enableContactRecycling = contact_recycling
    body_id: b3.BodyId = b3.CreateBody(ctx.world, body_def)

    shape_def: b3.ShapeDef = b3.DefaultShapeDef()
    shape_def.baseMaterial.friction = 0.6

    // Round bodies would roll back down the helix without it
    shape_def.baseMaterial.rollingResistance = 0.3

    #partial switch type {
    case .Box:
        half_length: f32 = 0.4 if (spawn_index & 1) != 0 else 0.25
        box: b3.BoxHull = b3.MakeBoxHull(half_length, 0.15, 0.25)
        _ = b3.CreateHullShape(body_id, shape_def, &box.base)

    case .Capsule:
        capsule: b3.Capsule = {{-0.3, 0, 0}, {0.3, 0, 0}, 0.15}
        _ = b3.CreateCapsuleShape(body_id, shape_def, &capsule)

    case .Sphere:
        sphere: b3.Sphere = {b3.Vec3_zero, 0.25}
        _ = b3.CreateSphereShape(body_id, shape_def, &sphere)

    case:
        _ = b3.CreateHullShape(body_id, shape_def, cylinder_hull)
    }

    body_ids[body_count] = body_id
    body_stations[body_count] = b3.NULL_INDEX
    body_count += 1
}

@(private = "file")
destroy_bodies :: proc() {
    for i in 0 ..< body_count {
        b3.DestroyBody(body_ids[i])
    }

    body_count = 0
    spawn_index = 0
    spawn_timer = 0
}

@(private = "file")
reset_counters :: proc() {
    class_counts = {}
    flag_counts = {}
    ghost_count = 0
    manifold_count = 0
    step_ghost_count = 0
    recycle_count = 0
    marker_count = 0
    marker_index = 0
    bin_ghosts = {}
    bin_manifolds = {}
}

// Bodies move far less than a station per step, so a local search follows a body along the track and keeps it from snapping to a spiral layer above
// or below. A body that fell off gets a full search.
@(private = "file")
find_station :: proc(point: b3.Vec3, hint: int) -> int {
    count: int = station_count
    best: int = 0
    best_distance_squared: f32 = max(f32)

    if hint != b3.NULL_INDEX {
        for offset in -TRACK_WINDOW ..= TRACK_WINDOW {
            k: int = (hint + offset + count) % count
            distance_squared: f32 = b3.LengthSquared(point - stations[k])
            if distance_squared < best_distance_squared {
                best_distance_squared = distance_squared
                best = k
            }
        }

        if best_distance_squared < 4 {
            return best
        }
    }

    for k in 0 ..< count {
        distance_squared: f32 = b3.LengthSquared(point - stations[k])
        if distance_squared < best_distance_squared {
            best_distance_squared = distance_squared
            best = k
        }
    }

    return best
}

@(private = "file")
get_heat_bin :: proc(station: int) -> int {
    return station * heat_bin_count / station_count
}

@(private = "file")
count_conveyor_ghosts :: proc(body_id: b3.BodyId, center: b3.Pos, heat_bin: int) {
    AdjacencySetTolerance(tolerance_degrees)

    contacts: [16]b3.ContactData
    contact_count: int = int(b3.Body_GetContactData(body_id, &contacts[0], 16))

    for i in 0 ..< contact_count {
        body_is_a: bool = b3.ID_EQUALS(b3.Shape_GetBody(contacts[i].shapeIdA), body_id)
        other_id: b3.ShapeId = contacts[i].shapeIdB if body_is_a else contacts[i].shapeIdA
        if b3.Shape_GetType(other_id) != .meshShape {
            continue
        }

        for j in 0 ..< int(contacts[i].manifoldCount) {
            manifold: ^b3.Manifold = &contacts[i].manifolds[j]
            normal: b3.Vec3 = -manifold.normal if body_is_a else manifold.normal

            // Speculative points that never pushed are harmless. Clustering hands every point the normal of one member, so the manifold is sound if any
            // pushing point owns that normal.
            push_count: int = 0
            first_push: int = 0
            admitted: bool = false
            for k := 0; k < int(manifold.pointCount) && !admitted; k += 1 {
                point: ^b3.ManifoldPoint = &manifold.points[k]
                if point.totalNormalImpulse <= 0 {
                    continue
                }

                first_push = k if push_count == 0 else first_push
                push_count += 1
                admitted = AdjacencyAdmitsPoint(normal, point)
            }

            if push_count == 0 {
                continue
            }

            manifold_count += 1
            bin_manifolds[heat_bin] += 1

            if admitted {
                continue
            }

            point: ^b3.ManifoldPoint = &manifold.points[first_push]
            ghost_count += 1
            bin_ghosts[heat_bin] += 1
            step_ghost_count += 1
            class_counts[AdjacencyClassify(point)] += 1
            // vendor: no per point meshFlags; the flags of the touched triangle stand in
            mesh_flags: [^]u8 = b3.GetMeshFlags(adj_mesh)
            if mesh_flags != nil {
                for bit in 0 ..< FLAG_COUNT {
                    flag_counts[bit] += int((mesh_flags[point.triangleIndex] >> u32(bit)) & 1)
                }
            }

            anchor: b3.Vec3 = point.anchorA if body_is_a else point.anchorB
            markers[marker_index] = {b3.OffsetPos(center, anchor), normal}
            marker_index = (marker_index + 1) % MARKER_CAPACITY
            marker_count = min(marker_count + 1, MARKER_CAPACITY)
        }
    }
}

// Contacts are computed at the start of the step and anchors stay relative to that body position. A fast body moves past the margin within a step, so
// the end position would query the wrong triangles.
conveyor_circuit_step :: proc(ctx: ^b3o.SampleContext, dt: f32) {
    for i in 0 ..< body_count {
        contact_centers[i] = b3.Body_GetWorldCenter(body_ids[i])
    }
}

conveyor_circuit_render :: proc(ctx: ^b3o.SampleContext) {
    if ctx.did_step {
        step_ghost_count = 0

        for i := 0; i < body_count; i += 1 {
            body_id: b3.BodyId = body_ids[i]
            position: b3.Pos = b3.Body_GetPosition(body_id)

            // Off the belt and on the ground, so drop it back in at the start
            if position.y < BASE_HEIGHT - 0.5 {
                b3.Body_SetTransform(body_id, get_spawn_position(), b3o.RandomQuat())
                b3.Body_SetLinearVelocity(body_id, b3.Vec3_zero)
                b3.Body_SetAngularVelocity(body_id, b3.Vec3_zero)
                body_stations[i] = b3.NULL_INDEX
                recycle_count += 1
                continue
            }

            body_stations[i] = find_station(contact_centers[i], body_stations[i])
            count_conveyor_ghosts(body_id, contact_centers[i], get_heat_bin(body_stations[i]))
        }

        spawn_timer += 1
        if body_count < int(target_count) && spawn_timer >= int(spawn_interval) {
            spawn_body(ctx)
            spawn_timer = 0
        }
    }

    // not ported: the statistics lines of the C++ Step() are inside of `#if 0` there too

    if draw_flow {
        stride: int = max(1, station_count / 96)
        slide0: f32 = get_slide_start()
        for k := 0; k < station_count; k += stride {
            if station_distances[k] >= slide0 {
                continue
            }

            p: b3.Vec3 = stations[k] + 0.05 * ups[k]
            t: b3.Vec3 = tangents[k]
            b3o.DrawArrow(p, p + 0.25 * belt_speed * t, b3o.MakeColor(.Gold))
        }
    }

    if draw_heat {
        draw_heat_strip()
    }

    if draw_ghosts_flag {
        for i in 0 ..< marker_count {
            p: b3.Pos = markers[i].point
            b3o.DrawPoint(p, 8, b3o.MakeColor(.Red))
            b3o.DrawLine(p, p + 0.5 * markers[i].normal, b3o.MakeColor(.Red))
        }
    }
}

// The strip runs along the outer lip. Each metre of track is a tick, gray before any traffic and green while clean. Ghosts raise a bar whose height
// follows the count and whose color runs from gold to red with the rate.
@(private = "file")
draw_heat_strip :: proc() {
    max_ghosts: int = 1
    max_rate: f32 = 0
    for i in 0 ..< heat_bin_count {
        max_ghosts = max(max_ghosts, bin_ghosts[i])
        if bin_manifolds[i] > 0 {
            max_rate = max(max_rate, f32(bin_ghosts[i]) / f32(bin_manifolds[i]))
        }
    }

    idle: b3o.Vec4 = b3o.MakeColor(.DimGray)
    clean: b3o.Vec4 = b3o.MakeColor(.LimeGreen)
    low: b3o.Vec4 = b3o.MakeColor(.Gold)
    high: b3o.Vec4 = b3o.MakeColor(.Red)

    for i in 0 ..< heat_bin_count {
        first: int = i * station_count / heat_bin_count
        last: int = (i + 1) * station_count / heat_bin_count
        a: b3.Vec3 = lip_points[first] + 0.05 * b3.Vec3_axisY
        b: b3.Vec3 = lip_points[last % station_count] + 0.05 * b3.Vec3_axisY

        color: b3o.Vec4 = clean if bin_manifolds[i] > 0 else idle
        // the C++ line has a width of 0.04 m in the world, the framework draws pixel widths
        b3o.DrawLineEx(a, b, color, 3)

        if bin_ghosts[i] == 0 {
            continue
        }

        rate: f32 = f32(bin_ghosts[i]) / f32(bin_manifolds[i])
        t: f32 = rate / max_rate if max_rate > 0 else 1
        bar_color: b3o.Vec4 = {low.x + t * (high.x - low.x), low.y + t * (high.y - low.y), low.z + t * (high.z - low.z), 1}

        height: f32 = 0.2 + 1.8 * f32(bin_ghosts[i]) / f32(max_ghosts)
        base: b3.Vec3 = lip_points[(first + last) / 2 % station_count]
        b3o.DrawLineEx(base, base + height * b3.Vec3_axisY, bar_color, 5)
    }
}

conveyor_circuit_controls :: proc(ctx: ^b3o.SampleContext) {
    ui: ^b3o.Ui = ctx.ui
    rebuild: bool = false
    respawn: bool = false

    // The C++ rebuilds when the slider is released (IsItemDeactivatedAfterEdit)
    if b3o.UiSlider(ui, "Cell Size (m)", &cell_size, 0.1, 0.5) {
        cell_size_edited = true
    }
    if cell_size_edited && !ctx.input.mouse_down[.LEFT] {
        cell_size_edited = false
        rebuild = true
    }

    if b3o.UiSlider(ui, "Belt Speed (m/s)", &belt_speed, 0, 6) {
        update_materials()
    }

    if b3o.UiSlider(ui, "Slide Friction", &slide_friction, 0, 0.2) {
        update_materials()
    }

    b3o.UiSliderInt(ui, "Body Count", &target_count, 1, MAX_BODIES)
    b3o.UiSliderInt(ui, "Spawn Interval", &spawn_interval, 1, 60)

    if b3o.UiCombo(ui, "Bodies", &body_type, BODY_NAMES[:]) {
        respawn = true
    }

    if b3o.UiCheckbox(ui, "Contact Recycling", &contact_recycling) {
        for i in 0 ..< body_count {
            b3.Body_EnableContactRecycling(body_ids[i], contact_recycling)
        }
    }

    b3o.UiSlider(ui, "Ghost Tolerance (deg)", &tolerance_degrees, 1, 20)
    b3o.UiCheckbox(ui, "Draw Flow", &draw_flow)
    b3o.UiCheckbox(ui, "Draw Ghosts", &draw_ghosts_flag)
    b3o.UiCheckbox(ui, "Draw Heat", &draw_heat)

    respawn |= b3o.UiButton(ui, "Respawn")
    if b3o.UiButton(ui, "Reset Counters") {
        reset_counters()
    }

    if rebuild {
        destroy_circuit()
        create_circuit(ctx)
        reset_counters()
    }

    if respawn {
        destroy_bodies()
        reset_counters()
    }

    // Shrinking the count drops the newest bodies
    for body_count > int(target_count) {
        body_count -= 1
        b3.DestroyBody(body_ids[body_count])
    }
}

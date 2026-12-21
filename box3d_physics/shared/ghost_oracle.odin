// Port of box3d/shared/ghost_oracle.c + .h
package box3d_shared

// Separated-pose oracle for mesh ghost handling. With the hull clear of the mesh the union of the triangles is the reference surface, and none
// of the Voronoi logic under test is needed to judge a contact against it.
//
// A normal is valid at a mesh location when the union has it there: the face normal of a triangle containing the location, or a proximal normal,
// meaning the location is the closest union point to a point a little way out along the normal. That second test gives the convex edge wedge and
// the vertex cone exactly, and nothing at a concave crease beyond the two face normals. A manifold shares one normal across its points, so it is
// a ghost when the normal is valid at none of its points within linear slop of its deepest.
//
// The contacts the union itself has are the local minima of the distance between the hull and the union. A triangle's closest pair (GJK) is one
// unless a triangle that also contains its mesh point is closer to the hull. The distance to a triangle is convex over the triangle, so that test
// is exact. The union closest pair must be represented by a collided point, otherwise the contact was missed.

import "core:sync"
import "base:runtime"
import "core:math"
import "core:testing"
import b3 "../box3d"

OracleScene :: enum {
    Flat,
    Fan,
    Crest,
    Valley,
    Ridge,
    SaddleRidge,
    Rail,
    Wave,
}

ORACLE_SCENE_COUNT :: len(OracleScene)

ORACLE_SCENE_NAMES: [OracleScene]string = {
    .Flat = "flat",
    .Fan = "fan",
    .Crest = "crest",
    .Valley = "valley",
    .Ridge = "ridge",
    .SaddleRidge = "saddle ridge",
    .Rail = "rail",
    .Wave = "wave",
}

ORACLE_MAX_TRIANGLES :: 256
ORACLE_MAX_POINTS :: 128

// Poses per scene in the unit test, and in the sample scan so the two report the same counts
ORACLE_SCAN_POSES :: 500

OracleVerdict :: enum {
    // Face normal of a triangle containing the point
    Face,
    // Proximal normal at an edge or vertex
    Feature,
    // Not valid here, but valid at a deep point of the same manifold
    Shared,
    // Point of a manifold whose normal is valid at none of its deep points
    Ghost,
}

OraclePair :: struct {
    triangle_index: i32,
    vertices: [3]b3.Vec3,
    face_normal: b3.Vec3,
    mesh_point: b3.Vec3,
    hull_point: b3.Vec3,
    normal: b3.Vec3,
    distance: f32,
    owned: bool,
    // Triangle index of a closer triangle containing the mesh point, or -1
    dominated_by: i32,
}

// The union of the triangles near the hull. Depends only on the pose, not on the collider.
OracleReference :: struct {
    // Distance between the hull and the mesh
    distance: f32,
    closest_mesh_point: b3.Vec3,
    closest_hull_point: b3.Vec3,
    pairs: [ORACLE_MAX_TRIANGLES]OraclePair,
    pair_count: int,
}

OraclePoint :: struct {
    point: b3.Vec3,
    // Closest point on the point's triangle
    mesh_point: b3.Vec3,
    normal: b3.Vec3,
    // Geometric separation, without the mesh rest offset the collider subtracts
    separation: f32,
    triangle_index: i32,
    verdict: OracleVerdict,
}

// The collider output judged against the reference
OracleResult :: struct {
    points: [ORACLE_MAX_POINTS]OraclePoint,
    point_count: int,
    // Ghost manifolds
    ghost_count: int,
    // The union closest pair has no collided point
    missed: bool,
}

OraclePose :: struct {
    box: b3.BoxHull,
    transform: b3.Transform,
    reference: OracleReference,
    // Collided without and with ghost handling
    raw: OracleResult,
    handled: OracleResult,
}

OracleScan :: struct {
    // Separated poses
    valid_count: int,
    // Poses with a ghost manifold, without and with ghost handling
    raw_ghost_poses: int,
    ghost_poses: int,
    // Poses where ghost handling lost the closest pair
    missed_poses: int,
    // Pose indices, -1 for none
    first_ghost: int,
    first_missed: int,
}

// The poses keep the hull separated by at least this much, where the closest direction is well defined
OracleMinDistance :: proc() -> f32 {
    return 0.1 * b3.LINEAR_SLOP()
}

// The rail of the ghost collision scenes (ghost_collisions.h), defined here and used by ghost_collisions.odin too
GHOST_RAIL_HEIGHT :: f32(0.35)
GHOST_RAIL_THICKNESS :: f32(0.08)

// The wave scene is the largest, 169 vertices and 288 triangles
@(private="file") ORACLE_MAX_VERTICES :: 256
@(private="file") ORACLE_MAX_INDICES :: 3 * 512
@(private="file") ORACLE_MAX_MANIFOLDS :: 128
@(private="file") ORACLE_CONTAIN_TOLERANCE :: 1.0e-4

@(private="file")
OracleBuilder :: struct {
    vertices: [ORACLE_MAX_VERTICES]b3.Vec3,
    indices: [ORACLE_MAX_INDICES]i32,
    vertex_count: int,
    index_count: int,
}

// One builder for all scenes: CreateMesh copies what it needs
@(private="file")
builder: OracleBuilder

@(private="file")
addVertex :: proc(vertex: b3.Vec3) -> int {
    assert(builder.vertex_count < ORACLE_MAX_VERTICES)
    if builder.vertex_count == ORACLE_MAX_VERTICES { return 0 }
    builder.vertices[builder.vertex_count] = vertex
    builder.vertex_count += 1
    return builder.vertex_count - 1
}

// Winds the triangle to face the given direction
@(private="file")
addTriangle :: proc(a: int, b: int, c: int, facing: b3.Vec3) {
    assert(builder.index_count + 3 <= ORACLE_MAX_INDICES)
    if builder.index_count + 3 > ORACLE_MAX_INDICES { return }
    bb: int = b
    cc: int = c
    va: b3.Vec3 = builder.vertices[a]
    normal: b3.Vec3 = b3.Cross(builder.vertices[b] - va, builder.vertices[c] - va)
    if b3.Dot(normal, facing) < 0 {
        bb, cc = cc, bb
    }
    builder.indices[builder.index_count] = i32(a)
    builder.indices[builder.index_count + 1] = i32(bb)
    builder.indices[builder.index_count + 2] = i32(cc)
    builder.index_count += 3
}

@(private="file")
HeightProc :: proc(x: f32, z: f32) -> f32

// Up facing grid with alternating diagonals
@(private="file")
buildGrid :: proc(count_x: int, count_z: int, cell_size: f32, height: HeightProc) {
    x0: f32 = -0.5 * cell_size * f32(count_x)
    z0: f32 = -0.5 * cell_size * f32(count_z)
    base: int = builder.vertex_count
    for k in 0 ..= count_z {
        for i in 0 ..= count_x {
            x: f32 = x0 + cell_size * f32(i)
            z: f32 = z0 + cell_size * f32(k)
            addVertex({x, height(x, z), z})
        }
    }

    stride: int = count_x + 1
    for k in 0 ..< count_z {
        for i in 0 ..< count_x {
            a: int = base + k * stride + i
            b: int = a + 1
            c: int = a + stride + 1
            d: int = a + stride
            if (i + k) & 1 != 0 {
                addTriangle(a, d, b, b3.Vec3_axisY)
                addTriangle(b, d, c, b3.Vec3_axisY)
            } else {
                addTriangle(a, d, c, b3.Vec3_axisY)
                addTriangle(a, c, b, b3.Vec3_axisY)
            }
        }
    }
}

@(private="file")
flatHeight :: proc(x: f32, z: f32) -> f32 {
    return 0
}

@(private="file")
crestHeight :: proc(x: f32, z: f32) -> f32 {
    return -0.26795 * abs(x)
}

@(private="file")
valleyHeight :: proc(x: f32, z: f32) -> f32 {
    return 0.26795 * abs(x)
}

@(private="file")
ridgeHeight :: proc(x: f32, z: f32) -> f32 {
    return -abs(x)
}

// libm trig differs in the last bit between platforms, which would make each a different mesh
@(private="file")
waveHeight :: proc(x: f32, z: f32) -> f32 {
    s1: f32 = b3.ComputeCosSin(2.3 * x + 0.4).sine
    c1: f32 = b3.ComputeCosSin(1.7 * z).cosine
    s2: f32 = b3.ComputeCosSin(4.1 * z - 1.3 * x).sine
    return 0.12 * s1 * c1 + 0.05 * s2
}

@(private="file")
buildFan :: proc() {
    center: int = addVertex(b3.Vec3_zero)
    for i in 0 ..< 6 {
        cs: b3.CosSin = b3.ComputeCosSin((f32(i) + 0.5) * b3.PI / 3)
        addVertex({2 * cs.cosine, 0, 2 * cs.sine})
    }
    for i in 0 ..< 6 {
        addTriangle(center, 1 + i, 1 + (i + 1) % 6, b3.Vec3_axisY)
    }
}

// A ridge along x running into a rising wall, so the ridge end is a saddle vertex
@(private="file")
buildSaddleRidge :: proc() {
    xs: [3]f32 = {-2, 0, 1}
    crests: [3]f32 = {-0.004, 0, 0.3}
    sides: [3]f32 = {-0.7, -0.7, -0.4}
    for i in 0 ..< 3 {
        addVertex({xs[i], sides[i], -1})
        addVertex({xs[i], crests[i], 0})
        addVertex({xs[i], sides[i], 1})
    }
    for i in 0 ..< 2 {
        for k in 0 ..< 2 {
            a: int = 3 * i + k
            addTriangle(a, a + 1, a + 3, b3.Vec3_axisY)
            addTriangle(a + 3, a + 1, a + 4, b3.Vec3_axisY)
        }
    }
}

// A wall facing -z meeting a narrow top at a convex edge, like a conveyor side rail
@(private="file")
buildRail :: proc() {
    section_z: [4]f32 = {0, 0, GHOST_RAIL_THICKNESS, GHOST_RAIL_THICKNESS}
    section_y: [4]f32 = {0, GHOST_RAIL_HEIGHT, GHOST_RAIL_HEIGHT, 0}
    columns: int = 5
    for row in 0 ..< 4 {
        for column in 0 ..< columns {
            addVertex({-0.5 + 0.25 * f32(column), section_y[row], section_z[row]})
        }
    }

    facings: [3]b3.Vec3 = {{0, 0, -1}, b3.Vec3_axisY, b3.Vec3_axisZ}
    for row in 0 ..< 3 {
        for column in 0 ..< columns - 1 {
            a: int = columns * row + column
            b: int = a + 1
            c: int = a + columns + 1
            d: int = a + columns
            if (row + column) & 1 != 0 {
                addTriangle(a, d, b, facings[row])
                addTriangle(d, c, b, facings[row])
            } else {
                addTriangle(a, d, c, facings[row])
                addTriangle(c, b, a, facings[row])
            }
        }
    }
}

// Caller destroys with b3.DestroyMesh
CreateOracleMesh :: proc(scene: OracleScene) -> ^b3.MeshData {
    builder.vertex_count = 0
    builder.index_count = 0

    switch scene {
    case .Flat: buildGrid(6, 6, 0.5, flatHeight)
    case .Fan: buildFan()
    case .Crest: buildGrid(8, 4, 0.5, crestHeight)
    case .Valley: buildGrid(8, 4, 0.5, valleyHeight)
    case .Ridge: buildGrid(6, 4, 0.5, ridgeHeight)
    case .SaddleRidge: buildSaddleRidge()
    case .Rail: buildRail()
    case .Wave: buildGrid(12, 12, 0.25, waveHeight)
    }

    def: b3.MeshDef
    def.vertices = raw_data(builder.vertices[:])
    def.stride = size_of(b3.Vec3)
    def.vertexCount = i32(builder.vertex_count)
    def.indices = raw_data(builder.indices[:])
    def.triangleCount = i32(builder.index_count / 3)
    def.weldVertices = true
    def.weldTolerance = 0.001
    def.identifyEdges = true
    return b3.CreateMesh(def, nil, 0)
}

// Local state and 24 bits per draw, which the global 15 bit generator does not give
@(private="file")
OracleRandom :: struct {
    state: u32,
}

@(private="file")
randomUnit :: proc(random: ^OracleRandom) -> f32 {
    x: u32 = random.state
    x ~= x << 13
    x ~= x >> 17
    x ~= x << 5
    random.state = x
    return f32(x >> 8) / 16777216.0
}

@(private="file")
randomRange :: proc(random: ^OracleRandom, lower: f32, upper: f32) -> f32 {
    return lower + (upper - lower) * randomUnit(random)
}

@(private="file")
randomDirection :: proc(random: ^OracleRandom) -> b3.Vec3 {
    for _ in 0 ..< 16 {
        v: b3.Vec3
        v.x = randomRange(random, -1, 1)
        v.y = randomRange(random, -1, 1)
        v.z = randomRange(random, -1, 1)
        length_squared: f32 = b3.LengthSquared(v)
        if 0.01 < length_squared && length_squared <= 1 {
            return (1 / math.sqrt(length_squared)) * v
        }
    }
    return b3.Vec3_axisY
}

// Direction within the given angle of the axis
@(private="file")
randomTilt :: proc(random: ^OracleRandom, axis: b3.Vec3, max_angle: f32) -> b3.Vec3 {
    perp: b3.Vec3 = b3.Cross(axis, randomDirection(random))
    length: f32 = b3.Length(perp)
    if length < 1.0e-4 { return axis }
    perp = (1 / length) * perp
    cs: b3.CosSin = b3.ComputeCosSin(randomRange(random, 0, max_angle))
    return cs.cosine * axis + cs.sine * perp
}

@(private="file")
collectPair :: proc "c" (a: b3.Vec3, b: b3.Vec3, c: b3.Vec3, triangle_index: i32, user_context: rawptr) -> bool {
    context = runtime.default_context()
    reference: ^OracleReference = cast(^OracleReference)user_context

    // A truncated union would misjudge the pose
    assert(reference.pair_count < ORACLE_MAX_TRIANGLES)
    if reference.pair_count == ORACLE_MAX_TRIANGLES { return false }

    pair: ^OraclePair = &reference.pairs[reference.pair_count]
    pair^ = {}
    pair.triangle_index = triangle_index
    pair.vertices = {a, b, c}
    pair.face_normal = b3.Normalize(b3.Cross(b - a, c - a))
    pair.owned = true
    pair.dominated_by = -1
    reference.pair_count += 1
    return true
}

// From Real-time Collision Detection, p141
@(private="file")
closestPointOnTriangle :: proc(p: b3.Vec3, a: b3.Vec3, b: b3.Vec3, c: b3.Vec3) -> b3.Vec3 {
    ab: b3.Vec3 = b - a
    ac: b3.Vec3 = c - a
    ap: b3.Vec3 = p - a
    d1: f32 = b3.Dot(ab, ap)
    d2: f32 = b3.Dot(ac, ap)
    if d1 <= 0 && d2 <= 0 { return a }

    bp: b3.Vec3 = p - b
    d3: f32 = b3.Dot(ab, bp)
    d4: f32 = b3.Dot(ac, bp)
    if d3 >= 0 && d4 <= d3 { return b }

    vc: f32 = d1 * d4 - d3 * d2
    if vc <= 0 && d1 >= 0 && d3 <= 0 {
        return (a + (d1 / (d1 - d3)) * (ab))
    }

    cp: b3.Vec3 = p - c
    d5: f32 = b3.Dot(ab, cp)
    d6: f32 = b3.Dot(ac, cp)
    if d6 >= 0 && d5 <= d6 { return c }

    vb: f32 = d5 * d2 - d1 * d6
    if vb <= 0 && d2 >= 0 && d6 <= 0 {
        return (a + (d2 / (d2 - d6)) * (ac))
    }

    va: f32 = d3 * d6 - d5 * d4
    if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 {
        w: f32 = (d4 - d3) / ((d4 - d3) + (d5 - d6))
        return (b + (w) * (c - b))
    }

    denom: f32 = 1 / (va + vb + vc)
    v: f32 = vb * denom
    w: f32 = vc * denom
    return a + (v * ab + w * ac)
}

// The closest pair of each nearby triangle and the union distance
@(private="file")
computePairs :: proc(reference: ^OracleReference, mesh: ^b3.MeshData, hull: ^b3.HullData, transform: b3.Transform) -> f32 {
    reference.pair_count = 0

    bounds: b3.AABB = b3.ComputeHullAABB(hull, transform)
    // Collided points can be well past the speculative distance and the proximal test looks around them
    margin: f32 = 0.25
    bounds.lowerBound -= {margin, margin, margin}
    bounds.upperBound += {margin, margin, margin}

    mesh_shape: b3.Mesh = {data = mesh, scale = b3.Vec3_one}
    b3.QueryMesh(mesh_shape, bounds, collectPair, reference)

    min_distance: f32 = max(f32)
    for i in 0 ..< reference.pair_count {
        pair: ^OraclePair = &reference.pairs[i]
        input: b3.DistanceInput
        input.proxyA = {raw_data(pair.vertices[:]), 3, 0}
        input.proxyB = {b3.GetHullPoints(hull), hull.vertexCount, 0}
        input.transform = transform
        input.useRadii = false
        cache: b3.SimplexCache
        output: b3.DistanceOutput = b3.ShapeDistance(input, &cache, nil, 0)
        pair.mesh_point = output.pointA
        pair.hull_point = output.pointB
        pair.normal = output.normal
        pair.distance = output.distance

        if output.distance < min_distance {
            min_distance = output.distance
            reference.closest_mesh_point = output.pointA
            reference.closest_hull_point = output.pointB
        }
    }

    reference.distance = min_distance
    return min_distance
}

@(private="file")
triangleContains :: proc(pair: ^OraclePair, point: b3.Vec3) -> bool {
    closest: b3.Vec3 = closestPointOnTriangle(point, pair.vertices[0], pair.vertices[1], pair.vertices[2])
    return b3.DistanceSquared(closest, point) < ORACLE_CONTAIN_TOLERANCE * ORACLE_CONTAIN_TOLERANCE
}

// A closest pair is a contact of the union unless a closer triangle also contains its mesh point
@(private="file")
computeOwnership :: proc(reference: ^OracleReference) {
    // Ties along shared features differ only by GJK round off
    tie_tolerance: f32 = 0.02 * b3.LINEAR_SLOP()

    for i in 0 ..< reference.pair_count {
        pair: ^OraclePair = &reference.pairs[i]
        pair.owned = true
        pair.dominated_by = -1
        for j in 0 ..< reference.pair_count {
            other: ^OraclePair = &reference.pairs[j]
            if j == i || other.distance >= pair.distance - tie_tolerance { continue }
            if triangleContains(other, pair.mesh_point) {
                pair.owned = false
                pair.dominated_by = other.triangle_index
                break
            }
        }
    }
}

// On success the reference holds the closest pairs of the returned pose
@(private="file")
makeOraclePose :: proc(reference: ^OracleReference, mesh: ^b3.MeshData, scene: OracleScene, index: int, box: ^b3.BoxHull, transform: ^b3.Transform) -> bool {
    random: OracleRandom = {0x9E3779B9 ~ (2654435761 * u32(index + 1)) ~ (40503 * u32(scene))}
    for _ in 0 ..< 4 {
        randomUnit(&random)
    }

    vertices: [^]b3.Vec3 = b3.GetMeshVertices(mesh)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(mesh)
    triangle_index: int = int(randomUnit(&random) * f32(mesh.triangleCount))
    triangle_index = triangle_index if triangle_index < int(mesh.triangleCount) else int(mesh.triangleCount) - 1
    a: b3.Vec3 = vertices[triangles[triangle_index].index1]
    b: b3.Vec3 = vertices[triangles[triangle_index].index2]
    c: b3.Vec3 = vertices[triangles[triangle_index].index3]
    face_normal: b3.Vec3 = b3.Normalize(b3.Cross(b - a, c - a))

    u: f32 = randomUnit(&random)
    v: f32 = randomUnit(&random)
    if u + v > 1 {
        u = 1 - u
        v = 1 - v
    }

    target: b3.Vec3 = a + (u * (b - a) + v * (c - a))

    hx: f32 = randomRange(&random, 0.05, 0.4)
    hy: f32 = randomRange(&random, 0.05, 0.4)
    hz: f32 = randomRange(&random, 0.05, 0.4)
    box^ = b3.MakeBoxHull(hx, hy, hz)

    // Half the boxes rest nearly flat on the face, where parallel faces make ties
    rotation: b3.Quat
    if randomUnit(&random) < 0.5 {
        up: b3.Vec3 = randomTilt(&random, face_normal, 0.2)
        align: b3.Quat = b3.ComputeQuatBetweenUnitVectors(b3.Vec3_axisY, up)
        yaw: b3.Quat = b3.MakeQuatFromAxisAngle(b3.Vec3_axisY, randomRange(&random, -b3.PI, b3.PI))
        rotation = b3.MulQuat(align, yaw)
    } else {
        axis: b3.Vec3 = randomDirection(&random)
        rotation = b3.MakeQuatFromAxisAngle(axis, randomRange(&random, -b3.PI, b3.PI))
    }

    approach: b3.Vec3 = randomTilt(&random, face_normal, 1)

    // Put the hull support point against the target
    hull_points: [^]b3.Vec3 = b3.GetHullPoints(&box.base)
    local_direction: b3.Vec3 = b3.InvRotateVector(rotation, -approach)
    support: b3.Vec3 = hull_points[0]
    for i in 1 ..< int(box.base.vertexCount) {
        if b3.Dot(hull_points[i], local_direction) > b3.Dot(support, local_direction) {
            support = hull_points[i]
        }
    }

    linear_slop: f32 = b3.LINEAR_SLOP()
    gap: f32 = linear_slop * (0.2 + 3.4 * randomUnit(&random) * randomUnit(&random))
    pose: b3.Transform = {target - b3.RotateVector(rotation, support), rotation}
    pose.p = (pose.p + (gap) * (approach))

    for _ in 0 ..< 20 {
        transform^ = pose

        distance: f32 = computePairs(reference, mesh, &box.base, pose)
        if reference.pair_count == 0 { return false }

        if distance <= 0 {
            pose.p = (pose.p + (2 * linear_slop) * (approach))
            continue
        }

        if abs(distance - gap) < 0.05 * linear_slop { return true }

        direction: b3.Vec3 = b3.Normalize(reference.closest_hull_point - reference.closest_mesh_point)
        pose.p = (pose.p + (gap - distance) * (direction))
    }

    transform^ = pose
    distance: f32 = computePairs(reference, mesh, &box.base, pose)
    return reference.pair_count > 0 && OracleMinDistance() <= distance && distance <= b3.SPECULATIVE_DISTANCE()
}

// Smallest squared sine between the normal and the face normal of a triangle that contains the mesh point and faces the normal. max(f32) if there
// is no such triangle.
@(private="file")
facingSineSquared :: proc(reference: ^OracleReference, mesh_point: b3.Vec3, normal: b3.Vec3) -> f32 {
    best: f32 = max(f32)
    for i in 0 ..< reference.pair_count {
        pair: ^OraclePair = &reference.pairs[i]
        if b3.Dot(pair.face_normal, normal) <= 0 || !triangleContains(pair, mesh_point) { continue }
        best = min(best, b3.LengthSquared(b3.Cross(pair.face_normal, normal)))
    }
    return best
}

// The mesh point is the closest union point to a point a little way out along the normal
@(private="file")
isProximalNormal :: proc(reference: ^OracleReference, mesh_point: b3.Vec3, normal: b3.Vec3, sin_tolerance: f32) -> bool {
    probe_distance: f32 = 0.01
    probe: b3.Vec3 = (mesh_point + (probe_distance) * (normal))
    best_distance_squared: f32 = max(f32)
    best: b3.Vec3 = mesh_point
    for i in 0 ..< reference.pair_count {
        pair: ^OraclePair = &reference.pairs[i]
        closest: b3.Vec3 = closestPointOnTriangle(probe, pair.vertices[0], pair.vertices[1], pair.vertices[2])
        distance_squared: f32 = b3.DistanceSquared(closest, probe)
        if distance_squared < best_distance_squared {
            best_distance_squared = distance_squared
            best = closest
        }
    }

    offset: f32 = sin_tolerance * probe_distance
    return b3.DistanceSquared(best, mesh_point) < offset * offset
}

// Collides the hull and judges every manifold against the reference
@(private="file")
judgeCollision :: proc(result: ^OracleResult, reference: ^OracleReference, mesh: ^b3.MeshData, hull: ^b3.HullData, transform: b3.Transform, handle_ghosts: bool) {
    result.point_count = 0
    result.ghost_count = 0
    result.missed = false

    manifolds: [ORACLE_MAX_MANIFOLDS]b3.Manifold
    mesh_shape: b3.Mesh = {data = mesh, scale = b3.Vec3_one}
    manifold_count: int = int(b3.CollideMeshAndHull(raw_data(manifolds[:]), ORACLE_MAX_MANIFOLDS, mesh_shape, hull, transform, true, handle_ghosts))
    assert(manifold_count < ORACLE_MAX_MANIFOLDS)

    // Clustering merges manifolds whose normals are within about 5 degrees
    sin_tolerance: f32 = 0.1
    min_separation: f32 = max(f32)
    for i in 0 ..< manifold_count {
        manifold: ^b3.Manifold = &manifolds[i]
        first_point: int = result.point_count
        for j in 0 ..< int(manifold.pointCount) {
            assert(result.point_count < ORACLE_MAX_POINTS)
            if result.point_count == ORACLE_MAX_POINTS { break }

            manifold_point: ^b3.ManifoldPoint = &manifold.points[j]
            point: ^OraclePoint = &result.points[result.point_count]
            point.point = manifold_point.anchorA
            point.mesh_point = manifold_point.anchorA
            point.normal = manifold.normal
            point.separation = manifold_point.separation + b3.MESH_REST_OFFSET()
            point.triangle_index = manifold_point.triangleIndex
            point.verdict = .Ghost
            result.point_count += 1

            min_separation = min(min_separation, point.separation)

            pair: ^OraclePair
            for k in 0 ..< reference.pair_count {
                if reference.pairs[k].triangle_index == point.triangle_index {
                    pair = &reference.pairs[k]
                    break
                }
            }

            // The reference bounds contain the collider bounds, so every collided triangle has a pair
            assert(pair != nil)
            if pair == nil { continue }

            mesh_point: b3.Vec3 = closestPointOnTriangle(point.point, pair.vertices[0], pair.vertices[1], pair.vertices[2])
            point.mesh_point = mesh_point

            // A proximal normal also has to be in front of a face here, or an inverted face normal would pass
            sine_squared: f32 = facingSineSquared(reference, mesh_point, point.normal)
            if sine_squared < sin_tolerance * sin_tolerance {
                point.verdict = .Face
            } else if sine_squared < max(f32) && isProximalNormal(reference, mesh_point, point.normal, sin_tolerance) {
                point.verdict = .Feature
            }
        }

        deepest: f32 = max(f32)
        for j in first_point ..< result.point_count {
            deepest = min(deepest, result.points[j].separation)
        }

        valid: bool = false
        for j in first_point ..< result.point_count {
            point: ^OraclePoint = &result.points[j]
            if point.separation <= deepest + b3.LINEAR_SLOP() && point.verdict != .Ghost {
                valid = true
                break
            }
        }

        for j in first_point ..< result.point_count {
            if !valid { break }
            point: ^OraclePoint = &result.points[j]
            point.verdict = .Shared if point.verdict == .Ghost else point.verdict
        }

        if !valid && result.point_count > first_point {
            result.ghost_count += 1
        }
    }

    // The union closest pair has to be represented. SAT separation is a lower bound on distance.
    linear_slop: f32 = b3.LINEAR_SLOP()
    distance: f32 = reference.distance
    if distance < b3.SPECULATIVE_DISTANCE() - linear_slop && min_separation > distance + linear_slop {
        result.missed = true
    }
}

// Deterministic random box and pose for the scene and index, separated from the mesh by [OracleMinDistance, SPECULATIVE_DISTANCE], collided and
// judged with and without ghost handling. Returns false if no separated pose was found, in which case the reference and results mean nothing.
EvaluateOraclePose :: proc(pose: ^OraclePose, mesh: ^b3.MeshData, scene: OracleScene, index: int) -> bool {
    if !makeOraclePose(&pose.reference, mesh, scene, index, &pose.box, &pose.transform) {
        return false
    }

    assert(pose.reference.distance >= OracleMinDistance())
    computeOwnership(&pose.reference)

    hull: ^b3.HullData = &pose.box.base
    judgeCollision(&pose.raw, &pose.reference, mesh, hull, pose.transform, false)
    judgeCollision(&pose.handled, &pose.reference, mesh, hull, pose.transform, true)
    return true
}

// A miss counts against ghost handling only when the collider represents the closest pair without it
IsOracleCullingMiss :: proc(pose: ^OraclePose) -> bool {
    return pose.handled.missed && !pose.raw.missed
}

// A pose is large, one for every scan
@(private="file")
scan_pose: OraclePose

// Poses [0, pose_count) of the scene
ScanGhostOracle :: proc(mesh: ^b3.MeshData, scene: OracleScene, pose_count: int) -> OracleScan {
    scan: OracleScan
    scan.first_ghost = -1
    scan.first_missed = -1

    for i in 0 ..< pose_count {
        if !EvaluateOraclePose(&scan_pose, mesh, scene, i) { continue }

        scan.valid_count += 1
        scan.raw_ghost_poses += 1 if scan_pose.raw.ghost_count > 0 else 0

        if scan_pose.handled.ghost_count > 0 {
            scan.ghost_poses += 1
            scan.first_ghost = i if scan.first_ghost < 0 else scan.first_ghost
        }

        if IsOracleCullingMiss(&scan_pose) {
            scan.missed_poses += 1
            scan.first_missed = i if scan.first_missed < 0 else scan.first_missed
        }
    }

    return scan
}

// Separated poses have an exact reference, the union of the triangles. Without ghost handling the oracle has to find ghosts in every scene, which
// shows it has teeth. With ghost handling a pose fails as a ghost when a manifold carries a normal the union lacks at its deep points, and as a
// miss when the union closest pair goes unrepresented with ghost handling but not without it. Both are rare rather than absent, so each has a
// budget holding the current count (the counts belong to the first ORACLE_SCAN_POSES poses). The remaining ghost, wave pose 291, is a hull face
// normal admitted by a vertex cone with the deepest point half a linear slop from the vertex.
@(test)
MeshGhostOracleTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    ghost_budget: [OracleScene]int
    ghost_budget[.Wave] = 1
    missed_budget: [OracleScene]int
    for scene in OracleScene {
        mesh: ^b3.MeshData = CreateOracleMesh(scene)
        testing.expect(t, mesh != nil)
        if mesh == nil { continue }
        scan: OracleScan = ScanGhostOracle(mesh, scene, ORACLE_SCAN_POSES)
        b3.DestroyMesh(mesh)

        testing.expectf(t, scan.valid_count > ORACLE_SCAN_POSES / 2, "%s: valid %d", ORACLE_SCENE_NAMES[scene], scan.valid_count)
        testing.expectf(t, scan.raw_ghost_poses > 0, "%s: no unhandled ghost found", ORACLE_SCENE_NAMES[scene])
        testing.expectf(t, scan.ghost_poses <= ghost_budget[scene], "%s: ghosts %d of %d (first pose %d)", ORACLE_SCENE_NAMES[scene], scan.ghost_poses, ghost_budget[scene], scan.first_ghost)
        testing.expectf(t, scan.missed_poses <= missed_budget[scene], "%s: missed %d of %d (first pose %d)", ORACLE_SCENE_NAMES[scene], scan.missed_poses, missed_budget[scene], scan.first_missed)
    }
}

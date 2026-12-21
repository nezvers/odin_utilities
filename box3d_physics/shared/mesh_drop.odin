// Port of box3d/shared/mesh_drop.c and mesh_drop.h
package box3d_shared

import "core:sync"
import "core:math"
import "core:testing"
import b3 "vendor:box3d"

// Mesh Drop scene, shared by the Continuous / Mesh Drop sample and the soak tools. A generation drops a grid of small bodies with random
// velocities on a wave mesh and steps until they sleep. A body that falls out of the world tunneled. The depth tracker measures how far
// each body sinks into the wave, which flags contact trouble far more often than tunnels do. The rough wave has bumps smaller than the
// bodies, so a body touches many triangles with different normals.

MeshDropShape :: enum i32 {
    box,
    capsule,
    cylinder,
    sphere,
}

MESH_DROP_SHAPE_COUNT :: len(MeshDropShape)

// Bodies per axis. A debug build drops a smaller patch at the same spacing so the samples stay responsive (NDEBUG of the C code).
when ODIN_DEBUG {
    MESH_DROP_GRID_COUNT :: 16
} else {
    MESH_DROP_GRID_COUNT :: 32
}

MESH_DROP_BODY_COUNT :: MESH_DROP_GRID_COUNT * MESH_DROP_GRID_COUNT
MESH_DROP_DEPTH_LEVEL_COUNT :: 4

// Most wave mesh cells along x and z, reached by the rough wave
MESH_DROP_MAX_WAVE_COUNT :: 640

// Enough for the cylinder hull
MESH_DROP_MAX_PROBES :: 16

@(private = "file") WAVE_COUNT :: 40
@(private = "file") WAVE_CELL_WIDTH :: 1.0
@(private = "file") WAVE_ROW_FREQUENCY :: 0.1
@(private = "file") WAVE_COLUMN_FREQUENCY :: 0.2
@(private = "file") WAVE_AMPLITUDE :: 0.5

// Bumps about 20 cm across, close to the curvature of the bodies, on cells a few times smaller. The cell width is a power of two so the
// mesh builder steps to the same vertices the depth tracker computes.
@(private = "file") ROUGH_WAVE_COUNT :: 640
@(private = "file") ROUGH_CELL_WIDTH :: 0.03125
@(private = "file") ROUGH_ROW_FREQUENCY :: 4.7
@(private = "file") ROUGH_COLUMN_FREQUENCY :: 5.9
@(private = "file") ROUGH_AMPLITUDE :: 0.015
@(private = "file") DROP_SPACING :: 0.5
@(private = "file") DROP_HEIGHT :: 5.0
@(private = "file") BODY_RADIUS :: 0.05
@(private = "file") CAPSULE_HALF_LENGTH :: 0.2

#assert(ROUGH_WAVE_COUNT <= MESH_DROP_MAX_WAVE_COUNT && WAVE_COUNT <= MESH_DROP_MAX_WAVE_COUNT, "wave count exceeds the depth tracker tables")

MESH_DROP_SHAPE_NAMES := [MESH_DROP_SHAPE_COUNT]string{"box", "capsule", "cylinder", "sphere"}

// Sink depth thresholds in linear slop
MESH_DROP_DEPTH_LEVELS := [MESH_DROP_DEPTH_LEVEL_COUNT]f32{4, 8, 16, 32}

MeshDropSettings :: struct {
    shape: MeshDropShape,
    amplitude: f32,
    // Fine bumps instead of the broad wave. The amplitude should be a few centimeters.
    rough: bool,
    // Let the bodies collide with each other. Off isolates mesh collision.
    collide: bool,
    // Create only this grid index, or -1 for all. Without body collision a body moves the same alone.
    soloIndex: i32,
}

MeshDropDepth :: struct {
    // Wave height factors at the mesh vertices along x and z. A vertex height is their product times the wave amplitude.
    rowHeights: [MESH_DROP_MAX_WAVE_COUNT + 1]f32,
    columnHeights: [MESH_DROP_MAX_WAVE_COUNT + 1]f32,
    waveCount: i32,
    cellWidth: f32,
    waveAmplitude: f32,

    // Collision points in the body frame, rounded by the radius
    probes: [MESH_DROP_MAX_PROBES]b3.Vec3,
    probeCount: i32,
    radius: f32,
    boundingRadius: f32,
    amplitude: f32,

    // Deepest sink of each body so far, positive when inside the wave
    bodyDepths: [MESH_DROP_BODY_COUNT]f32,

    maxDepth: f32,
    maxIndex: i32,
    maxStep: i32,
    stepCount: i32,
}

// Same XorShift32 and mapping as the samples, but with local state so worlds can run on many threads
@(private = "file")
dropRandomFloatRange :: proc(state: ^u32, low: f32, high: f32) -> f32 {
    rng: Rng = {seed = state^}
    value: f32 = RngFloatRange(&rng, low, high)
    state^ = rng.seed
    return value
}

@(private = "file")
dropRandomVec3Uniform :: proc(state: ^u32, low: f32, high: f32) -> b3.Vec3 {
    x: f32 = dropRandomFloatRange(state, low, high)
    y: f32 = dropRandomFloatRange(state, low, high)
    z: f32 = dropRandomFloatRange(state, low, high)
    return {x, y, z}
}

@(private = "file")
hashSeed :: proc(value: u32) -> u32 {
    x: u32 = value
    x ~= x >> 16
    x *= 0x7feb352d
    x ~= x >> 15
    x *= 0x846ca68b
    x ~= x >> 16
    return x if x != 0 else 1
}

@(private = "file")
WaveGrid :: struct {
    count: i32,
    cellWidth: f32,
    rowFrequency: f32,
    columnFrequency: f32,
}

@(private = "file")
getWaveGrid :: proc(rough: bool) -> WaveGrid {
    if rough {
        return {ROUGH_WAVE_COUNT, ROUGH_CELL_WIDTH, ROUGH_ROW_FREQUENCY, ROUGH_COLUMN_FREQUENCY}
    }
    return {WAVE_COUNT, WAVE_CELL_WIDTH, WAVE_ROW_FREQUENCY, WAVE_COLUMN_FREQUENCY}
}

@(private = "file")
makeDropBox :: proc() -> b3.BoxHull {
    // The soft contact solver cannot always resolve a smaller box at 4 sub-steps, and its size gets close to the time of impact tolerances
    return b3.MakeBoxHull(0.02, 0.2, 0.04)
}

GetDefaultMeshDropSettings :: proc() -> MeshDropSettings {
    return {shape = .box, amplitude = WAVE_AMPLITUDE, rough = false, collide = false, soloIndex = -1}
}

GetMeshDropDefaultAmplitude :: proc(rough: bool) -> f32 {
    return ROUGH_AMPLITUDE if rough else WAVE_AMPLITUDE
}

// Hashes the base before adding the generation, so nearby base seeds share no generations
GetMeshDropSeed :: proc(baseSeed: u32, generation: i32) -> u32 {
    return hashSeed(hashSeed(baseSeed) + u32(generation))
}

// Steps a generation may take to fall asleep
GetMeshDropStepLimit :: proc(shape: MeshDropShape) -> i32 {
    return 3000 if shape == .capsule else 1000
}

// A body below this height tunneled
GetMeshDropTunnelHeight :: proc() -> f32 {
    return -2
}

CreateMeshDropMesh :: proc(settings: MeshDropSettings) -> ^b3.MeshData {
    grid: WaveGrid = getWaveGrid(settings.rough)
    return b3.CreateWaveMesh(grid.count, grid.count, grid.cellWidth, settings.amplitude, grid.rowFrequency, grid.columnFrequency)
}

CreateMeshDropCylinder :: proc() -> ^b3.HullData {
    return b3.CreateCylinder(0.4, BODY_RADIUS, 0, 6)
}

// Creates a static body with the wave mesh and four walls
CreateMeshDropGround :: proc(worldId: b3.WorldId, mesh: ^b3.MeshData, settings: MeshDropSettings) -> b3.BodyId {
    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    groundId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    shapeDef.filter.categoryBits = 1
    _ = b3.CreateMeshShape(groundId, shapeDef, mesh, b3.Vec3_one)

    grid: WaveGrid = getWaveGrid(settings.rough)
    extent: f32 = 0.5 * f32(grid.count) * grid.cellWidth
    halfHeight: f32 = 1

    transforms: [4]b3.Transform = {
        {p = {0, halfHeight, -extent}, q = b3.Quat_identity},
        {p = {0, halfHeight, extent}, q = b3.Quat_identity},
        {p = {-extent, halfHeight, 0}, q = b3.Quat_identity},
        {p = {extent, halfHeight, 0}, q = b3.Quat_identity},
    }

    for i in 0 ..< 4 {
        hx: f32 = extent if i < 2 else 0.1
        hz: f32 = 0.1 if i < 2 else extent
        wallBox: b3.BoxHull = b3.MakeTransformedBoxHull(hx, halfHeight, hz, transforms[i])
        _ = b3.CreateHullShape(groundId, shapeDef, &wallBox.base)
    }

    return groundId
}

// Creates the bodies of one generation in grid order. Bodies left out by the solo index are null. The body user data encodes the grid
// index, see GetMeshDropBodyIndex.
CreateMeshDropBodies :: proc(worldId: b3.WorldId, settings: MeshDropSettings, seed: u32, cylinder: ^b3.HullData, bodies: []b3.BodyId) {
    assert(len(bodies) >= MESH_DROP_BODY_COUNT)
    box: b3.BoxHull = makeDropBox()
    capsule: b3.Capsule = {{0, -CAPSULE_HALF_LENGTH, 0}, {0, CAPSULE_HALF_LENGTH, 0}, BODY_RADIUS}
    sphere: b3.Sphere = {b3.Vec3_zero, BODY_RADIUS}

    bodyDef: b3.BodyDef = b3.DefaultBodyDef()
    bodyDef.type = .dynamicBody

    shapeDef: b3.ShapeDef = b3.DefaultShapeDef()
    round: bool = settings.shape == .capsule || settings.shape == .sphere
    shapeDef.baseMaterial.rollingResistance = 0.4 if round else 0.1

    if !settings.collide {
        shapeDef.filter.categoryBits = 2
        shapeDef.filter.maskBits = 1
    }

    state: u32 = seed
    index: i32 = 0
    for i in 0 ..< i32(MESH_DROP_GRID_COUNT) {
        for j in 0 ..< i32(MESH_DROP_GRID_COUNT) {
            // Draw for every body so a solo body gets the same velocity it has in the full drop
            linearVelocity: b3.Vec3 = dropRandomVec3Uniform(&state, -1, 1)
            angularVelocity: b3.Vec3 = dropRandomVec3Uniform(&state, -5, 5)

            if settings.soloIndex >= 0 && settings.soloIndex != index {
                bodies[index] = b3.nullBodyId
                index += 1
                continue
            }

            bodyDef.position = {DROP_SPACING * (f32(i) - 0.5 * MESH_DROP_GRID_COUNT), DROP_HEIGHT, DROP_SPACING * (f32(j) - 0.5 * MESH_DROP_GRID_COUNT)}
            bodyDef.linearVelocity = linearVelocity
            bodyDef.angularVelocity = angularVelocity
            bodyDef.userData = rawptr(uintptr(index + 1))
            bodyId: b3.BodyId = b3.CreateBody(worldId, bodyDef)

            #partial switch settings.shape {
            case .box:
                _ = b3.CreateHullShape(bodyId, shapeDef, &box.base)
            case .capsule:
                _ = b3.CreateCapsuleShape(bodyId, shapeDef, &capsule)
            case .cylinder:
                _ = b3.CreateHullShape(bodyId, shapeDef, cylinder)
            case:
                _ = b3.CreateSphereShape(bodyId, shapeDef, &sphere)
            }

            bodies[index] = bodyId
            index += 1
        }
    }
}

// Grid index from body user data, or -1 if the body is not part of the drop
GetMeshDropBodyIndex :: proc(userData: rawptr) -> i32 {
    value: uintptr = uintptr(userData)
    return i32(value) - 1 if 1 <= value && value <= MESH_DROP_BODY_COUNT else -1
}

// Starts tracking a new generation
ResetMeshDropDepth :: proc(depth: ^MeshDropDepth, settings: MeshDropSettings, cylinder: ^b3.HullData) {
    // Same heights as CreateWaveMesh
    grid: WaveGrid = getWaveGrid(settings.rough)
    omegaZ: f32 = 2 * b3.PI * grid.rowFrequency * grid.cellWidth
    omegaX: f32 = 2 * b3.PI * grid.columnFrequency * grid.cellWidth
    for i in 0 ..= grid.count {
        depth.rowHeights[i] = b3.ComputeCosSin(omegaX * f32(i)).sine
        depth.columnHeights[i] = b3.ComputeCosSin(omegaZ * f32(i)).sine
    }

    depth.waveCount = grid.count
    depth.cellWidth = grid.cellWidth
    depth.waveAmplitude = settings.amplitude
    depth.amplitude = abs(settings.amplitude)
    depth.probeCount = 0
    depth.radius = 0

    switch settings.shape {
    case .box, .cylinder:
        box: b3.BoxHull = makeDropBox()
        hull: ^b3.HullData = &box.base if settings.shape == .box else cylinder
        points: [^]b3.Vec3 = cast([^]b3.Vec3)b3.GetHullPoints(hull).?
        count: i32 = min(hull.vertexCount, MESH_DROP_MAX_PROBES)
        for i in 0 ..< count {
            depth.probes[i] = points[i]
        }
        depth.probeCount = count
    case .capsule:
        depth.probes[0] = {0, -CAPSULE_HALF_LENGTH, 0}
        depth.probes[1] = {0, CAPSULE_HALF_LENGTH, 0}
        depth.probeCount = 2
        depth.radius = BODY_RADIUS
    case .sphere:
        depth.probes[0] = b3.Vec3_zero
        depth.probeCount = 1
        depth.radius = BODY_RADIUS
    }

    maxLength: f32 = 0
    for i in 0 ..< depth.probeCount {
        maxLength = max(maxLength, b3.Length(depth.probes[i]))
    }
    depth.boundingRadius = maxLength + depth.radius

    for i in 0 ..< MESH_DROP_BODY_COUNT {
        depth.bodyDepths[i] = -math.F32_MAX
    }

    depth.maxDepth = -math.F32_MAX
    depth.maxIndex = -1
    depth.maxStep = 0
    depth.stepCount = 0
}

// Signed distance to the plane of the wave triangle under the point. Exact away from the folds, where it reads a little deep on a crest
// and shallow in a valley.
@(private = "file")
getWaveDistance :: proc(depth: ^MeshDropDepth, p: b3.Vec3) -> f32 {
    w: f32 = depth.cellWidth
    origin: f32 = -0.5 * f32(depth.waveCount) * w
    u: f32 = (p.x - origin) / w
    v: f32 = (p.z - origin) / w
    ix: i32 = clamp(i32(math.floor(u)), 0, depth.waveCount - 1)
    iz: i32 = clamp(i32(math.floor(v)), 0, depth.waveCount - 1)

    amplitude: f32 = depth.waveAmplitude
    ha: f32 = amplitude * depth.rowHeights[ix] * depth.columnHeights[iz]
    hb: f32 = amplitude * depth.rowHeights[ix] * depth.columnHeights[iz + 1]
    hc: f32 = amplitude * depth.rowHeights[ix + 1] * depth.columnHeights[iz + 1]
    hd: f32 = amplitude * depth.rowHeights[ix + 1] * depth.columnHeights[iz]

    // The cell diagonal runs from a to c, matching CreateWaveMesh
    a: b3.Vec3 = {origin + f32(ix) * w, ha, origin + f32(iz) * w}
    ac: b3.Vec3 = {w, hc - ha, w}
    side: b3.Vec3 = {0, hb - ha, w} if v - f32(iz) >= u - f32(ix) else {w, hd - ha, 0}
    normal: b3.Vec3 = b3.Normalize(b3.Cross(side, ac))
    if normal.y < 0 {
        normal = -normal
    }

    return b3.Dot(normal, p - a)
}

// Call after each world step
UpdateMeshDropDepth :: proc(worldId: b3.WorldId, depth: ^MeshDropDepth) {
    depth.stepCount += 1

    events: b3.BodyEvents = b3.World_GetBodyEvents(worldId)
    for i in 0 ..< events.moveCount {
        event: ^b3.BodyMoveEvent = &events.moveEvents[i]
        index: i32 = GetMeshDropBodyIndex(event.userData)
        if index < 0 {
            continue
        }

        transform: b3.WorldTransform = event.transform
        if transform.p.y - depth.boundingRadius > depth.amplitude {
            continue
        }

        sink: f32 = -math.F32_MAX
        for j in 0 ..< depth.probeCount {
            p: b3.Vec3 = b3.TransformWorldPoint(transform, depth.probes[j])
            sink = max(sink, depth.radius - getWaveDistance(depth, p))
        }

        if sink > depth.bodyDepths[index] {
            depth.bodyDepths[index] = sink
        }

        if sink > depth.maxDepth {
            depth.maxDepth = sink
            depth.maxIndex = index
            depth.maxStep = depth.stepCount
        }
    }
}

// Number of bodies that sank deeper than each depth level
GetMeshDropDepthCounts :: proc(depth: ^MeshDropDepth, counts: ^[MESH_DROP_DEPTH_LEVEL_COUNT]i32) {
    for level in 0 ..< MESH_DROP_DEPTH_LEVEL_COUNT {
        threshold: f32 = MESH_DROP_DEPTH_LEVELS[level] * b3.LINEAR_SLOP()
        count: i32 = 0
        for i in 0 ..< MESH_DROP_BODY_COUNT {
            count += 1 if depth.bodyDepths[i] > threshold else 0
        }
        counts[level] = count
    }
}

@(test)
MeshDropTest :: proc(t: ^testing.T) {
    sync.guard(&ScenarioTestLock)
    testing.expect_value(t, GetMeshDropBodyIndex(nil), -1)
    testing.expect_value(t, GetMeshDropBodyIndex(rawptr(uintptr(5))), 4)
    testing.expect_value(t, GetMeshDropBodyIndex(rawptr(uintptr(MESH_DROP_BODY_COUNT + 1))), -1)
    testing.expect(t, GetMeshDropSeed(1, 0) != GetMeshDropSeed(1, 1))
    testing.expect(t, GetMeshDropSeed(0, 0) != 0)

    settings: MeshDropSettings = GetDefaultMeshDropSettings()
    depth: ^MeshDropDepth = new(MeshDropDepth)
    defer free(depth)
    ResetMeshDropDepth(depth, settings, nil)
    testing.expect_value(t, depth.probeCount, 8)
    testing.expect_value(t, depth.maxIndex, -1)

    // a point high above the flat part of the wave is far from it, a point under the wave is negative
    above: f32 = getWaveDistance(depth, {0.5, 3, 0.5})
    below: f32 = getWaveDistance(depth, {0.5, -3, 0.5})
    testing.expect(t, above > 1)
    testing.expect(t, below < -1)
}

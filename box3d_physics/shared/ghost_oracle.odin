// Port of box3d/shared/ghost_oracle.c + .h
package box3d_shared

// Test meshes of the ghost scenes (flat, fan, crest, valley, ridge, saddle ridge, rail, wave).
// vendor: the separated pose oracle of ghost_oracle.c (judgeCollision, EvaluateOraclePose, ScanGhostOracle, MeshGhostOracleTest) is removed,
// vendor:box3d has no b3CollideMeshAndHull to judge. See NEEDS_NEWER_BOX3D.md.


import b3 "vendor:box3d"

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


// The rail of the ghost collision scenes (ghost_collisions.h), defined here and used by ghost_collisions.odin too
GHOST_RAIL_HEIGHT :: f32(0.35)
GHOST_RAIL_THICKNESS :: f32(0.08)

// The wave scene is the largest, 169 vertices and 288 triangles
@(private="file") ORACLE_MAX_VERTICES :: 256
@(private="file") ORACLE_MAX_INDICES :: 3 * 512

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
    def.vertexCount = i32(builder.vertex_count)
    def.indices = raw_data(builder.indices[:])
    def.triangleCount = i32(builder.index_count / 3)
    def.weldVertices = true
    def.weldTolerance = 0.001
    def.identifyEdges = true
    return b3.CreateMesh(def, nil, 0)
}


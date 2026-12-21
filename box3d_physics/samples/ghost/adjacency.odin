package box3d_sample_ghost

import "core:math"
import b3 "vendor:box3d"

// Triangle adjacency of the mesh under test and the ghost test of a manifold point (GhostSample::BuildAdjacency, AdmitsPoint ... of the C++ class
// and the same code of ConveyorCircuit). The C++ keeps std::vector of vectors; here a vertex lists its triangles in one flat array (counting sort), the
// neighbor across an edge is found through the triangles of the edge's first vertex, and the ring of a vertex is read from those triangles, so
// nothing is sorted or grown. Only one sample is alive at a time: one set of arrays serves every sample of the package.

// Builder of the input mesh and capacity of everything that depends on its size. The finest conveyor (cell 0.1) is the largest mesh.
MESH_MAX_VERTICES :: 81920
MESH_MAX_TRIANGLES :: 163840

@(private)
adj_mesh: ^b3.MeshData
@(private)
adj_triangle_count: int
@(private)
adj_normals: [MESH_MAX_TRIANGLES]b3.Vec3
@(private)
adj_neighbors: [MESH_MAX_TRIANGLES * 3]i32
@(private)
adj_vertex_start: [MESH_MAX_VERTICES + 1]i32
@(private)
adj_vertex_triangles: [MESH_MAX_TRIANGLES * 3]i32
@(private)
adj_cos_tolerance: f32 = 1
@(private)
adj_sin_tolerance: f32 = 0

GhostClass :: enum {
    Face,
    Edge,
    Vertex,
    Other,
}

// Tolerance of AdmitsPoint. Clustering merges manifolds whose normals agree within its threshold and hands them one normal, so a point may carry a
// normal that far from its own feature.
AdjacencySetTolerance :: proc(degrees: f32) {
    angle: f32 = degrees * b3.DEG_TO_RAD + math.acos(f32(0.996))
    adj_cos_tolerance = math.cos(angle)
    adj_sin_tolerance = math.sin(angle)
}

AdjacencyBuild :: proc(mesh: ^b3.MeshData) {
    adj_mesh = mesh
    triangle_count: int = int(mesh.triangleCount)
    vertex_count: int = int(mesh.vertexCount)
    assert(triangle_count <= MESH_MAX_TRIANGLES && vertex_count <= MESH_MAX_VERTICES, "ghost adjacency capacity")
    adj_triangle_count = triangle_count
    triangles: [^]b3.MeshTriangle = cast([^]b3.MeshTriangle)b3.GetMeshTriangles(mesh).?
    vertices: [^]b3.Vec3 = cast([^]b3.Vec3)b3.GetMeshVertices(mesh).?

    for i in 0 ..= vertex_count {
        adj_vertex_start[i] = 0
    }

    for t in 0 ..< triangle_count {
        v: [3]i32 = {triangles[t].index1, triangles[t].index2, triangles[t].index3}
        adj_normals[t] = b3.Normalize(b3.Cross(vertices[v[1]] - vertices[v[0]], vertices[v[2]] - vertices[v[0]]))
        for e in 0 ..< 3 {
            adj_vertex_start[v[e] + 1] += 1
        }
    }
    for i in 0 ..< vertex_count {
        adj_vertex_start[i + 1] += adj_vertex_start[i]
    }

    // fill with a cursor per vertex, the starts are restored afterwards
    for t in 0 ..< triangle_count {
        v: [3]i32 = {triangles[t].index1, triangles[t].index2, triangles[t].index3}
        for e in 0 ..< 3 {
            slot: i32 = adj_vertex_start[v[e]]
            adj_vertex_triangles[slot] = i32(t)
            adj_vertex_start[v[e]] = slot + 1
        }
    }
    for i := vertex_count; i > 0; i -= 1 {
        adj_vertex_start[i] = adj_vertex_start[i - 1]
    }
    adj_vertex_start[0] = 0

    // A non-manifold edge leaves every side without a neighbor
    for t in 0 ..< triangle_count {
        v: [3]i32 = {triangles[t].index1, triangles[t].index2, triangles[t].index3}
        for e in 0 ..< 3 {
            a: i32 = v[e]
            b: i32 = v[e + 1 if e < 2 else 0]
            matches: int = 0
            neighbor: i32 = b3.NULL_INDEX
            for slot in adj_vertex_start[a] ..< adj_vertex_start[a + 1] {
                u: i32 = adj_vertex_triangles[slot]
                if int(u) == t {
                    continue
                }
                if triangles[u].index1 == b || triangles[u].index2 == b || triangles[u].index3 == b {
                    matches += 1
                    neighbor = u
                }
            }
            adj_neighbors[3 * t + e] = neighbor if matches == 1 else b3.NULL_INDEX
        }
    }
}

adjacencyMatchesFace :: proc(normal: b3.Vec3, triangle_index: int) -> bool {
    return b3.Dot(normal, adj_normals[triangle_index]) >= adj_cos_tolerance
}

// Direction in the face plane pointing away from the edge into the face
getInwardDirection :: proc(edge_start: b3.Vec3, axis: b3.Vec3, opposite: b3.Vec3) -> b3.Vec3 {
    d: b3.Vec3 = opposite - edge_start
    return b3.Normalize(d - b3.Dot(d, axis) * axis)
}

// The normal cone of a convex edge is the arc between its two face normals. Neither face may rise above the edge along the normal, so a concave edge
// only admits its face normals.
adjacencyAdmitsEdge :: proc(normal: b3.Vec3, triangle_index: int, edge_index: int) -> bool {
    neighbor: i32 = adj_neighbors[3 * triangle_index + edge_index]
    if adjacencyMatchesFace(normal, triangle_index) || (neighbor != b3.NULL_INDEX && adjacencyMatchesFace(normal, int(neighbor))) {
        return true
    }

    triangles: [^]b3.MeshTriangle = cast([^]b3.MeshTriangle)b3.GetMeshTriangles(adj_mesh).?
    vertices: [^]b3.Vec3 = cast([^]b3.Vec3)b3.GetMeshVertices(adj_mesh).?
    v: [3]i32 = {triangles[triangle_index].index1, triangles[triangle_index].index2, triangles[triangle_index].index3}
    ia: i32 = v[edge_index]
    ib: i32 = v[edge_index + 1 if edge_index < 2 else 0]
    ic: i32 = v[edge_index - 1 if edge_index > 0 else 2]

    a: b3.Vec3 = vertices[ia]
    axis: b3.Vec3 = b3.Normalize(vertices[ib] - a)
    if abs(b3.Dot(normal, axis)) > adj_sin_tolerance {
        return false
    }

    if b3.Dot(normal, getInwardDirection(a, axis, vertices[ic])) > adj_sin_tolerance {
        return false
    }

    if neighbor != b3.NULL_INDEX {
        w: [3]i32 = {triangles[neighbor].index1, triangles[neighbor].index2, triangles[neighbor].index3}
        for k in 0 ..< 3 {
            if w[k] != ia && w[k] != ib && b3.Dot(normal, getInwardDirection(a, axis, vertices[w[k]])) > adj_sin_tolerance {
                return false
            }
        }
    }

    return true
}

// A vertex normal is valid when the vertex is a local support point in that direction
adjacencyAdmitsVertex :: proc(normal: b3.Vec3, vertex_index: i32) -> bool {
    first: i32 = adj_vertex_start[vertex_index]
    last: i32 = adj_vertex_start[vertex_index + 1]
    for slot in first ..< last {
        if adjacencyMatchesFace(normal, int(adj_vertex_triangles[slot])) {
            return true
        }
    }

    triangles: [^]b3.MeshTriangle = cast([^]b3.MeshTriangle)b3.GetMeshTriangles(adj_mesh).?
    vertices: [^]b3.Vec3 = cast([^]b3.Vec3)b3.GetMeshVertices(adj_mesh).?
    vertex: b3.Vec3 = vertices[vertex_index]
    // the ring of the vertex is the other corners of its triangles, a corner listed twice is tested twice with the same result
    for slot in first ..< last {
        t: i32 = adj_vertex_triangles[slot]
        corners: [3]i32 = {triangles[t].index1, triangles[t].index2, triangles[t].index3}
        for other in corners {
            if other != vertex_index && b3.Dot(normal, b3.Normalize(vertices[other] - vertex)) > adj_sin_tolerance {
                return false
            }
        }
    }

    return true
}

AdjacencyAdmitsPoint :: proc(normal: b3.Vec3, point: ^b3.ManifoldPoint) -> bool {
    triangles: [^]b3.MeshTriangle = cast([^]b3.MeshTriangle)b3.GetMeshTriangles(adj_mesh).?
    triangle: b3.MeshTriangle = triangles[point.triangleIndex]
    v: [3]i32 = {triangle.index1, triangle.index2, triangle.index3}
    triangle_index: int = int(point.triangleIndex)
    // vendor: ManifoldPoint has no triangleFeature, so every point is treated as unresolved and the oracle admits it when any feature of the
    // triangle owns the normal (the fallback branch below): a weaker oracle than the C++, it reports fewer ghosts.
    feature: b3.TriangleFeature = .featureNone

    #partial switch feature {
    case .featureTriangleFace:
        return adjacencyMatchesFace(normal, triangle_index)

    case .featureEdge1, .featureEdge2, .featureEdge3:
        return adjacencyAdmitsEdge(normal, triangle_index, int(feature) - int(b3.TriangleFeature.featureEdge1))

    case .featureVertex1, .featureVertex2, .featureVertex3:
        return adjacencyAdmitsVertex(normal, v[int(feature) - int(b3.TriangleFeature.featureVertex1)])
    }

    // No feature was resolved, so any feature of the triangle may own the normal
    if adjacencyMatchesFace(normal, triangle_index) {
        return true
    }

    for k in 0 ..< 3 {
        if adjacencyAdmitsEdge(normal, triangle_index, k) || adjacencyAdmitsVertex(normal, v[k]) {
            return true
        }
    }

    return false
}

AdjacencyClassify :: proc(point: ^b3.ManifoldPoint) -> GhostClass {
    // vendor: no per point triangle feature, see AdjacencyAdmitsPoint
    #partial switch b3.TriangleFeature.featureNone {
    case .featureTriangleFace:
        return .Face
    case .featureEdge1, .featureEdge2, .featureEdge3:
        return .Edge
    case .featureVertex1, .featureVertex2, .featureVertex3:
        return .Vertex
    }
    return .Other
}

// Scratch builder of the input mesh, copied by CreateMesh so every sample reuses it
@(private)
mb_vertices: [MESH_MAX_VERTICES]b3.Vec3
@(private)
mb_vertex_count: int
@(private)
mb_indices: [MESH_MAX_TRIANGLES * 3]i32
@(private)
mb_index_count: int
@(private)
mb_materials: [MESH_MAX_TRIANGLES]u8

@(private)
mb_reset :: proc() {
    mb_vertex_count = 0
    mb_index_count = 0
}

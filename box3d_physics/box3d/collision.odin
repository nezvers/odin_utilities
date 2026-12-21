package box3d

// Bindings of include/box3d/collision.h.

// Query callback.
MeshQueryFcn :: #type proc "c" (a, b, c: Vec3, triangleIndex: i32, ctx: rawptr) -> bool

// This is used for computing 2D hulls in service of contact manifold simplification.
// Placed here for testing. Internal.
Point2D :: struct {
	// 2D point
	p: Vec2,

	// separation of the associated contact point
	separation: f32,

	// original index of the associated contact point
	originalIndex: i32,
}

// Options for how a 2D hull is built.
Hull2DFlag :: enum i32 {
	// Keep collinear points.
	KeepCollinear = 0,

	// Only merge identical points.
	ExactMerge    = 1,

	// Order the output points by the input order.
	IndexOrder    = 2,
}

Hull2DFlags :: distinct bit_set[Hull2DFlag; i32]

@(private="file")
offset_pointer :: #force_inline proc "contextless" (base: rawptr, offset: i32) -> rawptr {
	return rawptr(uintptr(int(uintptr(base)) + int(offset)))
}

// Get proxy user data
@(require_results)
DynamicTree_GetUserData :: #force_inline proc "contextless" (tree: ^DynamicTree, proxyId: i32) -> u64 {
	return ([^]TreeProxy)(tree.proxies)[proxyId].userData
}

// Get the AABB of a proxy
@(require_results)
DynamicTree_GetAABB :: #force_inline proc "contextless" (tree: ^DynamicTree, proxyId: i32) -> AABB {
	return ([^]TreeNode)(tree.nodes)[([^]TreeProxy)(tree.proxies)[proxyId].node].aabb
}

// Get read only hull vertices.
@(require_results)
GetHullVertices :: #force_inline proc "contextless" (hull: ^HullData) -> [^]HullVertex {
	if hull.vertexOffset == 0 {
		return nil
	}
	return ([^]HullVertex)(offset_pointer(hull, hull.vertexOffset))
}

// Get read only hull points.
@(require_results)
GetHullPoints :: #force_inline proc "contextless" (hull: ^HullData) -> [^]Vec3 {
	if hull.pointOffset == 0 {
		return nil
	}
	return ([^]Vec3)(offset_pointer(hull, hull.pointOffset))
}

// Get read only hull half edges.
@(require_results)
GetHullEdges :: #force_inline proc "contextless" (hull: ^HullData) -> [^]HullHalfEdge {
	if hull.edgeOffset == 0 {
		return nil
	}
	return ([^]HullHalfEdge)(offset_pointer(hull, hull.edgeOffset))
}

// Get read only hull planes.
@(require_results)
GetHullPlanes :: #force_inline proc "contextless" (hull: ^HullData) -> [^]Plane {
	if hull.planeOffset == 0 {
		return nil
	}
	return ([^]Plane)(offset_pointer(hull, hull.planeOffset))
}

// Get read only hull faces.
@(require_results)
GetHullFaces :: #force_inline proc "contextless" (hull: ^HullData) -> [^]HullFace {
	if hull.faceOffset == 0 {
		return nil
	}
	return ([^]HullFace)(offset_pointer(hull, hull.faceOffset))
}

// Get read only SOA vertices. This is an array of vertices with all x values,
// y values, and z values as separate arrays. The array lengths are padded to
// a multiple of 8. The padded values are repeats of the first value.
@(require_results)
GetHullSoaVertices :: #force_inline proc "contextless" (hull: ^HullData) -> [^]f32 {
	if hull.soaVertexOffset == 0 {
		return nil
	}
	return ([^]f32)(offset_pointer(hull, hull.soaVertexOffset))
}

// Get read only SOA unit normal vectors. This is an array of normals with all x values,
// y values, and z values as separate arrays. The array lengths are padded to
// a multiple of 8. The padded values are 0.
@(require_results)
GetHullSoaNormals :: #force_inline proc "contextless" (hull: ^HullData) -> [^]f32 {
	if hull.soaNormalOffset == 0 {
		return nil
	}
	return ([^]f32)(offset_pointer(hull, hull.soaNormalOffset))
}

// Get the dot products of the two adjacent face normals for each full edge.
@(require_results)
GetHullEdgeCosines :: #force_inline proc "contextless" (hull: ^HullData) -> [^]f32 {
	if hull.edgeCosineOffset == 0 {
		return nil
	}
	return ([^]f32)(offset_pointer(hull, hull.edgeCosineOffset))
}

// Get read only mesh BVH nodes.
@(require_results)
GetMeshNodes :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]MeshNode {
	if mesh.nodeOffset == 0 {
		return nil
	}
	return ([^]MeshNode)(offset_pointer(mesh, mesh.nodeOffset))
}

// Get read only mesh vertices.
@(require_results)
GetMeshVertices :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]Vec3 {
	if mesh.vertexOffset == 0 {
		return nil
	}
	return ([^]Vec3)(offset_pointer(mesh, mesh.vertexOffset))
}

// Get read only mesh triangles.
@(require_results)
GetMeshTriangles :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]MeshTriangle {
	if mesh.triangleOffset == 0 {
		return nil
	}
	return ([^]MeshTriangle)(offset_pointer(mesh, i32(mesh.triangleOffset)))
}

// Get read only mesh materials. The count is equal to the triangle count.
@(require_results)
GetMeshMaterialIndices :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]u8 {
	if mesh.materialOffset == 0 {
		return nil
	}
	return ([^]u8)(offset_pointer(mesh, mesh.materialOffset))
}

// Get read only mesh flags. The count is equal to the triangle count.
@(require_results)
GetMeshFlags :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]u8 {
	if mesh.flagsOffset == 0 {
		return nil
	}
	return ([^]u8)(offset_pointer(mesh, mesh.flagsOffset))
}

// Get read only quantized angles between neighboring triangle normals.
@(require_results)
GetMeshEdgeAngles :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]i8 {
	if mesh.edgeAngleOffset == 0 {
		return nil
	}
	return ([^]i8)(offset_pointer(mesh, mesh.edgeAngleOffset))
}

// Get read only vertex flags.
@(require_results)
GetMeshVertexFlags :: #force_inline proc "contextless" (mesh: ^MeshData) -> [^]u8 {
	if mesh.vertexFlagOffset == 0 {
		return nil
	}
	return ([^]u8)(offset_pointer(mesh, mesh.vertexFlagOffset))
}

// Get read only compressed heights. One uint16_t per grid point.
@(require_results)
GetHeightFieldCompressedHeights :: #force_inline proc "contextless" (hf: ^HeightFieldData) -> [^]u16 {
	if hf.heightsOffset == 0 {
		return nil
	}
	return ([^]u16)(offset_pointer(hf, hf.heightsOffset))
}

// Get read only material indices. One uint8_t per cell.
@(require_results)
GetHeightFieldMaterialIndices :: #force_inline proc "contextless" (hf: ^HeightFieldData) -> [^]u8 {
	if hf.materialOffset == 0 {
		return nil
	}
	return ([^]u8)(offset_pointer(hf, hf.materialOffset))
}

// Get read only triangle flags. One uint8_t per triangle.
@(require_results)
GetHeightFieldFlags :: #force_inline proc "contextless" (hf: ^HeightFieldData) -> [^]u8 {
	if hf.flagsOffset == 0 {
		return nil
	}
	return ([^]u8)(offset_pointer(hf, hf.flagsOffset))
}

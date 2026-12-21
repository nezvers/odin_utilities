package box3d

// Foreign imports are file scoped in Odin: the same block as in box3d.odin.
when ODIN_OS == .Windows {
	foreign import lib {
		"lib/box3d_windows_amd64.lib",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import lib {
		"lib/box3d_linux_amd64.a",
		"system:m",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .arm64 {
	foreign import lib {
		"lib/box3d_linux_arm64.a",
		"system:m",
	}
} else when ODIN_OS == .Darwin && ODIN_ARCH == .arm64 {
	foreign import lib {
		"lib/box3d_darwin_arm64.a",
	}
} else when ODIN_OS == .Darwin && ODIN_ARCH == .amd64 {
	foreign import lib {
		"lib/box3d_darwin_amd64.a",
	}
} else {
	foreign import lib "system:box3d"
}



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

@(default_calling_convention="c", link_prefix="b3", require_results)
foreign lib {
	// ---- tree ----

	// Constructing the tree initializes the node pool.
	DynamicTree_Create :: proc(proxyCapacity: i32) -> DynamicTree ---

	// Destroy the tree, freeing the node pool.
	DynamicTree_Destroy :: proc(tree: ^DynamicTree) ---

	// Create a proxy. Provide an AABB and a userData value.
	DynamicTree_CreateProxy :: proc(tree: ^DynamicTree, aabb: AABB, categoryBits: u64, userData: u64) -> i32 ---

	// Destroy a proxy. This asserts if the id is invalid.
	DynamicTree_DestroyProxy :: proc(tree: ^DynamicTree, proxyId: i32) ---

	// Move a proxy to a new AABB by removing and reinserting into the tree.
	DynamicTree_MoveProxy :: proc(tree: ^DynamicTree, proxyId: i32, aabb: AABB) ---

	// Enlarge a proxy and enlarge ancestors as necessary.
	DynamicTree_EnlargeProxy :: proc(tree: ^DynamicTree, proxyId: i32, aabb: AABB) ---

	// Modify the category bits on a proxy. This is an expensive operation.
	DynamicTree_SetCategoryBits :: proc(tree: ^DynamicTree, proxyId: i32, categoryBits: u64) ---

	// Get the category bits on a proxy.
	DynamicTree_GetCategoryBits :: proc(tree: ^DynamicTree, proxyId: i32) -> u64 ---

	// Query an AABB for overlapping proxies. The callback function is called for each proxy that overlaps the supplied
	// AABB.
	// @return performance data
	DynamicTree_Query :: proc(tree: ^DynamicTree, aabb: AABB, maskBits: u64, requireAllBits: bool, callback: TreeQueryCallbackFcn, ctx: rawptr) -> TreeStats ---

	// Query an AABB for the closest object. The callback function is called for each proxy that might be closest to the
	// supplied point.
	// @param tree the dynamic tree to query
	// @param point the query point
	// @param maskBits proxies are skipped if the bit-wise AND with the proxy category bits is zero
	// @param requireAllBits proxies are skipped if the bit-wise AND with the proxy category bits does not equal the
	// maskBits
	// @param callback a user provided instance of b3TreeQueryClosestCallbackFcn
	// @param context a user context object that is provided to the callback
	// @param minDistanceSqr the initial and final minimum squared distance. Provide a small initial to restrict the search
	// and improve performance. If the value is large this query has performance that scales linearly with the number of
	// proxies and would be slower than a brute force search.
	// @return performance data
	DynamicTree_QueryClosest :: proc(tree: ^DynamicTree, point: Vec3, maskBits: u64, requireAllBits: bool, callback: TreeQueryClosestCallbackFcn, ctx: rawptr, minDistanceSqr: ^f32) -> TreeStats ---

	// Ray cast against the proxies in the tree. This relies on the callback
	// to perform an exact ray cast in the case where the proxy contains a shape.
	// The callback also performs any collision filtering. This has performance
	// roughly equal to k * log(n), where k is the number of collisions and n is the
	// number of proxies in the tree.
	// Bit-wise filtering using mask bits can greatly improve performance in some scenarios.
	// However, this filtering may be approximate, so the user should still apply filtering to results.
	// @param tree the dynamic tree to ray cast
	// @param input the ray cast input data. The ray extends from p1 to p1 + maxFraction * (p2 - p1)
	// @param maskBits bit mask test: `bool accept = (maskBits & proxy->categoryBits) != 0;`
	// @param requireAllBits modifies bit mask test: `bool accept = (maskBits & proxy->categoryBits) == maskBits;`
	// @param callback a callback function that is called for each proxy that is hit by the ray
	// @param context user context that is passed to the callback
	// @return performance data
	DynamicTree_RayCast :: proc(tree: ^DynamicTree, #by_ptr input: RayCastInput, maskBits: u64, requireAllBits: bool, callback: TreeRayCastCallbackFcn, ctx: rawptr) -> TreeStats ---

	// Sweep an AABB through the tree. The box is in the tree's world float frame and the callback
	// re-differences each shape at full precision against the query origin. Used by the large world
	// spatial queries so the tree traversal stays float while the narrow phase stays precise.
	DynamicTree_BoxCast :: proc(tree: ^DynamicTree, #by_ptr input: BoxCastInput, maskBits: u64, requireAllBits: bool, callback: TreeBoxCastCallbackFcn, ctx: rawptr) -> TreeStats ---

	// Get the height of the binary tree.
	DynamicTree_GetHeight :: proc(#by_ptr tree: DynamicTree) -> i32 ---

	// Get the ratio of the sum of the node areas to the root area.
	DynamicTree_GetAreaRatio :: proc(#by_ptr tree: DynamicTree) -> f32 ---

	// Get the bounding box that contains the entire tree
	DynamicTree_GetRootBounds :: proc(#by_ptr tree: DynamicTree) -> AABB ---

	// Get the number of proxies created
	DynamicTree_GetProxyCount :: proc(#by_ptr tree: DynamicTree) -> i32 ---

	// Rebuild the tree while retaining subtrees that haven't changed. Returns the number of boxes sorted.
	DynamicTree_Rebuild :: proc(tree: ^DynamicTree, fullBuild: bool) -> i32 ---

	// Get the number of bytes used by this tree
	DynamicTree_GetByteCount :: proc(#by_ptr tree: DynamicTree) -> i32 ---

	// Validate this tree. For testing.
	DynamicTree_Validate :: proc(#by_ptr tree: DynamicTree) ---

	// Validate this tree has no moved nodes. For testing.
	DynamicTree_ValidateNoMoved :: proc(#by_ptr tree: DynamicTree) ---

	// Save this tree to a file for debugging
	DynamicTree_Save :: proc(#by_ptr tree: DynamicTree, fileName: cstring) ---

	// Load a file for debugging
	DynamicTree_Load :: proc(fileName: cstring, scale: f32) -> DynamicTree ---

	// ---- hull ----

	// Create a tessellated cylinder as a hull.
	CreateCylinder :: proc(height: f32, radius: f32, yOffset: f32, sides: i32) -> ^HullData ---

	// Create a tessellated cone as a hull.
	CreateCone :: proc(height: f32, radius1: f32, radius2: f32, slices: i32) -> ^HullData ---

	// Create a rock shaped hull.
	CreateRock :: proc(radius: f32) -> ^HullData ---

	// Hull of 32 pseudo random points on a sphere. From the convex pile hull in PEEL.
	CreateComplexHull :: proc(radius: f32) -> ^HullData ---

	// Create a generic convex hull from a point cloud. Fails on degenerate input such as fewer than four
	// points, coplanar points, or a hull thinner than the larger of B3_LINEAR_SLOP and 0.1% of its largest
	// extent. Also fails if B3_MAX_HULL_VERTICES, B3_MAX_HULL_FACES, or B3_MAX_HULL_EDGES is exceeded.
	// @param points the point cloud
	// @param pointCount the number of points
	// @param maxVertexCount the vertex limit of the result, clamped to [4, B3_MAX_HULL_VERTICES]
	// @return the hull or NULL on failure. Free it with b3DestroyHull.
	CreateHull :: proc(points: [^]Vec3, pointCount: i32, maxVertexCount: i32) -> ^HullData ---

	// Deep clone a hull.
	CloneHull :: proc(hull: ^HullData) -> ^HullData ---

	// Clone and transform a hull. Supports non-uniform and mirroring scale.
	CloneAndTransformHull :: proc(original: ^HullData, transform: Transform, scale: Vec3) -> ^HullData ---

	// Destroy a hull. NULL is ignored.
	DestroyHull :: proc(hull: ^HullData) ---

	// Make a cube as a hull. Do not call b3DestroyHull on this.
	MakeCubeHull :: proc(halfWidth: f32) -> BoxHull ---

	// Make a box as a hull. Do not call b3DestroyHull on this.
	MakeBoxHull :: proc(hx, hy, hz: f32) -> BoxHull ---

	// Make an offset box as a hull. Do not call b3DestroyHull on this.
	MakeOffsetBoxHull :: proc(hx, hy, hz: f32, offset: Vec3) -> BoxHull ---

	// Make a transformed box as a hull. Do not call b3DestroyHull on this.
	// @param hx, hy, hz positive half widths
	// @param transform local transform of box
	MakeTransformedBoxHull :: proc(hx, hy, hz: f32, transform: Transform) -> BoxHull ---

	// This makes a transformed box hull with post scaling. This is useful for boxes that are scaled in
	// a level editor. Such scaling can have reflection and shear. In the case of shear the result
	// may be approximate. If you need to support shear consider using b3CreateHull.
	// Do not call b3DestroyHull on this.
	// @param halfWidths positive half widths
	// @param transform local transform of box
	// @param postScale scale applied after the transform, may be negative
	MakeScaledBoxHull :: proc(halfWidths: Vec3, transform: Transform, postScale: Vec3) -> BoxHull ---

	// This takes a box with a transform and post scale and converts it into a box with the post scale
	// resolved with new half-widths and transform. This accepts non-uniform and negative scale.
	// This is approximate if there is shear.
	// @param halfWidths [in/out] the box half widths
	// @param transform [in/out] the box transform with rotation and translation
	// @param postScale the post scale being applied to the box after the transform
	// @param minHalfWidth the minimum half width after scale is applied
	ScaleBox :: proc(halfWidths: ^Vec3, transform: ^Transform, postScale: Vec3, minHalfWidth: f32) ---

	// ---- mesh ----

	// Create a grid mesh along the x and z axes.
	// @param xCount the number of rows in the x direction
	// @param zCount the number of rows in the z direction
	// @param cellWidth the width of each cell
	// @param materialCount the number of materials to generate
	// @param identifyEdges compute adjacency information
	CreateGridMesh :: proc(xCount, zCount: i32, cellWidth: f32, materialCount: i32, identifyEdges: bool) -> ^MeshData ---

	// Create a wave mesh along the x and z axes.
	CreateWaveMesh :: proc(xCount, zCount: i32, cellWidth: f32, amplitude: f32, rowFrequency: f32, columnFrequency: f32) -> ^MeshData ---

	// Create a torus mesh.
	CreateTorusMesh :: proc(radialResolution, tubularResolution: i32, radius: f32, thickness: f32) -> ^MeshData ---

	// Create a box mesh.
	CreateBoxMesh :: proc(center: Vec3, extent: Vec3, identifyEdges: bool) -> ^MeshData ---

	// Create a hollow box mesh.
	CreateHollowBoxMesh :: proc(center: Vec3, extent: Vec3) -> ^MeshData ---

	// Create a platform mesh. A truncated pyramid.
	CreatePlatformMesh :: proc(center: Vec3, height: f32, topWidth: f32, bottomWidth: f32) -> ^MeshData ---

	// Create a generic mesh.
	CreateMesh :: proc(#by_ptr def: MeshDef, degenerateTriangleIndices: [^]i32, degenerateCapacity: i32) -> ^MeshData ---

	// Destroy a mesh.
	DestroyMesh :: proc(mesh: ^MeshData) ---

	// Get the height of the mesh BVH.
	GetHeight :: proc(mesh: ^MeshData) -> i32 ---

	// ---- height field ----

	// Create a generic height field.
	CreateHeightField :: proc(#by_ptr data: HeightFieldDef) -> ^HeightFieldData ---

	// Create a grid as a height field.
	CreateGrid :: proc(rowCount, columnCount: i32, scale: Vec3, makeHoles: bool) -> ^HeightFieldData ---

	// Create a wave grid as a height field.
	CreateWave :: proc(rowCount, columnCount: i32, scale: Vec3, rowFrequency: f32, columnFrequency: f32, makeHoles: bool) -> ^HeightFieldData ---

	// Destroy a height field.
	DestroyHeightField :: proc(heightField: ^HeightFieldData) ---

	// Save input height data to a file
	DumpHeightData :: proc(#by_ptr data: HeightFieldDef, fileName: cstring) ---

	// Create a height field by loading a previously saved height data
	LoadHeightField :: proc(fileName: cstring) -> ^HeightFieldData ---

	// ---- compound ----

	// Get a child shape of a compound.
	GetCompoundChild :: proc(compound: ^CompoundData, childIndex: i32) -> ChildShape ---

	// Query a compound shape for children that overlap an AABB.
	QueryCompound :: proc(compound: ^CompoundData, aabb: AABB, fcn: CompoundQueryFcn, ctx: rawptr) ---

	// Access a child capsule by index.
	GetCompoundCapsule :: proc(compound: ^CompoundData, index: i32) -> CompoundCapsule ---

	// Access a child hull by index.
	GetCompoundHull :: proc(compound: ^CompoundData, index: i32) -> CompoundHull ---

	// Access a child mesh by index.
	GetCompoundMesh :: proc(compound: ^CompoundData, index: i32) -> CompoundMesh ---

	// Access a child sphere by index.
	GetCompoundSphere :: proc(compound: ^CompoundData, index: i32) -> CompoundSphere ---

	// Access the compound material array.
	GetCompoundMaterials :: proc(compound: ^CompoundData) -> [^]SurfaceMaterial ---

	// Create a compound shape. All input data in the definition is cloned into the resulting compound.
	CreateCompound :: proc(#by_ptr def: CompoundDef) -> ^CompoundData ---

	// Destroy a compound shape.
	DestroyCompound :: proc(compound: ^CompoundData) ---

	// Cast serialized bytes into a compound and validate. Returns null if invalid.
	ValidateCompound :: proc(bytes: [^]u8, byteCount: i32) -> ^CompoundData ---

	// ---- geometry ----

	// Compute mass properties of a sphere
	ComputeSphereMass :: proc(#by_ptr shape: Sphere, density: f32) -> MassData ---

	// Compute mass properties of a capsule
	ComputeCapsuleMass :: proc(#by_ptr shape: Capsule, density: f32) -> MassData ---

	// Compute mass properties of a hull
	ComputeHullMass :: proc(shape: ^HullData, density: f32) -> MassData ---

	// Compute the bounding box of a transformed sphere
	ComputeSphereAABB :: proc(#by_ptr shape: Sphere, transform: Transform) -> AABB ---

	// Compute the bounding box of a transformed capsule
	ComputeCapsuleAABB :: proc(#by_ptr shape: Capsule, transform: Transform) -> AABB ---

	// Compute the bounding box of a transformed hull
	ComputeHullAABB :: proc(shape: ^HullData, transform: Transform) -> AABB ---

	// Compute the bounding box of a transformed mesh. Scale may be non-uniform and have negative components.
	ComputeMeshAABB :: proc(shape: ^MeshData, transform: Transform, scale: Vec3) -> AABB ---

	// Compute the bounding box of a transformed height-field
	ComputeHeightFieldAABB :: proc(shape: ^HeightFieldData, transform: Transform) -> AABB ---

	// Compute the bounding box of a compound
	ComputeCompoundAABB :: proc(shape: ^CompoundData, transform: Transform) -> AABB ---

	// ---- query ----

	// Use this to ensure your ray cast input is valid and avoid internal assertions.
	IsValidRay :: proc(#by_ptr input: RayCastInput) -> bool ---

	// Overlap shape versus capsule
	OverlapCapsule :: proc(#by_ptr shape: Capsule, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Overlap shape versus compound
	OverlapCompound :: proc(shape: ^CompoundData, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Overlap shape versus height field
	OverlapHeightField :: proc(shape: ^HeightFieldData, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Overlap shape versus hull
	OverlapHull :: proc(shape: ^HullData, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Overlap shape versus mesh
	OverlapMesh :: proc(#by_ptr shape: Mesh, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Overlap shape versus sphere
	OverlapSphere :: proc(#by_ptr shape: Sphere, shapeTransform: Transform, #by_ptr proxy: ShapeProxy) -> bool ---

	// Ray cast versus sphere in local space. A zero length ray is a point query. Initial overlap
	// reports a hit at the ray origin with zero fraction and zero normal.
	RayCastSphere :: proc(#by_ptr shape: Sphere, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus a hollow sphere shell in local space. Unlike the solid sphere a ray starting
	// inside is not an overlap: it passes through and hits the far wall.
	RayCastHollowSphere :: proc(#by_ptr shape: Sphere, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus capsule in local space. A zero length ray is a point query. Initial overlap
	// reports a hit at the ray origin with zero fraction and zero normal.
	RayCastCapsule :: proc(#by_ptr shape: Capsule, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus compound in local space. A zero length ray is a point query. Initial overlap
	// with a child reports a hit at the ray origin with zero fraction and zero normal.
	RayCastCompound :: proc(shape: ^CompoundData, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus hull shape in local space. A zero length ray is a point query. Initial overlap
	// reports a hit at the ray origin with zero fraction and zero normal.
	RayCastHull :: proc(shape: ^HullData, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus mesh in local space. A thin surface with no interior, so there is no overlap case.
	RayCastMesh :: proc(#by_ptr shape: Mesh, #by_ptr input: RayCastInput) -> CastOutput ---

	// Ray cast versus height field in local space. A thin surface with no interior, so there is no overlap case.
	RayCastHeightField :: proc(shape: ^HeightFieldData, #by_ptr input: RayCastInput) -> CastOutput ---

	// Shape cast versus a sphere. Initial overlap is treated as a miss.
	ShapeCastSphere :: proc(#by_ptr shape: Sphere, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Shape cast versus a capsule. Initial overlap is treated as a miss.
	ShapeCastCapsule :: proc(#by_ptr shape: Capsule, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Shape cast versus compound. Initial overlap is treated as a miss.
	ShapeCastCompound :: proc(shape: ^CompoundData, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Shape cast versus a hull. Initial overlap is treated as a miss.
	ShapeCastHull :: proc(shape: ^HullData, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Shape cast versus a mesh. Initial overlap is treated as a miss.
	ShapeCastMesh :: proc(#by_ptr shape: Mesh, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Shape cast versus a height field. Initial overlap is treated as a miss.
	ShapeCastHeightField :: proc(shape: ^HeightFieldData, #by_ptr input: ShapeCastInput) -> CastOutput ---

	// Query a mesh for triangles overlapping a bounding box in local space. May have false positives. Useful for debug
	// draw.
	// @param mesh the mesh to query, includes scale
	// @param bounds the bounding box in local space
	// @param fcn a user function to collect triangles
	// @param context the context sent to the user function.
	QueryMesh :: proc(#by_ptr mesh: Mesh, bounds: AABB, fcn: MeshQueryFcn, ctx: rawptr) ---

	// Query a height field for triangles overlapping a bounding box in local space. May have false positives. Useful for
	// debug draw.
	// @param heightField the height field to query
	// @param bounds the bounding box in local space
	// @param fcn a user function to collect triangles
	// @param context the context sent to the user function.
	QueryHeightField :: proc(heightField: ^HeightFieldData, bounds: AABB, fcn: MeshQueryFcn, ctx: rawptr) ---

	// Compute the closest points between two shapes represented as point clouds.
	// b3SimplexCache cache is input/output. On the first call set b3SimplexCache.count to zero.
	// The query runs in frame A, so the witness points and normal are returned in frame A.
	// The underlying GJK algorithm may be debugged by passing in debug simplexes and capacity. You may pass in NULL and 0
	// for these.
	ShapeDistance :: proc(#by_ptr input: DistanceInput, cache: ^SimplexCache, simplexes: [^]Simplex, simplexCapacity: i32) -> DistanceOutput ---

	// Perform a linear shape cast of shape B moving and shape A fixed. Determines the hit point, normal, and translation
	// fraction. The query runs in frame A, so the hit point and normal are returned in frame A. Initially touching shapes
	// are a miss.
	ShapeCast :: proc(#by_ptr input: ShapeCastPairInput) -> CastOutput ---

	// Evaluate the transform sweep at a specific time.
	GetSweepTransform :: proc(#by_ptr sweep: Sweep, time: f32) -> Transform ---

	// Compute the upper bound on time before two shapes penetrate. Time is represented as
	// a fraction between [0,tMax]. This uses a swept separating axis and may miss some intermediate,
	// non-tunneling collisions. If you change the time interval, you should call this function
	// again.
	TimeOfImpact :: proc(#by_ptr input: TOIInput) -> TOIOutput ---

	// ---- collision ----

	// Collide two spheres.
	CollideSpheres :: proc(manifold: ^LocalManifold, capacity: i32, #by_ptr sphereA: Sphere, #by_ptr sphereB: Sphere, transformBtoA: Transform) ---

	// Collide a capsule and a sphere.
	CollideCapsuleAndSphere :: proc(manifold: ^LocalManifold, capacity: i32, #by_ptr capsuleA: Capsule, #by_ptr sphereB: Sphere, transformBtoA: Transform) ---

	// Collide a hull and a sphere.
	CollideHullAndSphere :: proc(manifold: ^LocalManifold, capacity: i32, hullA: ^HullData, #by_ptr sphereB: Sphere, transformBtoA: Transform, cache: ^SimplexCache) ---

	// Collide two capsules.
	CollideCapsules :: proc(manifold: ^LocalManifold, capacity: i32, #by_ptr capsuleA: Capsule, #by_ptr capsuleB: Capsule, transformBtoA: Transform) ---

	// Collide a hull and a capsule.
	CollideHullAndCapsule :: proc(manifold: ^LocalManifold, capacity: i32, hullA: ^HullData, #by_ptr capsuleB: Capsule, transformBtoA: Transform, cache: ^SimplexCache) ---

	// Collide two hulls.
	CollideHulls :: proc(manifold: ^LocalManifold, capacity: i32, hullA: ^HullData, hullB: ^HullData, transformBtoA: Transform, cache: ^SATCache) ---

	// Collide a triangle and capsule. Normal points from triangle to capsule.
	CollideTriangleAndCapsule :: proc(manifold: ^LocalManifold, capacity: i32, triangleA: ^[3]Vec3, #by_ptr capsuleB: Capsule, cache: ^SimplexCache) ---

	// Collide a triangle and hull. Normal points from triangle to hull.
	CollideTriangleAndHull :: proc(manifold: ^LocalManifold, capacity: i32, v1, v2, v3: Vec3, hullB: ^HullData, cache: ^SATCache, enableSpeculative: bool) ---

	// Collide a triangle and sphere. Normal points from triangle to sphere.
	CollideTriangleAndSphere :: proc(manifold: ^LocalManifold, capacity: i32, triangleA: ^[3]Vec3, #by_ptr sphereB: Sphere) ---

	// Collide a mesh and hull for testing.
	CollideMeshAndHull :: proc(manifolds: [^]Manifold, capacity: i32, #by_ptr mesh: Mesh, hull: ^HullData, transformBtoA: Transform, enableSpeculative: bool, handleGhosts: bool) -> i32 ---

	// Collide a mesh and sphere for testing.
	CollideMeshAndSphere :: proc(manifolds: [^]Manifold, capacity: i32, #by_ptr mesh: Mesh, #by_ptr sphere: Sphere, transformBtoA: Transform, enableSpeculative: bool, handleGhosts: bool) -> i32 ---

	// Compute a 2D hull. Used internally for contact manifold simplification. Here for testing.
	Hull2D :: proc(pts: [^]Point2D, count: i32, hull: [^]Point2D, flags: Hull2DFlags) -> i32 ---

	// Simplify a 2D hull. Used internally for contact manifold simplification. Here for testing.
	SimplifyHull2D :: proc(hull: [^]Point2D, count: i32, target: i32) -> i32 ---

	// ---- character ----

	// Solves the position of a mover that satisfies the given collision planes.
	// @param targetDelta the desired translation from the position used to generate the collision planes
	// @param planes the collision planes
	// @param count the number of collision planes
	SolvePlanes :: proc(targetDelta: Vec3, planes: [^]CollisionPlane, count: i32) -> PlaneSolverResult ---

	// Clips the velocity against the given collision planes. Planes with zero push or clipVelocity
	// set to false are skipped.
	ClipVector :: proc(vector: Vec3, planes: [^]CollisionPlane, count: i32) -> Vec3 ---
}

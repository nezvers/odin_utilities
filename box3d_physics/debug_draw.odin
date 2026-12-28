package box3d_odin

// Box3D debug draw over the draw list of draw.odin. Box3D asks the application for a "debug shape" of every sphere, capsule, hull, mesh,
// height field and compound (CreateDebugShapeCallback), keeps the pointer it gets back and hands it to DrawShapeFcn with the transform of the
// body. Here a debug shape is a slot of a fixed pool that points at the shape data Box3D owns; drawing walks that data (hull faces, mesh
// triangles, height field cells, compound children) and emits triangles. Nothing allocates.

import "base:runtime"
import "core:fmt"
import b3 "box3d"

MAX_DEBUG_SHAPES :: 1 << 16

DebugShapeKind :: enum u8 {
    FREE,
    SPHERE,
    CAPSULE,
    HULL,
    MESH,
    HEIGHT_FIELD,
    COMPOUND,
}

DebugShapeSlot :: struct {
    kind: DebugShapeKind,
    ground: bool,           // SetGroundShape: drawn with the procedural grid
    body_type: b3.BodyType,
    shape_id: b3.ShapeId,
    next_free: i32,
    sphere: b3.Sphere,
    capsule: b3.Capsule,
    hull: ^b3.HullData,
    mesh: ^b3.MeshData,
    scale: b3.Vec3,
    height_field: ^b3.HeightFieldData,
    compound: ^b3.CompoundData,
}

DebugShapes :: struct {
    slots: [MAX_DEBUG_SHAPES]DebugShapeSlot,
    first_free: i32,
    used: i32,              // slots ever handed out
    // the shape that is drawn with a different look (the ground of the samples)
    exhausted: bool,
}

debug_shapes: DebugShapes

// What the frame draws besides the shapes: set by the host
DebugDrawOptions :: struct {
    wire_shapes: bool,      // the outline of the triangles instead of the filled ones
}

@(private="file")
allocSlot :: proc() -> ^DebugShapeSlot {
    shapes: ^DebugShapes = &debug_shapes
    index: i32
    if shapes.first_free > 0 {
        index = shapes.first_free - 1
        shapes.first_free = shapes.slots[index].next_free
    } else {
        if shapes.used >= MAX_DEBUG_SHAPES {
            shapes.exhausted = true
            return nil
        }
        index = shapes.used
        shapes.used += 1
    }
    shapes.slots[index] = {}
    return &shapes.slots[index]
}

// The pointer Box3D keeps is the slot index plus one (nil means no shape)
@(private="file")
slotOf :: proc "contextless" (user_shape: rawptr) -> ^DebugShapeSlot {
    index: int = int(uintptr(user_shape)) - 1
    if index < 0 || index >= MAX_DEBUG_SHAPES { return nil }
    return &debug_shapes.slots[index]
}

@(private="file")
createDebugShape :: proc "c" (debug_shape: ^b3.DebugShape, user_context: rawptr) -> rawptr {
    context = runtime.default_context()
    slot: ^DebugShapeSlot = allocSlot()
    if slot == nil { return nil }
    slot.shape_id = debug_shape.shapeId
    slot.body_type = b3.Body_GetType(b3.Shape_GetBody(debug_shape.shapeId))
    slot.ground = string(b3.Shape_GetName(debug_shape.shapeId)) == GROUND_SHAPE_NAME
    switch debug_shape.type {
    case .sphereShape:
        slot.kind = .SPHERE
        slot.sphere = debug_shape.sphere^
    case .capsuleShape:
        slot.kind = .CAPSULE
        slot.capsule = debug_shape.capsule^
    case .hullShape:
        slot.kind = .HULL
        slot.hull = debug_shape.hull
    case .meshShape:
        slot.kind = .MESH
        slot.mesh = debug_shape.mesh.data
        slot.scale = debug_shape.mesh.scale
    case .heightShape:
        slot.kind = .HEIGHT_FIELD
        slot.height_field = debug_shape.heightField
    case .compoundShape:
        slot.kind = .COMPOUND
        slot.compound = debug_shape.compound
    case .shapeTypeCount:
        return nil
    }
    return rawptr(uintptr((uintptr(slot) - uintptr(&debug_shapes.slots[0])) / size_of(DebugShapeSlot) + 1))
}

@(private="file")
destroyDebugShape :: proc "c" (user_shape: rawptr, user_context: rawptr) {
    slot: ^DebugShapeSlot = slotOf(user_shape)
    if slot == nil { return }
    index: i32 = i32(int(uintptr(user_shape)) - 1)
    slot^ = {}
    slot.next_free = debug_shapes.first_free
    debug_shapes.first_free = index + 1
}

GROUND_SHAPE_NAME :: "ground"    // BOX3D_GROUND_SHAPE_NAME of the C++ debug adapter

// The ground of a sample: drawn with the procedural grid by a GPU drawer (SetGroundShape of the C++ debug adapter)
SetGroundShape :: proc(shape_id: b3.ShapeId) {
    if !b3.Shape_IsValid(shape_id) { return }
    b3.Shape_SetName(shape_id, GROUND_SHAPE_NAME)
    for &slot in debug_shapes.slots[:debug_shapes.used] {
        if slot.kind != .FREE && slot.shape_id == shape_id { slot.ground = true }
    }
}

// PBR of the C++ debug adapter: per body type (static, kinematic, dynamic), and the presets of the colour's high byte
@(private="file")
BODY_TYPE_METALLIC :: [3]f32{0, 0, 0}
@(private="file")
BODY_TYPE_ROUGHNESS :: [3]f32{0.70, 0.55, 0.40}
@(private="file")
PRESET_METALLIC :: [6]f32{0, 0, 0, 0, 0, 0.85}
@(private="file")
PRESET_ROUGHNESS :: [6]f32{0.50, 0.85, 0.65, 0.95, 0.30, 0.35}

// Set the two callbacks of the world definition: do it before CreateWorld
DebugShapesAttach :: proc(world_def: ^b3.WorldDef) {
    world_def.createDebugShape = createDebugShape
    world_def.destroyDebugShape = destroyDebugShape
}

// ------------------------------------------------------------------------------------------------
// Drawing the shapes
// ------------------------------------------------------------------------------------------------

// A convex hull: the faces fanned from their first corner
DrawHull :: proc(transform: b3.Transform, hull: ^b3.HullData, color: Vec4) {
    points: [^]b3.Vec3 = b3.GetHullPoints(hull)
    edges: [^]b3.HullHalfEdge = b3.GetHullEdges(hull)
    faces: [^]b3.HullFace = b3.GetHullFaces(hull)
    for f in 0 ..< int(hull.faceCount) {
        first: u8 = faces[f].edge
        // fan around the first vertex of the face
        origin: b3.Vec3 = b3.TransformPoint(transform, points[edges[first].origin])
        e: u8 = edges[first].next
        for {
            next: u8 = edges[e].next
            if next == first { break }
            a: b3.Vec3 = b3.TransformPoint(transform, points[edges[e].origin])
            b: b3.Vec3 = b3.TransformPoint(transform, points[edges[next].origin])
            DrawTriangleSolid(origin, a, b, color)
            e = next
        }
    }
}

// Triangles of a mesh with the scale, double sided: terrain is looked at from every side
@(private="file")
drawMesh :: proc(transform: b3.Transform, mesh: ^b3.MeshData, scale: b3.Vec3, color: Vec4) {
    vertices: [^]b3.Vec3 = b3.GetMeshVertices(mesh)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(mesh)
    // a mesh that is not in view at all costs nothing
    if !boundsInView(transform, mesh.bounds, scale) { return }
    for i in 0 ..< int(mesh.triangleCount) {
        t: b3.MeshTriangle = triangles[i]
        a: b3.Vec3 = b3.TransformPoint(transform, vertices[t.index1] * scale)
        b: b3.Vec3 = b3.TransformPoint(transform, vertices[t.index2] * scale)
        c: b3.Vec3 = b3.TransformPoint(transform, vertices[t.index3] * scale)
        DrawTriangleSolid(a, b, c, color, true)
    }
}

@(private="file")
drawHeightField :: proc(transform: b3.Transform, hf: ^b3.HeightFieldData, color: Vec4) {
    heights: [^]u16 = b3.GetHeightFieldCompressedHeights(hf)
    columns: int = int(hf.columnCount)
    rows: int = int(hf.rowCount)
    if !boundsInView(transform, hf.aabb, {1, 1, 1}) { return }
    point :: proc(transform: b3.Transform, hf: ^b3.HeightFieldData, heights: [^]u16, columns, row, column: int) -> b3.Vec3 {
        height: f32 = hf.minHeight + hf.heightScale * f32(heights[row * columns + column])
        return b3.TransformPoint(transform, hf.scale * b3.Vec3{f32(column), height, f32(row)})
    }
    for row in 0 ..< rows - 1 {
        for column in 0 ..< columns - 1 {
            p11: b3.Vec3 = point(transform, hf, heights, columns, row, column)
            p12: b3.Vec3 = point(transform, hf, heights, columns, row, column + 1)
            p21: b3.Vec3 = point(transform, hf, heights, columns, row + 1, column)
            p22: b3.Vec3 = point(transform, hf, heights, columns, row + 1, column + 1)
            DrawTriangleSolid(p11, p21, p12, color, true)
            DrawTriangleSolid(p12, p21, p22, color, true)
        }
    }
}

// Is the box of a shape (local bounds, scale, transform) possibly on the screen: its bounding sphere against the camera
@(private="file")
boundsInView :: proc(transform: b3.Transform, bounds: b3.AABB, scale: b3.Vec3) -> bool {
    camera: ^Camera = draw_camera
    if camera == nil { return false }
    low: b3.Vec3 = bounds.lowerBound * scale
    high: b3.Vec3 = bounds.upperBound * scale
    center: b3.Vec3 = b3.TransformPoint(transform, (low + high) * 0.5)
    radius: f32 = Vec3Length(high - low) * 0.5
    view: Vec3 = CameraToView(camera, center)
    if -view.z < -radius { return false }
    // the frustum sides by the focal length
    depth: f32 = max(-view.z, 0.0001)
    half_width: f32 = camera.size.x * 0.5
    half_height: f32 = camera.size.y * 0.5
    px: f32 = view.x / depth * camera.focal
    py: f32 = view.y / depth * camera.focal
    pr: f32 = radius / depth * camera.focal
    if -view.z < radius { return true }
    return abs(px) < half_width + pr && abs(py) < half_height + pr
}

@(private="file")
drawCompound :: proc(transform: b3.Transform, compound: ^b3.CompoundData, color: Vec4) {
    for i in 0 ..< int(compound.sphereCount) {
        child: b3.CompoundSphere = b3.GetCompoundSphere(compound, i32(i))
        DrawSolidSphere(transform, child.sphere, color)
    }
    for i in 0 ..< int(compound.capsuleCount) {
        child: b3.CompoundCapsule = b3.GetCompoundCapsule(compound, i32(i))
        DrawSolidCapsule(transform, child.capsule, color)
    }
    for i in 0 ..< int(compound.hullCount) {
        child: b3.CompoundHull = b3.GetCompoundHull(compound, i32(i))
        DrawHull(b3.MulTransforms(transform, child.transform), child.hull, color)
    }
    for i in 0 ..< int(compound.meshCount) {
        child: b3.CompoundMesh = b3.GetCompoundMesh(compound, i32(i))
        drawMesh(b3.MulTransforms(transform, child.transform), child.meshData, child.scale, color)
    }
}

@(private="file")
drawShape :: proc "c" (user_shape: rawptr, transform: b3.WorldTransform, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    slot: ^DebugShapeSlot = slotOf(user_shape)
    if slot == nil { return }
    rgba: Vec4 = MakeColor(color)
    preset: u32 = u32(color) >> 24
    type: int = clamp(int(slot.body_type), 0, 2)
    if preset > 0 && preset < 6 {
        metallic: [6]f32 = PRESET_METALLIC
        roughness: [6]f32 = PRESET_ROUGHNESS
        gpu_material = {metallic[preset], roughness[preset], slot.ground, false}
    } else {
        metallic: [3]f32 = BODY_TYPE_METALLIC
        roughness: [3]f32 = BODY_TYPE_ROUGHNESS
        gpu_material = {metallic[type], roughness[type], slot.ground, false}
    }
    // the outline of the selected body: its shapes' instances are copied too (Box3D draws a compound's children through this one call)
    gpu_material.highlight = b3.IS_NON_NULL(gpu_selected_body) && b3.Shape_GetBody(slot.shape_id) == gpu_selected_body
    defer gpu_material = {GPU_DEFAULT_METALLIC, GPU_DEFAULT_ROUGHNESS, false, false}
    switch slot.kind {
    case .FREE:
    case .SPHERE: DrawSolidSphere(transform, slot.sphere, rgba)
    case .CAPSULE: DrawSolidCapsule(transform, slot.capsule, rgba)
    case .HULL: DrawHull(transform, slot.hull, rgba)
    case .MESH: drawMesh(transform, slot.mesh, slot.scale, rgba)
    case .HEIGHT_FIELD: drawHeightField(transform, slot.height_field, rgba)
    case .COMPOUND: drawCompound(transform, slot.compound, rgba)
    }
}

@(private="file")
drawSegment :: proc "c" (p1, p2: b3.Pos, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    DrawLine(p1, p2, MakeColor(color))
}

@(private="file")
drawTransform :: proc "c" (transform: b3.WorldTransform, user_context: rawptr) {
    context = runtime.default_context()
    DrawAxes(transform, 0.5)
}

@(private="file")
drawPoint :: proc "c" (p: b3.Pos, size: f32, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    DrawPoint(p, size, MakeColor(color))
}

@(private="file")
drawSphere :: proc "c" (p: b3.Pos, radius: f32, color: b3.HexColor, alpha: f32, user_context: rawptr) {
    context = runtime.default_context()
    DrawSphere({p = p, q = b3.Quat_identity}, radius, MakeColorAlpha(color, alpha))
}

@(private="file")
drawCapsule :: proc "c" (p1, p2: b3.Pos, radius: f32, color: b3.HexColor, alpha: f32, user_context: rawptr) {
    context = runtime.default_context()
    DrawSolidCapsule(b3.Transform_identity, {center1 = p1, center2 = p2, radius = radius}, MakeColorAlpha(color, alpha))
}

@(private="file")
drawBounds :: proc "c" (aabb: b3.AABB, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    DrawBounds(aabb, 0, MakeColor(color))
}

@(private="file")
drawBox :: proc "c" (extents: b3.Vec3, transform: b3.WorldTransform, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    DrawCube(transform, extents * 2, MakeColor(color))
}

@(private="file")
drawString :: proc "c" (p: b3.Pos, s: cstring, color: b3.HexColor, user_context: rawptr) {
    context = runtime.default_context()
    DrawString3D(p, MakeColor(color), "%s", string(s))
}

// The debug draw of Box3D that fills draw_list. Call DrawBegin before World_Draw.
DebugDrawInit :: proc(debug_draw: ^b3.DebugDraw) {
    debug_draw^ = b3.DefaultDebugDraw()
    debug_draw.DrawShapeFcn = drawShape
    debug_draw.DrawSegmentFcn = drawSegment
    debug_draw.DrawTransformFcn = drawTransform
    debug_draw.DrawPointFcn = drawPoint
    debug_draw.DrawSphereFcn = drawSphere
    debug_draw.DrawCapsuleFcn = drawCapsule
    debug_draw.DrawBoundsFcn = drawBounds
    debug_draw.DrawBoxFcn = drawBox
    debug_draw.DrawStringFcn = drawString
    debug_draw.drawShapes = true
    debug_draw.drawingBounds = {{-1e9, -1e9, -1e9}, {1e9, 1e9, 1e9}}
    debug_draw.forceScale = 1
    debug_draw.jointScale = 1
}

_ :: fmt

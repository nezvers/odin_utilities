#+build !js
package box3d_odin

// A test file of its own: box3d_odin builds for the web, where core:testing does not compile

import "core:math"
import "core:sync"
import "core:testing"
import b3 "box3d"
import rlight "../rendering/lighting"

// The GPU scene is global and the test runner is multi threaded: the tests that switch it on take turns
@(private="file")
gpu_scene_test_lock: sync.Mutex

// The GPU scene: solid draws go to it instead of the software list while it is on, opaque and transparent apart, the transparent far to near,
// colours in linear light, the ground material on what SetGroundShape marked
@(test)
test_gpu_scene_records_solid_shapes_apart_from_the_software_list :: proc(t: ^testing.T) {
    sync.mutex_lock(&gpu_scene_test_lock)
    defer sync.mutex_unlock(&gpu_scene_test_lock)
    GpuSceneEnable(true)
    defer GpuSceneEnable(false)
    draw_list.tri_count = 0

    eye: Vec3 = {0, 0, 10}
    DrawSolidSphere({p = {0, 0, 0}, q = b3.Quat(1)}, {radius = 1}, {1, 1, 1, 1})
    DrawSolidSphere({p = {0, 0, -5}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawSolidSphere({p = {0, 0, -20}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawSolidSphere({p = {0, 0, 5}, q = b3.Quat(1)}, {radius = 1}, {0.5, 0.5, 0.5, 0.5})
    DrawTriangleSolid({0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {1, 1, 1, 1})
    GpuSceneFinish(eye)

    testing.expect_value(t, draw_list.tri_count, 0)
    testing.expect_value(t, GpuSceneCount(), 5)
    opaque, clear := GpuSceneInstances(.SPHERE)
    testing.expect_value(t, len(opaque), 1)
    testing.expect_value(t, len(clear), 3)
    // far to near: z = -20, -5, 5 from an eye at z = 10
    testing.expect_value(t, clear[0].row2.w, -20)
    testing.expect_value(t, clear[1].row2.w, -5)
    testing.expect_value(t, clear[2].row2.w, 5)
    testing.expect(t, abs(clear[0].color.r - SrgbToLinear(0.5)) < 1e-6, "colours are linear")
    testing.expect_value(t, opaque[0].params.x, 1)

    triangles, _ := GpuSceneInstances(.TRIANGLE)
    testing.expect_value(t, len(triangles), 1)
    // the face normal of a, b, c (CCW seen from above is +y)
    testing.expect(t, abs(abs(triangles[0].params.y) - 1) < 1e-6, "the triangle carries its face normal")
    testing.expect_value(t, triangles[0].material.z, 0)

    gpu_material.ground = true
    DrawTriangleSolid({0, 0, 0}, {1, 0, 0}, {0, 0, 1}, {1, 1, 1, 1})
    gpu_material = {}
    triangles, _ = GpuSceneInstances(.TRIANGLE)
    testing.expect_value(t, triangles[1].material.z, 1)
    testing.expect_value(t, triangles[1].material.w, GPU_GRID_CELL)

    GpuSceneClear()
    testing.expect_value(t, GpuSceneCount(), 0)
}

// A frame of a camera at `eye` turned by `yaw` about the vertical, looking 20 degrees down; no bake (GpuFrameOf would bake the sky)
@(private="file")
test_shadow_frame :: proc(eye: Vec3, yaw: f32) -> (frame: GpuFrame) {
    pitch: f32 = -20 * math.RAD_PER_DEG
    frame.eye = eye
    frame.look = {math.sin(yaw) * math.cos(pitch), math.sin(pitch), -math.cos(yaw) * math.cos(pitch)}
    frame.right = Vec3Normalize(Vec3Cross(frame.look, {0, 1, 0}))
    frame.up = Vec3Cross(frame.right, frame.look)
    frame.tan_half_fov = math.tan(f32(30 * math.RAD_PER_DEG))
    frame.near = 0.1
    frame.sun_dir = Vec3Normalize({0.5, 0.8, 0.4})
    return
}

// The modes: SIMPLE one map over the near part of the view, CASCADED four from the official split distances, OFF none
@(test)
test_shadow_modes :: proc(t: ^testing.T) {
    frame: GpuFrame = test_shadow_frame({3, 6, 12}, 0.4)
    simple: GpuShadow = GpuShadowFit(frame, 1.5, .SIMPLE)
    testing.expect_value(t, simple.count, 1)
    testing.expect_value(t, simple.map_size, GPU_SHADOW_SIMPLE_SIZE)
    testing.expect_value(t, simple.fits[0].far, GPU_SHADOW_SIMPLE_FAR)
    cascaded: GpuShadow = GpuShadowFit(frame, 1.5, .CASCADED)
    testing.expect_value(t, cascaded.count, GPU_SHADOW_CASCADES)
    testing.expect_value(t, cascaded.map_size, 2 * GPU_SHADOW_CASCADE_SIZE)
    testing.expect(t, abs(cascaded.fits[0].near - GPU_SHADOW_SPLIT_NEAR) < 1e-4 && abs(cascaded.fits[3].far - GPU_SHADOW_SPLIT_FAR) < 1e-3, "the official split distances")
    off: GpuShadow = GpuShadowFit(frame, 1.5, .OFF)
    testing.expect_value(t, off.count, 0)
}

// The shadow row of the atlas: its own row after the BRDF table, the mode, count and sizes where the shaders read them
@(test)
test_shadow_row_layout :: proc(t: ^testing.T) {
    testing.expect_value(t, GPU_SHADOW_ROW, rlight.ENVIRONMENT_HEIGHT)
    testing.expect(t, GPU_SHADOW_TEXELS <= GPU_IBL_WIDTH)
    frame: GpuFrame = test_shadow_frame({0, 4, 8}, 0)
    s: GpuShadow = GpuShadowFit(frame, 1.5, .CASCADED)
    texels: [GPU_SHADOW_TEXELS][4]f32 = GpuShadowTexels(s, frame)
    testing.expect_value(t, texels[15], [4]f32{f32(GpuShadowMode.CASCADED), 4, GPU_SHADOW_CASCADE_SIZE, 2 * GPU_SHADOW_CASCADE_SIZE})
    testing.expect_value(t, texels[5], s.fits[1].rows[2])
    testing.expect_value(t, texels[12], [4]f32{s.fits[0].far, s.fits[1].far, s.fits[2].far, s.fits[3].far})
}

// The Render settings reach the frame: the flat ambient replaces the IBL in sun.a, exposure and saturation the tone, the sun strength its
// radiance; the panel's angles give the direction back
@(test)
test_render_settings_reach_the_frame :: proc(t: ^testing.T) {
    camera: Camera = {pivot = {0, 1, 0}, yaw = 0.3, pitch = 0.4, radius = 10, fov = 0.8, near = 0.1, far = 100, size = {1280, 720}}
    CameraUpdate(&camera)
    defer gpu_render = GPU_RENDER_DEFAULT
    gpu_render = GPU_RENDER_DEFAULT
    standard: GpuFrame = GpuFrameOf(&camera)
    testing.expect_value(t, standard.sun.a, 0)
    testing.expect_value(t, standard.tone, [2]f32{GPU_EXPOSURE_EV, GPU_SATURATION})
    gpu_render.ibl = false
    gpu_render.exposure = -1
    gpu_render.saturation = 1
    gpu_render.sun_strength = 0.4
    changed: GpuFrame = GpuFrameOf(&camera)
    testing.expect_value(t, changed.sun.a, GPU_FLAT_AMBIENT)
    testing.expect_value(t, changed.tone, [2]f32{-1, 1})
    testing.expect(t, abs(changed.sun.r - standard.sun.r * 0.5) < 1e-4, "half the sun strength halves the radiance")
    azimuth, elevation: f32 = GpuSunAngles(GPU_SUN_DIRECTION)
    back: Vec3 = GpuSunDirection(azimuth, elevation)
    testing.expect(t, Vec3Length(back - Vec3Normalize(GPU_SUN_DIRECTION)) < 1e-5, "the angles give the direction back")
}

// The selected body's shapes are copied for the outline, opaque or transparent, and only while a shape of it is being drawn
@(test)
test_gpu_scene_copies_the_selected_bodys_instances_for_the_outline :: proc(t: ^testing.T) {
    sync.mutex_lock(&gpu_scene_test_lock)
    defer sync.mutex_unlock(&gpu_scene_test_lock)
    GpuSceneEnable(true)
    defer GpuSceneEnable(false)

    DrawSolidSphere({p = {0, 0, 0}, q = b3.Quat(1)}, {radius = 1}, {1, 1, 1, 1})
    testing.expect(t, !GpuHighlightAny(), "nothing is highlighted without a selected shape")
    gpu_material.highlight = true
    DrawSolidSphere({p = {0, 0, 1}, q = b3.Quat(1)}, {radius = 1}, {1, 1, 1, 1})
    DrawSolidSphere({p = {0, 0, 2}, q = b3.Quat(1)}, {radius = 1}, {1, 1, 1, 0.5})
    gpu_material = {}
    testing.expect_value(t, GpuSceneCount(), 3)
    testing.expect_value(t, len(GpuHighlightInstances(.SPHERE)), 2)
    testing.expect_value(t, len(GpuHighlightInstances(.CUBE)), 0)
    testing.expect(t, GpuHighlightAny(), "the selected shapes are kept")
    GpuSceneClear()
    testing.expect(t, !GpuHighlightAny(), "a new frame starts without them")
}

// The edge overlay of a box mesh: each of the 18 edges (12 sides, 6 face diagonals) once, the sides convex and the diagonals flat; mesh edges
// are the flat grey until convexity is shown, alpha scaled and kept under 1
@(test)
test_mesh_edges_are_drawn_once_and_classified_as_the_official_overlay :: proc(t: ^testing.T) {
    mesh: ^b3.MeshData = b3.CreateBoxMesh({0, 0, 0}, {1, 1, 1}, true)
    defer b3.DestroyMesh(mesh)
    triangles: [^]b3.MeshTriangle = b3.GetMeshTriangles(mesh)
    flags: [^]u8 = b3.GetMeshFlags(mesh)
    angles: [^]i8 = b3.GetMeshEdgeAngles(mesh)
    testing.expect(t, flags != nil && angles != nil, "a mesh with identified edges has flags and angles")
    concave: [3]b3.MeshEdgeFlags = {.concaveEdge1, .concaveEdge2, .concaveEdge3}
    inverse: [3]b3.MeshEdgeFlags = {.inverseConcaveEdge1, .inverseConcaveEdge2, .inverseConcaveEdge3}
    seen: [64][2]i32
    seen_count: int
    classes: [EdgeClass]int
    for i in 0 ..< int(mesh.triangleCount) {
        corners: [3]i32 = {triangles[i].index1, triangles[i].index2, triangles[i].index3}
        for k in 0 ..< 3 {
            from: i32 = corners[k]
            to: i32 = corners[(k + 1) % 3]
            if !MeshEdgeDraws(angles, i, k, from, to) { continue }
            key: [2]i32 = {min(from, to), max(from, to)}
            for other in seen[:seen_count] { testing.expect(t, other != key, "an edge is drawn once") }
            if seen_count < len(seen) { seen[seen_count] = key }
            seen_count += 1
            classes[EdgeClassify(flags[i], concave[k], inverse[k])] += 1
        }
    }
    testing.expect_value(t, seen_count, 18)
    testing.expect_value(t, classes[.CONVEX], 12)
    testing.expect_value(t, classes[.FLAT], 6)

    settings: GpuRenderSettings = GPU_RENDER_DEFAULT
    testing.expect_value(t, EdgeColor(.CONVEX, settings), EDGE_FLAT_COLOR)
    settings.edge_convexity = true
    testing.expect_value(t, EdgeColor(.CONCAVE, settings), EDGE_CONCAVE_COLOR)
    settings.edge_alpha = 4
    testing.expect_value(t, EdgeColor(.CONVEX, settings).a, f32(1))
}

// Edges need the scene's depth: without overlay storage (headless, no drawer) nothing is drawn
@(test)
test_edges_are_drawn_only_where_the_list_keeps_overlays :: proc(t: ^testing.T) {
    sync.mutex_lock(&gpu_scene_test_lock)
    defer sync.mutex_unlock(&gpu_scene_test_lock)
    camera: Camera
    CameraInit(&camera, {1280, 720})
    DrawBegin(&camera)
    DrawEdge({0, 0, 0}, {1, 0, 0}, EDGE_HULL_COLOR)
    testing.expect_value(t, draw_list.overlay_count, 0)
    testing.expect_value(t, draw_list.line_count, 0)
    testing.expect(t, !DrawEdgesOn(), "no edges without overlays")
    // with a drawer's overlays they are lines of the frame, 1.5 pixels, hidden behind the scene
    GpuSceneEnable(true)
    defer GpuSceneEnable(false)
    gpu_overlays = true
    defer gpu_overlays = false
    DrawBegin(&camera)
    testing.expect(t, DrawEdgesOn(), "edges with overlays")
    DrawEdge({0, 0, 0}, {1, 0, 0}, EDGE_HULL_COLOR)
    // in storage of their own, so a drawer can draw them before the transparent shapes; the sample lines keep theirs
    testing.expect_value(t, len(GpuOverlays()), 0)
    testing.expect_value(t, len(GpuEdges()), 1)
    testing.expect_value(t, GpuEdges()[0].a.w, f32(EDGE_THICKNESS))
    testing.expect_value(t, GpuEdges()[0].flags.y, f32(OverlayOcclusion.Hide))
    DrawBegin(nil)
    testing.expect_value(t, len(GpuEdges()), 0)
}

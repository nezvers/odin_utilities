package box3d_odin

// The scene for a GPU drawer, recorded beside the software draw list: when a framework drawer is there (`GpuSceneEnable`), the solid draw
// procs of draw.odin record instances here instead of projected triangles, and the drawer of the framework (glue_raylib, glue_karl2d)
// draws them with a depth buffer and the shaders of the official samples (shaders/shapes.glsl). Lines, points and labels stay in the
// software list and are drawn over the picture. The scene itself (instances, lists, sorts, settings, frame) is rendering's (`rendering/scene`);
// this file keeps box3d's storage, the edge overlay settings and the draw procs that turn Box3D shapes (transforms, quaternions) into instances.

import "core:math"
import b3 "box3d"
import rlight "../rendering/lighting"
import rshaders "../rendering/shaders"
import rscene "../rendering/scene"

GPU_SHAPES_GLSL :: rshaders.LIGHTING_GLSL + #load("shaders/shapes.glsl", string)

GPU_SHAPE_CAPACITY :: 1 << 15
GPU_TRIANGLE_CAPACITY :: 1 << 18
GPU_OVERLAY_CAPACITY :: 1 << 14     // lines and points a drawer keeps in one buffer (more are drawn in runs)
GPU_EDGE_CAPACITY :: 1 << 15        // shape edges a drawer keeps in one buffer (more are drawn in runs or from memory)
GPU_TEXT_CAPACITY :: MAX_LABELS * LABEL_LENGTH  // glyphs of the labels of a frame at most (rendering projected world_text.odin)
GPU_HIGHLIGHT_CAPACITY :: 1 << 12           // instances of the selected body per kind (its outline), more are left out
GPU_HIGHLIGHT_TRIANGLE_CAPACITY :: 1 << 15  // its triangles (a mesh body)

// The official look (InitRenderer of box3d/samples/gfx/renderer.c), as rendering/scene keeps it
GPU_SUN_DIRECTION :: rscene.SUN_DIRECTION
GPU_SUN_COLOR :: rscene.SUN_COLOR
GPU_SUN_STRENGTH :: rscene.SUN_STRENGTH
GPU_EXPOSURE_EV :: rscene.EXPOSURE_EV
GPU_SATURATION :: rscene.SATURATION
GPU_GRID_CELL :: rscene.GRID_CELL     // BOX3D_GROUND_GRID_CELL_SIZE
GPU_FLAT_AMBIENT :: rscene.FLAT_AMBIENT
GPU_SCENE_SAMPLES :: rscene.SCENE_SAMPLES
GPU_DEFAULT_METALLIC :: rscene.DEFAULT_METALLIC
GPU_DEFAULT_ROUGHNESS :: rscene.DEFAULT_ROUGHNESS

GpuAoResolution :: rscene.AoResolution

// The Render Settings (the official samples' Render menu and the sun of InitRenderer): rendering's scene settings plus box3d's edge overlay,
// read by GpuFrameOf every frame, set by the host's panel. Global, as in the official samples: a sample switch keeps them.
GpuRenderSettings :: struct {
    using scene:    rscene.Settings,
    // the edge overlay (gfx/edges.c, the Render menu of the official samples): hull edges, mesh and height field edges coloured by
    // convexity instead of the flat grey, and a scale of their alpha
    hull_edges:     bool,
    edge_convexity: bool,
    edge_alpha:     f32,
}

GPU_RENDER_DEFAULT :: GpuRenderSettings{scene = rscene.SETTINGS_DEFAULT, hull_edges = true, edge_alpha = 1}

gpu_render: GpuRenderSettings = GPU_RENDER_DEFAULT

GpuSunAngles :: rscene.SunAngles
GpuSunDirection :: rscene.SunDirection

GpuInstance :: rscene.Instance
GpuKind :: rscene.Kind
GPU_PREPASS_KINDS :: rscene.PREPASS_KINDS

// rendering's scene on box3d's storage; `enabled` once a framework drawer is there
GpuScene :: struct {
    using scene: rscene.Scene,
    enabled:     bool,
}

// What the debug shape being drawn asks of the material (DrawShapeFcn of debug_draw.odin sets it, the solid procs read it)
GpuMaterial :: struct {
    metallic, roughness: f32,
    ground: bool,
    highlight: bool,    // a shape of the selected body: its instances are copied for the outline
}

gpu_scene: GpuScene
// The drawer sets it once its overlay program loaded: lines and points then go to GpuOverlays in world space (depth aware), not the screen list
gpu_overlays: bool
// The drawer sets it once its outline program loaded: the selected body is then ringed on the GPU, not boxed by its bounds
gpu_outline: bool
// The drawer sets it once its text program and atlas loaded: labels are then drawn in the scene with a halo (GpuTextList), not by the kit
gpu_text: bool
// The body the host selected, set before the debug draw so that its shapes are copied for the outline (null: none)
gpu_selected_body: b3.BodyId
gpu_material: GpuMaterial = {GPU_DEFAULT_METALLIC, GPU_DEFAULT_ROUGHNESS, false, false}

@(private="file")
gpu_cubes: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_spheres: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_capsules: [GPU_SHAPE_CAPACITY]GpuInstance
@(private="file")
gpu_triangles: [GPU_TRIANGLE_CAPACITY]GpuInstance
@(private="file")
gpu_keys: [GPU_TRIANGLE_CAPACITY]f32
@(private="file")
gpu_highlight_cubes: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_spheres: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_capsules: [GPU_HIGHLIGHT_CAPACITY]GpuInstance
@(private="file")
gpu_highlight_triangles: [GPU_HIGHLIGHT_TRIANGLE_CAPACITY]GpuInstance
// The opaque cubes, spheres and capsules are sorted near to far (rscene.SceneFinish): distance key and index, back and forth between passes
@(private="file")
gpu_sort_pairs: [2][GPU_SHAPE_CAPACITY][2]u32
@(private="file")
gpu_sort_scratch: [GPU_SHAPE_CAPACITY]GpuInstance

// The drawer of a framework calls it once it can draw: from then on the solid shapes go to the GPU scene, not the software list
GpuSceneEnable :: proc(enabled: bool) {
    rscene.SceneInit(&gpu_scene.scene,
        {.CUBE = gpu_cubes[:], .SPHERE = gpu_spheres[:], .CAPSULE = gpu_capsules[:], .TRIANGLE = gpu_triangles[:]},
        {.CUBE = gpu_highlight_cubes[:], .SPHERE = gpu_highlight_spheres[:], .CAPSULE = gpu_highlight_capsules[:], .TRIANGLE = gpu_highlight_triangles[:]},
        {pairs = {gpu_sort_pairs[0][:], gpu_sort_pairs[1][:]}, scratch = gpu_sort_scratch[:], keys = gpu_keys[:]})
    gpu_scene.enabled = enabled
}

GpuSceneClear :: proc() {
    rscene.SceneClear(&gpu_scene.scene)
}

// The instances of the selected body of a kind, for the drawer's outline (empty without a selection)
GpuHighlightInstances :: proc(kind: GpuKind) -> []GpuInstance {
    return rscene.SceneHighlight(&gpu_scene.scene, kind)
}

// Whether the frame has something to ring
GpuHighlightAny :: proc() -> bool {
    return rscene.SceneHighlightAny(&gpu_scene.scene)
}

// Every instance recorded since the last clear, opaque and transparent, of all kinds
GpuSceneCount :: proc() -> int {
    return rscene.SceneCount(&gpu_scene.scene)
}

// The opaque instances of a kind (from the front of its array) and the transparent ones (from the back, far to near after GpuSceneFinish)
GpuSceneInstances :: proc(kind: GpuKind) -> (opaque, transparent: []GpuInstance) {
    return rscene.SceneInstances(&gpu_scene.scene, kind)
}

// End of the frame's recording: the sorts of rscene.SceneFinish
GpuSceneFinish :: proc(eye: Vec3) {
    rscene.SceneFinish(&gpu_scene.scene, eye)
}

// Colours of the draw procs are sRGB like the C++ hex colours; the official renderer shades in linear (SrgbToLinear of gfx/utility.h)
SrgbToLinear :: rscene.SrgbToLinear

@(private="file")
gpuAppend :: proc(kind: GpuKind, instance: GpuInstance) {
    rscene.SceneAppend(&gpu_scene.scene, kind, instance, gpu_material.highlight)
}

@(private="file")
gpuMaterial :: proc() -> [4]f32 {
    return rscene.InstanceMaterial(gpu_material.metallic, gpu_material.roughness, GPU_GRID_CELL if gpu_material.ground else 0)
}

// The local axes of a rotation, scaled: the rows of an instance are computed with Box3D's own rotation
@(private="file")
rotationAxes :: proc "contextless" (q: b3.Quat, scale: Vec3) -> [3]Vec3 {
    return {b3.RotateVector(q, {1, 0, 0}) * scale.x, b3.RotateVector(q, {0, 1, 0}) * scale.y, b3.RotateVector(q, {0, 0, 1}) * scale.z}
}

GpuAppendCube :: proc(transform: b3.Transform, scale: Vec3, color: Vec4) {
    gpuAppend(.CUBE, rscene.InstanceBox(rotationAxes(transform.q, scale), transform.p, rscene.ColorLinear(color), gpuMaterial()))
}

GpuAppendSphere :: proc(center: Vec3, q: b3.Quat, radius: f32, color: Vec4) {
    gpuAppend(.SPHERE, rscene.InstanceSphere(rotationAxes(q, {1, 1, 1}), center, radius, rscene.ColorLinear(color), gpuMaterial()))
}

// A capsule along the local x axis of `q`, centred at `center`
GpuAppendCapsule :: proc(center: Vec3, q: b3.Quat, half_length, radius: f32, color: Vec4) {
    gpuAppend(.CAPSULE, rscene.InstanceCapsule(rotationAxes(q, {1, 1, 1}), center, half_length, radius, rscene.ColorLinear(color), gpuMaterial()))
}

// A world space triangle with its face normal (both sides are drawn, the shader turns the normal toward the eye)
GpuAppendTriangle :: proc(a, b, c: Vec3, color: Vec4) {
    gpuAppend(.TRIANGLE, rscene.InstanceTriangle(a, b, c, rscene.ColorLinear(color), gpuMaterial()))
}

// The rotation that takes the local x axis to `axis` (unit)
GpuAxisRotation :: proc "contextless" (axis: Vec3) -> b3.Quat {
    d: f32 = axis.x
    if d < -0.9999 { return quaternion(w = 0, x = 0, y = 1, z = 0) }
    c: Vec3 = Vec3Cross({1, 0, 0}, axis)
    q: b3.Quat = quaternion(w = 1 + d, x = c.x, y = c.y, z = c.z)
    length: f32 = math.sqrt(q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z)
    return quaternion(w = q.w / length, x = q.x / length, y = q.y / length, z = q.z / length)
}

// What the shaders take besides the instances
GpuFrame :: rscene.Frame

// The AO resolution of AUTO, decided once per view size and quality, kept across a reset of the settings
gpu_ao_auto: rlight.GtaoAuto

// For a drawer before its AO passes on a target of `width` x `height`: sets `frame.gtao.half_resolution` for AUTO, and answers whether
// this frame's passes are to be timed (between two GPU waits, then `GpuAoTimed`)
GpuAoResolve :: proc(frame: ^GpuFrame, width, height: int) -> (time_it: bool) {
    return rscene.AoResolve(frame, &gpu_ao_auto, width, height)
}

// The milliseconds of the AO passes on a frame `GpuAoResolve` asked to time
GpuAoTimed :: proc(ms: f32) {
    rscene.AoTimed(&gpu_ao_auto, ms)
}

GpuFrameOf :: proc(camera: ^Camera) -> GpuFrame {
    view: rscene.View = {eye = camera.eye, right = camera.right, up = camera.up, back = camera.forward, fov = camera.fov, near = camera.near, far = camera.far}
    return rscene.FrameMake(view, gpu_render.scene, GpuSky())
}

GpuSkyCorners :: rscene.SkyCorners

GPU_CUBE_CORNERS :: rscene.CUBE_CORNERS
GPU_CUBE_INDICES :: rscene.CUBE_INDICES
GPU_TRIANGLE_CORNERS :: rscene.TRIANGLE_CORNERS

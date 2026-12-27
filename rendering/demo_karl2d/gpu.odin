package demo_karl2d

import kit_karl2d "../../demo_kit/glue_karl2d"
import demo_common "../demo_common"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rk "../glue_karl2d"
import rsoft "../software"
import rtex "../texture"

// The GPU renderer of the demo: one mesh in the 3D layer of the Karl2D fork
renderer: rk.Renderer
renderer_ready: bool
model: rk.Model

gpuInstall :: proc() {
    demo_common.gpu_drawer = {name = "Karl2D 3D layer", upload = gpuUpload, unload = gpuUnload, pose = gpuPose, pixels = gpuPixels, normal_maps = true, material_maps = true, blends = true, shadows = true, soft_shadows = true, sky_light = true, occlusion_resolution = gpuOcclusionResolution, occlusion_half = gpuOcclusionHalf, occlusion_auto = gpuOcclusionAuto, ambient_occlusion = true}
}

gpuUpload :: proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
    if !renderer_ready {
        // started once per process, whichever demo needs it first (demo_kit/glue_karl2d)
        ensure(kit_karl2d.R3dStart())
        rk.RendererInit(&renderer)
        renderer_ready = true
    }
    return rk.ModelUpload(&model, vertices, indices, parts, images, context.allocator)
}

gpuPose :: proc(vertices: []rmesh.Vertex) {
    rk.ModelPose(&model, vertices)
}

gpuUnload :: proc() {
    rk.ModelUnload(&model)
}

gpuPixels :: proc(camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps, material_maps: bool, shadows: rlight.ShadowQuality, light: [3]f32, sky: [][4]f32, occlusion: bool) {
    rk.ModelPixels(&renderer, model, camera, width, height, rsoft.BACKGROUND, pixels, normal_maps, material_maps, shadows, light, sky, occlusion)
}

gpuOcclusionResolution :: proc(resolution: rlight.GtaoResolution) {
    renderer.ao_resolution = resolution
}

gpuOcclusionHalf :: proc() -> bool {
    _, half := rk.ModelOcclusion(&renderer)
    return half
}

gpuOcclusionAuto :: proc() -> (decided: bool, half: bool, ms: f32) {
    return renderer.ao_auto.decided, renderer.ao_auto.half, rlight.GtaoAutoMedian(renderer.ao_auto)
}

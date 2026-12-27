package demo_raylib

import demo_common "../demo_common"
import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rr "../glue_raylib"
import rsoft "../software"
import rtex "../texture"

// The GPU renderer of the demo: one mesh in one raylib shader
renderer: rr.Renderer
renderer_ready: bool
model: rr.Model

gpuInstall :: proc() {
    demo_common.gpu_drawer = {name = "raylib", upload = gpuUpload, unload = gpuUnload, pose = gpuPose, pixels = gpuPixels, normal_maps = true, material_maps = true, blends = true, shadows = rr.SHADOWS_AVAILABLE, sky_light = rr.SHADOWS_AVAILABLE, soft_shadows = rr.SHADOWS_AVAILABLE, occlusion_resolution = gpuOcclusionResolution, occlusion_half = gpuOcclusionHalf, occlusion_auto = gpuOcclusionAuto, ambient_occlusion = rr.AO_AVAILABLE}
}

gpuUpload :: proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
    if !renderer_ready {
        rr.RendererInit(&renderer)
        renderer_ready = true
    }
    return rr.ModelUpload(&model, vertices, indices, parts, images, context.allocator)
}

gpuPose :: proc(vertices: []rmesh.Vertex) {
    rr.ModelPose(&model, vertices)
}

gpuUnload :: proc() {
    rr.ModelUnload(&model)
}

gpuPixels :: proc(camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps, material_maps: bool, shadows: rlight.ShadowQuality, light: [3]f32, sky: [][4]f32, occlusion: bool) {
    rr.ModelPixels(&renderer, model, camera, width, height, rsoft.BACKGROUND, pixels, normal_maps, material_maps, shadows, light, sky, occlusion)
}

gpuOcclusionResolution :: proc(resolution: rlight.GtaoResolution) {
    renderer.ao_resolution = resolution
}

gpuOcclusionHalf :: proc() -> bool {
    _, half := rr.ModelOcclusion(&renderer)
    return half
}

gpuOcclusionAuto :: proc() -> (decided: bool, half: bool, ms: f32) {
    return renderer.ao_auto.decided, renderer.ao_auto.half, rlight.GtaoAutoMedian(renderer.ao_auto)
}

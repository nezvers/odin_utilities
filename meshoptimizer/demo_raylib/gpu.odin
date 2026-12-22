package demo_raylib

import demo_common "../demo_common"
import rcam "../../rendering/camera"
import rmesh "../../rendering/mesh"
import rr "../../rendering/glue_raylib"
import rsoft "../../rendering/software"
import rtex "../../rendering/texture"

// The GPU renderer of the viewer: two meshes (the original and the optimized one) in one raylib shader
renderer: rr.Renderer
renderer_ready: bool
models: [2]rr.Model

gpuInstall :: proc() {
    demo_common.gpu_drawer = {upload = gpuUpload, unload = gpuUnload, pixels = gpuPixels, normal_maps = true, material_maps = true}
}

gpuUpload :: proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
    if !renderer_ready {
        rr.RendererInit(&renderer)
        renderer_ready = true
    }
    return rr.ModelUpload(&models[slot], vertices, indices, parts, images, context.allocator)
}

gpuUnload :: proc(slot: int) {
    rr.ModelUnload(&models[slot])
}

gpuPixels :: proc(slot: int, camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps: bool) {
    rr.ModelPixels(&renderer, models[slot], camera, width, height, rsoft.BACKGROUND, pixels, normal_maps)
}

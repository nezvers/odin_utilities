package demo_karl2d

import "../../karl2d"
import kit "../../demo_kit"
import demo_common "../demo_common"
import rcam "../../rendering/camera"
import rmesh "../../rendering/mesh"
import rk "../../rendering/glue_karl2d"
import rsoft "../../rendering/software"
import rtex "../../rendering/texture"

// The GPU renderer of the viewer: two meshes (the original and the optimized one) in the 3D layer of the Karl2D fork
renderer: rk.Renderer
renderer_ready: bool
models: [2]rk.Model

gpuInstall :: proc() {
    demo_common.gpu_drawer = {upload = gpuUpload, unload = gpuUnload, pixels = gpuPixels, normal_maps = true}
}

gpuUpload :: proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
    if !renderer_ready {
        // a capture run has started the 3D layer already (demo_kit/glue_karl2d)
        when !kit.DEMO_CAPTURE { ensure(karl2d.r3d_init()) }
        rk.RendererInit(&renderer)
        renderer_ready = true
    }
    return rk.ModelUpload(&models[slot], vertices, indices, parts, images, context.allocator)
}

gpuUnload :: proc(slot: int) {
    rk.ModelUnload(&models[slot])
}

gpuPixels :: proc(slot: int, camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps: bool) {
    rk.ModelPixels(&renderer, models[slot], camera, width, height, rsoft.BACKGROUND, pixels, normal_maps)
}

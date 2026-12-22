package demo_karl2d

import "../../karl2d"
import kit "../../demo_kit"
import demo_common "../demo_common"
import rcam "../camera"
import rmesh "../mesh"
import rk "../glue_karl2d"
import rsoft "../software"
import rtex "../texture"

// The GPU renderer of the demo: one mesh in the 3D layer of the Karl2D fork
renderer: rk.Renderer
renderer_ready: bool
model: rk.Model

gpuInstall :: proc() {
    demo_common.gpu_drawer = {name = "Karl2D 3D layer", upload = gpuUpload, unload = gpuUnload, pixels = gpuPixels, normal_maps = true, material_maps = true, blends = true}
}

gpuUpload :: proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool {
    if !renderer_ready {
        // a capture run has started the 3D layer already (demo_kit/glue_karl2d)
        when !kit.DEMO_CAPTURE { ensure(karl2d.r3d_init()) }
        rk.RendererInit(&renderer)
        renderer_ready = true
    }
    return rk.ModelUpload(&model, vertices, indices, parts, images, context.allocator)
}

gpuUnload :: proc() {
    rk.ModelUnload(&model)
}

gpuPixels :: proc(camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps, material_maps: bool) {
    rk.ModelPixels(&renderer, model, camera, width, height, rsoft.BACKGROUND, pixels, normal_maps, material_maps)
}

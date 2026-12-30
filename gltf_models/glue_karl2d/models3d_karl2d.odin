// Karl2D glue for models3d: draws a Model through the GPU renderer of `rendering` (its lighting, normal maps, materials, shadows and sky light).
// The model is converted and uploaded once (`DrawerSet`); every frame its pose is taken from the node and joint matrices on the CPU and the
// positions and normals of its chunks are written again on the GPU, so an animated character costs one buffer update a frame, not a draw call
// per triangle. For many characters on screen a GPU skinning path (shader + joint matrices) would be the next step.
package models3d_karl2d

import "base:runtime"
import m3d "../../rendering/gltf"
import rcam "../../rendering/camera"
import rlight "../../rendering/lighting"
import mio "../../rendering/model_io"
import rr "../../rendering/glue_karl2d"
import rtex "../../rendering/texture"

// What a model needs on the GPU: rendering's renderer and model, the mesh as `model_io` converted it (its vertices are rewritten by each pose)
Drawer :: struct {
    renderer:  rr.Renderer,
    mesh:      rr.Model,
    source:    mio.Model,
    model:     ^m3d.Model,     // the model that is uploaded, nil before the first `DrawerSet`
    started:   bool,
    allocator: runtime.Allocator,
}

// Converts and uploads `model` (its current pose; images decoded on the way and freed after the upload). A call with the model that is
// uploaded already does nothing, another model replaces it. Needs the 3D layer of the fork started (`r3d_init`).
DrawerSet :: proc(drawer: ^Drawer, model: ^m3d.Model, allocator: runtime.Allocator = context.allocator) -> bool {
    if drawer.model == model { return true }
    drawerRelease(drawer)
    if !drawer.started {
        rr.RendererInit(&drawer.renderer)
        drawer.started = true
    }
    drawer.allocator = allocator
    source, ok := mio.MeshFromGltf(model, allocator)
    if !ok { return false }
    textures: []rtex.Texture = make([]rtex.Texture, len(source.images), allocator)
    defer {
        for &texture in textures { rtex.TextureDestroy(&texture, allocator) }
        delete(textures, allocator)
    }
    for image, i in source.images { textures[i], _ = rtex.TextureDecode(image.data, allocator) }
    if !rr.ModelUpload(&drawer.mesh, source.vertices, source.indices, source.parts, textures, allocator) {
        mio.ModelDestroy(&source, allocator)
        return false
    }
    drawer.source, drawer.model = source, model
    return true
}

// Draws the model in its current pose (after `m3d.ModelAnimate`) from the orbit camera into the target that is current, the whole of it (it begins and ends its own 3D scene).
// `shadows` and `light_direction` (toward the light; zero: the light above the camera) as `rr.ModelDraw` takes them.
DrawerDraw :: proc(drawer: ^Drawer, camera: rcam.Camera, shadows: rlight.ShadowQuality = .Off, light_direction: [3]f32 = {}) {
    if drawer.model == nil { return }
    if len(drawer.model.animations) > 0 || len(drawer.model.skins) > 0 {
        if mio.GltfPose(drawer.model, drawer.source.vertices) > 0 { rr.ModelPose(&drawer.mesh, drawer.source.vertices) }
    }
    rr.ModelDraw(&drawer.renderer, drawer.mesh, camera, shadows = shadows, light_direction = light_direction)
}

DrawerUnload :: proc(drawer: ^Drawer) {
    drawerRelease(drawer)
    if drawer.started { rr.RendererUnload(&drawer.renderer) }
    drawer^ = {}
}

@(private)
drawerRelease :: proc(drawer: ^Drawer) {
    if drawer.model == nil { return }
    rr.ModelUnload(&drawer.mesh)
    mio.ModelDestroy(&drawer.source, drawer.allocator)
    drawer.model = nil
}

package demo_common

import rcam "../camera"
import rlight "../lighting"
import rmesh "../mesh"
import rtex "../texture"

// What a framework adds to the demo: a renderer on its GPU (`glue_raylib`, `glue_karl2d`). The demo keeps one mesh there and asks for the picture as pixels, so the picture reaches the
// screen the way the picture of the software renderer does. Nothing set (headless, the web): the right view says so and shows the software picture again.
GpuDrawer :: struct {
    name:    string,
    upload:  proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool,
    unload:  proc(),
    // the uploaded mesh in a new pose: the vertices of `upload` in the same order with new places and normals (an animated glTF model); nil: no posing
    pose:    proc(vertices: []rmesh.Vertex),
    // RGBA 8 bits, the top row first, over the background of the software renderer; `light` toward a fixed sun, zero for the light of the software renderer;
    // `sky` the atlas of the sky light (rlight.EnvironmentBake), nil for the flat ambient; `occlusion` darkens the sky light by the ambient occlusion
    pixels:  proc(camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps, material_maps: bool, shadows: rlight.ShadowQuality, light: [3]f32, sky: [][4]f32, occlusion: bool),
    normal_maps:   bool,    // the GPU renderer bends the normals with the normal maps of the parts
    material_maps: bool,    // it adds the emissive color of the parts and darkens the ambient light with their occlusion maps
    blends:        bool,    // it blends the parts whose alpha mode is Blend (else they are cut out or drawn opaque)
    shadows:       bool,    // the model can cast on itself under a fixed sun (the software renderer has neither: with them on, the pictures differ)
    soft_shadows:  bool,    // Soft reads the map with the 16 tap kernel (else it looks as Hard)
    sky_light:     bool,    // the model can be lit by the image based light of a sky in place of the flat ambient
    ambient_occlusion: bool, // that sky light can be darkened by the ambient occlusion of the model
    // how the resolution of that ambient occlusion is chosen from the next draw on, and whether the last draw made it at half resolution; nil: not offered
    occlusion_resolution: proc(resolution: rlight.GtaoResolution),
    occlusion_half:       proc() -> bool,
    // what Auto measured: decided, at half resolution, the median of its timed draws in milliseconds
    occlusion_auto:       proc() -> (decided: bool, half: bool, ms: f32),
}

gpu_drawer: GpuDrawer

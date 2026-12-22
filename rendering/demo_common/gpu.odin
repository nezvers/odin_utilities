package demo_common

import rcam "../camera"
import rmesh "../mesh"
import rtex "../texture"

// What a framework adds to the demo: a renderer on its GPU (`glue_raylib`, `glue_karl2d`). The demo keeps one mesh there and asks for the picture as pixels, so the picture reaches the
// screen the way the picture of the software renderer does. Nothing set (headless, the web): the right view says so and shows the software picture again.
GpuDrawer :: struct {
    name:    string,
    upload:  proc(vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool,
    unload:  proc(),
    pixels:  proc(camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps, material_maps: bool),   // RGBA 8 bits, the top row first, over the background of the software renderer
    normal_maps:   bool,    // the GPU renderer bends the normals with the normal maps of the parts
    material_maps: bool,    // it adds the emissive color of the parts and darkens the ambient light with their occlusion maps
    blends:        bool,    // it blends the parts whose alpha mode is Blend (else they are cut out or drawn opaque)
}

gpu_drawer: GpuDrawer

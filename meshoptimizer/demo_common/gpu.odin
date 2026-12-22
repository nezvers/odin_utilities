package demo_common

import rcam "../../rendering/camera"
import rmesh "../../rendering/mesh"
import rtex "../../rendering/texture"

// What a framework adds to the viewer: a renderer on its GPU (`rendering/glue_raylib`, `rendering/glue_karl2d`). The viewer keeps two meshes there, slot 0 the original and
// slot 1 the optimized one, and asks for the picture as pixels, so the picture reaches the screen the same way as the one of the software renderer. Nothing set (headless,
// the web): the viewer has no GPU switch.
GpuDrawer :: struct {
    upload: proc(slot: int, vertices: []rmesh.Vertex, indices: []u32, parts: []rmesh.Part, images: []rtex.Texture) -> bool,
    unload: proc(slot: int),
    pixels: proc(slot: int, camera: rcam.Camera, width, height: int, pixels: []u8, normal_maps: bool),   // RGBA 8 bits, the top row first, over the background of the software renderer
    material_maps: bool,    // the GPU renderer adds the emissive color of the parts and darkens the ambient light with their occlusion maps
    normal_maps: bool,      // the GPU renderer bends the normals with the normal maps of the parts
}

gpu_drawer: GpuDrawer

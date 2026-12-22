package demo_common

import geo "../../geometry3d"
import im ".."

// What a framework gives the forest demo to draw with its glue (`glue_raylib`, `glue_karl2d` of this library): the demo calls `init` once with the baked atlas and the triangles of the
// plant (for the near meshes; `textured` and `materials` are empty for a flat colored plant, else the meshes are drawn textured), then `pixels` every frame with the quads grouped by view and the instances that are drawn as meshes; the picture comes back as bytes and is shown through the demo kit. Left nil where a framework has no glue (the web demo).
CardsView :: struct {
    eye, target: [3]f32,
    fov_degrees: f32,
    near, far:   f32,
}

CardsDrawer :: struct {
    name:   string,
    init:   proc(params: im.BakeParams, color_atlas, surface_atlas: []u8, triangles: []geo.Triangle, colors: [][3]u8, textured: []im.BakeTriangle, materials: []im.BakeMaterial) -> bool,
    unload: proc(),
    pixels: proc(view: CardsView, quads: []im.CardQuad, starts: []int, meshes: []im.MeshInstance, width, height: int, background: [4]u8, pixels: []u8),
}

// most cards a frame can have (the scratch of a glue is this long), and most meshes
CARDS_MAX :: 40000
MESHES_MAX :: 8000

cards_drawer: CardsDrawer

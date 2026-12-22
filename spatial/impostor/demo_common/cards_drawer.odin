package demo_common

import im ".."

// What a framework gives the forest demo to draw cards with its glue (`glue_raylib`, `glue_karl2d` of this library): the demo calls `init` once with the baked atlas, then `pixels`
// every frame with the quads grouped by view; the picture comes back as bytes and is shown through the demo kit. Left nil where a framework has no glue (the web demo).
CardsView :: struct {
    eye, target: [3]f32,
    fov_degrees: f32,
    near, far:   f32,
}

CardsDrawer :: struct {
    name:   string,
    init:   proc(params: im.BakeParams, color_atlas, surface_atlas: []u8) -> bool,
    unload: proc(),
    pixels: proc(view: CardsView, quads: []im.CardQuad, starts: []int, width, height: int, background: [4]u8, pixels: []u8),
}

// most cards a frame can have (the scratch of a glue is this long)
CARDS_MAX :: 40000

cards_drawer: CardsDrawer

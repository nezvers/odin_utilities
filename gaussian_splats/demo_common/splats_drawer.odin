package demo_common

import splats ".."

// What a framework gives the splat demo to draw with its glue (`glue_raylib`, `glue_karl2d` of this library): `init` once, then `pixels` every frame with the sorted splats; the
// picture comes back as RGBA bytes and is shown through the demo kit like the CPU reference. Left nil where a framework has no glue (the web demo, the headless test).
SplatsDrawer :: struct {
    name:   string,
    init:   proc() -> bool,
    unload: proc(),
    // draws into a render target of the framework and answers the pointer of its colour texture for `kit.TextureWrap` (valid until the next call or `unload`) and whether it is upside
    // down: the picture is shown without a read to the CPU. nil where the glue cannot; `pixels` stays for the comparison with the CPU reference.
    render: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, sh: ^splats.ShView) -> (native: rawptr, flipped: bool),
    pixels: proc(all: []splats.Splat, projected: []splats.Projected, order: []u32, view: splats.View, width, height: int, background: [3]u8, out: []u8, sh: ^splats.ShView),
    // the harmonics of a cloud into a GPU texture (`DrawerSetSh` of the glue): nil where there is none
    sh_set: proc(sh: []f16, degree: int, splat_count: int) -> bool,
    // an empty texture for a streamed pool and the update of some of its splats (`sh` holds the pool's coefficients from its splat 0)
    sh_alloc:  proc(splat_count: int) -> bool,
    sh_update: proc(sh: []f16, degree: int, first, count: int),
    // the opaque objects of this frame (objects.odin): their picture (`color`, RGBA, drawn under the splats) and depth (`width` x `height`, row 0 on top) and the softness of
    // the fade; the next `render` / `pixels` draw with them until `scene_clear`. nil where the glue has none.
    scene_set:   proc(color: []u8, depth: []f32, width, height: int, softness: f32),
    scene_clear: proc(),
    // waits until the GPU has done what was sent to it (a read of a 1 x 1 render texture; the GPU runs in order): for measurements
    sync:        proc(),
}

// most splats the demo holds (the scratch of a glue is this long)
SPLATS_MAX :: 500000

splats_drawer: SplatsDrawer

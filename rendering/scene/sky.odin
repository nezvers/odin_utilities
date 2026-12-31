package render_scene

// The sky light of the scene: the bake of rendering/lighting (`EnvironmentBake`: Preetham sky, octahedral prefilter, SH, BRDF table; the
// layout is described there) into an atlas of one more row, where the drawers write the shadow values of each frame (SHADOW_ROW,
// shadow.odin). The shaders read it with texel fetches (rendering/shaders `r_ibl_*`). The caller owns the pixels (SKY_WIDTH * SKY_HEIGHT).

import rlight "../lighting"

SKY_WIDTH :: rlight.ENVIRONMENT_WIDTH
SKY_HEIGHT :: rlight.ENVIRONMENT_HEIGHT + 2 + TILES_ROWS_MAX   // the rows after the bake hold the per frame shadow values (shadow.odin), the local lights and their screen tiles (lights.odin)

Sky :: struct {
    environment: rlight.Environment,  // `version` grows with every bake: a drawer uploads `pixels` when its copy is older
    pixels:      [][4]f32,
}

SkyInit :: proc(sky: ^Sky, pixels: [][4]f32) {
    assert(len(pixels) >= SKY_WIDTH * SKY_HEIGHT, "the sky atlas needs SKY_WIDTH * SKY_HEIGHT pixels")
    sky^ = {pixels = pixels[:SKY_WIDTH * SKY_HEIGHT]}
}

// Bakes the atlas when the sun or the turbidity differ from the last bake (RebuildImageBasedLightingIfDirty)
SkyUpdate :: proc(sky: ^Sky, sun_dir: Vec3, turbidity: f32) {
    rlight.EnvironmentUpdate(&sky.environment, sky.pixels, sun_dir, turbidity)
}

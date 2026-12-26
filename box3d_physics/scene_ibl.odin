package box3d_odin

// Image based light of the GPU scene: the bake of rendering/lighting (`EnvironmentBake`: Preetham sky, octahedral prefilter, SH, BRDF table,
// the layout is described there) into an atlas of one more row, where the drawers write the shadow values of each frame (GPU_SHADOW_ROW,
// scene_shadow.odin). The shaders read it with texel fetches (rendering/shaders `r_ibl_*`).

import rlight "../rendering/lighting"

GPU_IBL_WIDTH :: rlight.ENVIRONMENT_WIDTH
GPU_IBL_HEIGHT :: rlight.ENVIRONMENT_HEIGHT + 1   // the last row holds the per frame shadow values (scene_shadow.odin)
GPU_TURBIDITY :: rlight.SKY_TURBIDITY

// The atlas the drawers upload: `version` grows with every bake, a drawer uploads when its copy is older
gpu_ibl: rlight.Environment
@(private="file")
gpu_ibl_pixels: [GPU_IBL_WIDTH * GPU_IBL_HEIGHT][4]f32

GpuIblPixels :: proc() -> [][4]f32 {
    return gpu_ibl_pixels[:]
}

// Bakes the atlas when the sun or the turbidity differ from the last bake (RebuildImageBasedLightingIfDirty)
GpuIblUpdate :: proc(sun_dir: Vec3, turbidity: f32) {
    rlight.EnvironmentUpdate(&gpu_ibl, gpu_ibl_pixels[:], sun_dir, turbidity)
}

GpuSkyFade :: rlight.SkyFade

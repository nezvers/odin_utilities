package box3d_odin

// Image based light of the GPU scene: rendering's sky atlas (`rscene.Sky`: the bake of rendering/lighting plus the shadow row) on box3d's
// storage. The shaders read it with texel fetches (rendering/shaders `r_ibl_*`).

import rlight "../rendering/lighting"
import rscene "../rendering/scene"

GPU_IBL_WIDTH :: rscene.SKY_WIDTH
GPU_IBL_HEIGHT :: rscene.SKY_HEIGHT
GPU_TURBIDITY :: rlight.SKY_TURBIDITY

// The atlas the drawers upload: `environment.version` grows with every bake, a drawer uploads when its copy is older
gpu_sky: rscene.Sky
@(private="file")
gpu_ibl_pixels: [GPU_IBL_WIDTH * GPU_IBL_HEIGHT][4]f32

GpuSky :: proc() -> ^rscene.Sky {
    if gpu_sky.pixels == nil { rscene.SkyInit(&gpu_sky, gpu_ibl_pixels[:]) }
    return &gpu_sky
}

GpuIblPixels :: proc() -> [][4]f32 {
    return GpuSky().pixels
}

// Bakes the atlas when the sun or the turbidity differ from the last bake (RebuildImageBasedLightingIfDirty)
GpuIblUpdate :: proc(sun_dir: Vec3, turbidity: f32) {
    rscene.SkyUpdate(GpuSky(), sun_dir, turbidity)
}

GpuSkyFade :: rlight.SkyFade

package box3d_odin

// Sun shadows of the GPU scene: rendering/scene's modes (OFF, SIMPLE, CASCADED), sizes, fit and atlas row (shadow.odin there). This file
// keeps box3d's start mode. On raylib the depth map is the `ShadowMap` of rendering/glue_raylib, on Karl2D the layer's sun shadow with these
// splits; the kernel's taps are `R_SHADOW_TAP` of rendering/shaders/shapes.glsl.

import rscene "../rendering/scene"

GpuShadowMode :: rscene.ShadowMode

GPU_SHADOW_CASCADES :: rscene.SHADOW_CASCADES
GPU_SHADOW_CASCADE_SIZE :: rscene.SHADOW_CASCADE_SIZE
GPU_SHADOW_SIMPLE_SIZE :: rscene.SHADOW_SIMPLE_SIZE
GPU_SHADOW_SPLIT_NEAR :: rscene.SHADOW_SPLIT_NEAR
GPU_SHADOW_SPLIT_FAR :: rscene.SHADOW_SPLIT_FAR
GPU_SHADOW_SIMPLE_FAR :: rscene.SHADOW_SIMPLE_FAR
GPU_SHADOW_LAMBDA :: rscene.SHADOW_LAMBDA
GPU_SHADOW_ROW :: rscene.SHADOW_ROW
GPU_SHADOW_TEXELS :: rscene.SHADOW_TEXELS

// `-define:B3_SHADOW=off|simple|cascaded` picks the start mode; else a browser page gets SIMPLE (it draws on whatever GPU it gets, and the
// test pages run on the CPU), everything else CASCADED as the official samples
B3_SHADOW :: #config(B3_SHADOW, "")

when B3_SHADOW == "off" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.OFF
} else when B3_SHADOW == "simple" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.SIMPLE
} else when B3_SHADOW == "cascaded" {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.CASCADED
} else when ODIN_OS == .JS {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.SIMPLE
} else {
    GPU_SHADOW_DEFAULT :: GpuShadowMode.CASCADED
}

gpu_shadow_mode: GpuShadowMode = GPU_SHADOW_DEFAULT

GpuShadow :: rscene.Shadow
GpuShadowSettings :: rscene.ShadowSettingsOf
GpuShadowFit :: rscene.ShadowFit
GpuShadowTexels :: rscene.ShadowTexels

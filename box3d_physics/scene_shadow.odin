package box3d_odin

// Sun shadows of the GPU scene, in three modes:
//   OFF       no shadow map, nothing drawn or read
//   SIMPLE    the fastest that still looks right: one map fitted to the near part of the view, one 2x2 compare per fragment (four fetches)
//   CASCADED  the official samples' shadows (gfx/shadow.c, shaders/common/shadow_*.glsl): four cascades with PSSM splits, texel snapped
//             so edges do not crawl, normal offset lookups, the 7x7 kernel of 16 bilinear compare taps, a blend between cascades
// The official renderer keeps depth in a depth texture array read with a comparison sampler. The Karl2D layer has neither (and WebGL
// float render targets need an extension), so the casters write their light space depth packed into 24 bits of an RGBA8 render texture,
// cascades in its four quadrants, and the shaders compare by hand (`b3_shadow*` in shaders/shapes.glsl): one hardware compare tap is four
// fetches here. The light matrices map a world point to (x, y) in [-1, 1] of the cascade and its depth from the sun's side in [0, 1]
// (orthographic: three rows).

import "core:math"

GpuShadowMode :: enum u8 { OFF, SIMPLE, CASCADED }

GPU_SHADOW_CASCADES :: 4                 // SHADOW_CASCADE_COUNT
GPU_SHADOW_CASCADE_SIZE :: 2048          // texels of one cascade (the official 4096 in a depth array; here four quadrants of a 4096 RGBA8 map)
GPU_SHADOW_SIMPLE_SIZE :: 2048
GPU_SHADOW_SPLIT_NEAR :: 10.0            // SHADOW_SPLIT_NEAR, view distances
GPU_SHADOW_SPLIT_FAR :: 50.0             // SHADOW_SPLIT_FAR
GPU_SHADOW_SIMPLE_FAR :: 30.0            // the one map of SIMPLE covers the view up to here
GPU_SHADOW_LAMBDA :: 0.5                 // PSSM_LAMBDA
GPU_SHADOW_CASTER_MARGIN :: 50.0         // CASTER_MARGIN_M
GPU_SHADOW_DEPTH_BIAS_TEXELS :: 0.5      // DEPTH_BIAS_TEXELS
// The row of the scene data texture (the IBL atlas, scene_ibl.odin) the shaders read the shadow values from, and its texels:
//   0 .. 11  cascade c: its three matrix rows at 3c .. 3c + 2
//   12       far view distance of each cascade   13  one texel in world units   14  depth bias in light depth units
//   15       (mode, cascade count, cascade size in texels, map size in texels)   16  the camera's viewing direction
GPU_SHADOW_ROW :: GPU_IBL_HEIGHT - 1
GPU_SHADOW_TEXELS :: 17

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

GpuShadow :: struct {
    mode:         GpuShadowMode,
    count:        int,                    // cascades drawn: 0, 1 or 4
    size:         int,                    // texels of one cascade
    map_size:     int,                    // texels of the render texture (4 cascades: 2 x 2 quadrants)
    rows:         [GPU_SHADOW_CASCADES][3][4]f32,
    far_view_z:   [GPU_SHADOW_CASCADES]f32,
    texel_world:  [GPU_SHADOW_CASCADES]f32,
    depth_bias:   [GPU_SHADOW_CASCADES]f32,
}

// ComputeSplitDistance: PSSM, uniform and logarithmic blended
GpuShadowSplit :: proc "contextless" (i, count: int, near, far: f32) -> f32 {
    fi: f32 = f32(i) / f32(count)
    u: f32 = near + (far - near) * fi
    l: f32 = near * math.pow(far / near, fi)
    return GPU_SHADOW_LAMBDA * l + (1 - GPU_SHADOW_LAMBDA) * u
}

// SliceBoundingSphere: the centroid of the eight corners of the view slice [near, far] and the largest distance to one (the same for any
// turn of the camera about its eye, which keeps the texel snap steady)
@(private="file")
sliceSphere :: proc "contextless" (frame: GpuFrame, aspect, near, far: f32) -> (center: Vec3, radius: f32) {
    corners: [8]Vec3
    for d, s in ([2]f32{near, far}) {
        h: f32 = d * frame.tan_half_fov
        w: f32 = h * aspect
        c: Vec3 = frame.eye + frame.look * d
        for j in 0 ..< 4 {
            sx: f32 = (j & 1) != 0 ? w : -w
            sy: f32 = (j & 2) != 0 ? h : -h
            corners[s * 4 + j] = c + frame.right * sx + frame.up * sy
        }
    }
    for c in corners { center += c }
    center /= 8
    for c in corners { radius = max(radius, Vec3Length(c - center)) }
    return center, max(radius, 0.01)
}

// FitCascade: an orthographic light frustum around the slice's sphere, its centre snapped to a lattice of whole texels on the light's own
// axes, the near plane pulled toward the sun by the caster margin
@(private="file")
fitCascade :: proc "contextless" (frame: GpuFrame, aspect, near, far: f32, size: int) -> (rows: [3][4]f32, radius: f32) {
    center: Vec3
    center, radius = sliceSphere(frame, aspect, near, far)
    sun: Vec3 = frame.sun_dir
    up: Vec3 = abs(sun.y) > 0.999 ? {0, 0, 1} : {0, 1, 0}
    forward: Vec3 = -sun
    right: Vec3 = Vec3Normalize(Vec3Cross(forward, up))
    light_up: Vec3 = Vec3Cross(right, forward)
    step: f32 = 2 * radius / f32(size)
    ax: f32 = Vec3Dot(right, center)
    ay: f32 = Vec3Dot(light_up, center)
    center += right * (math.round(ax / step) * step - ax) + light_up * (math.round(ay / step) * step - ay)
    eye: Vec3 = center + sun * (radius + GPU_SHADOW_CASTER_MARGIN)
    depth_range: f32 = 2 * radius + GPU_SHADOW_CASTER_MARGIN
    rows[0] = {right.x / radius, right.y / radius, right.z / radius, -Vec3Dot(right, center) / radius}
    rows[1] = {light_up.x / radius, light_up.y / radius, light_up.z / radius, -Vec3Dot(light_up, center) / radius}
    rows[2] = {forward.x / depth_range, forward.y / depth_range, forward.z / depth_range, -Vec3Dot(forward, eye) / depth_range}
    return
}

// FitShadows for the mode in use (`aspect` of the picture)
GpuShadowFit :: proc "contextless" (frame: GpuFrame, aspect: f32, mode: GpuShadowMode) -> (s: GpuShadow) {
    s.mode = mode
    switch mode {
    case .OFF:
        return
    case .SIMPLE:
        s.count, s.size, s.map_size = 1, GPU_SHADOW_SIMPLE_SIZE, GPU_SHADOW_SIMPLE_SIZE
        radius: f32
        s.rows[0], radius = fitCascade(frame, aspect, frame.near, GPU_SHADOW_SIMPLE_FAR, s.size)
        s.far_view_z[0] = GPU_SHADOW_SIMPLE_FAR
        s.texel_world[0] = 2 * radius / f32(s.size)
        s.depth_bias[0] = GPU_SHADOW_DEPTH_BIAS_TEXELS * s.texel_world[0] / (2 * radius + GPU_SHADOW_CASTER_MARGIN)
    case .CASCADED:
        s.count, s.size, s.map_size = GPU_SHADOW_CASCADES, GPU_SHADOW_CASCADE_SIZE, 2 * GPU_SHADOW_CASCADE_SIZE
        for i in 0 ..< GPU_SHADOW_CASCADES {
            near: f32 = GpuShadowSplit(i, GPU_SHADOW_CASCADES, GPU_SHADOW_SPLIT_NEAR, GPU_SHADOW_SPLIT_FAR)
            far: f32 = GpuShadowSplit(i + 1, GPU_SHADOW_CASCADES, GPU_SHADOW_SPLIT_NEAR, GPU_SHADOW_SPLIT_FAR)
            radius: f32
            s.rows[i], radius = fitCascade(frame, aspect, near, far, s.size)
            s.far_view_z[i] = far
            s.texel_world[i] = 2 * radius / f32(s.size)
            s.depth_bias[i] = GPU_SHADOW_DEPTH_BIAS_TEXELS * s.texel_world[i] / (2 * radius + GPU_SHADOW_CASTER_MARGIN)
        }
    }
    return
}

// Where cascade `c` lies in the map, in the map's clip space: casters draw at clip.xy * scale + offset (a quadrant of four, or all of it)
GpuShadowQuadrant :: proc "contextless" (s: GpuShadow, c: int) -> (offset: [2]f32, scale: f32) {
    if s.count == 1 { return {0, 0}, 1 }
    return {(c % 2) == 0 ? -0.5 : 0.5, (c / 2) == 0 ? -0.5 : 0.5}, 0.5
}

// The texels of GPU_SHADOW_ROW
GpuShadowTexels :: proc "contextless" (s: GpuShadow, frame: GpuFrame) -> (texels: [GPU_SHADOW_TEXELS][4]f32) {
    for c in 0 ..< GPU_SHADOW_CASCADES {
        for k in 0 ..< 3 { texels[3 * c + k] = s.rows[c][k] }
    }
    texels[12] = s.far_view_z
    texels[13] = s.texel_world
    texels[14] = s.depth_bias
    texels[15] = {f32(s.mode), f32(s.count), f32(s.size), f32(s.map_size)}
    texels[16] = {frame.look.x, frame.look.y, frame.look.z, 0}
    return
}

// Light space of cascade `c` for a world point: (x, y) in [-1, 1], depth in [0, 1] from the sun's side
GpuShadowProject :: proc "contextless" (s: GpuShadow, c: int, p: Vec3) -> Vec3 {
    r: [3][4]f32 = s.rows[c]
    return {
        r[0].x * p.x + r[0].y * p.y + r[0].z * p.z + r[0].w,
        r[1].x * p.x + r[1].y * p.y + r[1].z * p.z + r[1].w,
        r[2].x * p.x + r[2].y * p.y + r[2].z * p.z + r[2].w,
    }
}

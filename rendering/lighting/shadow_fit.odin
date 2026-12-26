package render_lighting

// Sun shadow fitting, framework agnostic: where the orthographic map (or each cascade of it) of a directional light lies so that it covers the part of the view it
// is for. The arithmetic of the official Box3D samples (gfx/shadow.c): PSSM splits between a near and a far view distance, each slice wrapped in the bounding
// sphere of its eight corners (the same for any turn of the camera about its eye), the sphere's centre snapped to whole texels on the light's own axes so a
// still shadow edge does not crawl while the camera moves, and the light's near plane pulled toward the sun by a caster margin so that casters outside of the
// view still reach into it. The Karl2D 3D layer fits its sun shadow the same way (`r3d_shadow_fit_cascades`; a test of rendering/glue_karl2d holds them equal).
//
// A fit gives three rows that map a world point to (x, y) in [-1, 1] of its map and the depth from the sun's side in [0, 1], the size of one texel in world
// units (for a normal offset) and the depth bias of half a texel. Drawers put cascade c into its quadrant (`ShadowQuadrant`, `ShadowMapCascade` of the raylib
// glue).

import "core:math"

Vec3 :: [3]f32

// How a drawer's model casts on itself: Hard one map around the model read with one 2x2 compare per pixel (the fastest), Soft the same map read with
// the 16 tap 7x7 kernel (`r_shadow_pcf` of rendering/shaders), Cascaded four maps fitted to slices of the view and read with the kernel (a model
// larger than the view, a level or a terrain, where one map around it is too coarse near the camera)
ShadowQuality :: enum u8 { Off, Hard, Soft, Cascaded }

SHADOW_CASCADES_MAX :: 4
SHADOW_CASTER_MARGIN :: 50.0             // metres the light's near plane lies behind a slice's sphere (CASTER_MARGIN_M)
SHADOW_DEPTH_BIAS_TEXELS :: 0.5          // DEPTH_BIAS_TEXELS
SHADOW_SPLIT_LAMBDA :: 0.5               // PSSM_LAMBDA: halfway between uniform and logarithmic splits

// The camera a shadow is fitted to: its eye, unit viewing direction and screen axes, the tangent of half the vertical field of view and width / height
ShadowView :: struct {
    eye, look, right, up: Vec3,
    tan_half_fov: f32,
    aspect:       f32,
}

// What the shadow covers: `cascades` slices between the view distances `near` and `far` (one: a single map over [near, far]), `size` texels a side of
// one cascade; zero margin, lambda or bias take the defaults above
ShadowSettings :: struct {
    cascades:    int,
    size:        int,
    near, far:   f32,
    lambda:      f32,
    margin:      f32,
    bias_texels: f32,
}

ShadowFit :: struct {
    rows:        [3][4]f32,   // world point to light space: (x, y) in [-1, 1], depth in [0, 1] from the sun's side
    center:      Vec3,        // the snapped centre of the slice's sphere
    radius:      f32,
    eye:         Vec3,        // where the light looks from (`center` moved toward the sun by radius + margin)
    depth_range: f32,         // world units the depth [0, 1] spans (2 radius + margin)
    texel_world: f32,         // one texel in world units
    depth_bias:  f32,         // half a texel (SHADOW_DEPTH_BIAS_TEXELS) in depth units
    near, far:   f32,         // the view distances of the slice
    size:        int,
}

// ComputeSplitDistance: the view distance of split `i` of `count` between near and far, uniform and logarithmic blended by lambda
ShadowSplit :: proc "contextless" (i, count: int, near, far, lambda: f32) -> f32 {
    fi: f32 = f32(i) / f32(count)
    u: f32 = near + (far - near) * fi
    l: f32 = near * math.pow(far / near, fi)
    return lambda * l + (1 - lambda) * u
}

// SliceBoundingSphere: the centroid of the eight corners of the view between the distances near and far and the largest distance to one
ShadowSliceSphere :: proc "contextless" (view: ShadowView, near, far: f32) -> (center: Vec3, radius: f32) {
    corners: [8]Vec3
    for d, s in ([2]f32{near, far}) {
        h: f32 = d * view.tan_half_fov
        w: f32 = h * view.aspect
        c: Vec3 = view.eye + view.look * d
        for j in 0 ..< 4 {
            sx: f32 = (j & 1) != 0 ? w : -w
            sy: f32 = (j & 2) != 0 ? h : -h
            corners[s * 4 + j] = c + view.right * sx + view.up * sy
        }
    }
    for c in corners { center += c }
    center /= 8
    for c in corners { radius = max(radius, length(c - center)) }
    return center, max(radius, 0.01)
}

// FitCascade: the orthographic light frustum around the sphere of the view slice [near, far], `size` texels a side. `sun_direction` points toward the sun
// (any length).
ShadowFitSlice :: proc "contextless" (view: ShadowView, sun_direction: Vec3, near, far: f32, size: int, margin: f32 = SHADOW_CASTER_MARGIN, bias_texels: f32 = SHADOW_DEPTH_BIAS_TEXELS) -> (fit: ShadowFit) {
    center: Vec3
    radius: f32
    center, radius = ShadowSliceSphere(view, near, far)
    sun: Vec3 = normalize(sun_direction)
    up: Vec3 = abs(sun.y) > 0.999 ? {0, 0, 1} : {0, 1, 0}
    forward: Vec3 = -sun
    right: Vec3 = normalize(cross(forward, up))
    light_up: Vec3 = cross(right, forward)
    step: f32 = 2 * radius / f32(size)
    ax: f32 = dot(right, center)
    ay: f32 = dot(light_up, center)
    center += right * (math.round(ax / step) * step - ax) + light_up * (math.round(ay / step) * step - ay)
    eye: Vec3 = center + sun * (radius + margin)
    depth_range: f32 = 2 * radius + margin
    fit.rows[0] = {right.x / radius, right.y / radius, right.z / radius, -dot(right, center) / radius}
    fit.rows[1] = {light_up.x / radius, light_up.y / radius, light_up.z / radius, -dot(light_up, center) / radius}
    fit.rows[2] = {forward.x / depth_range, forward.y / depth_range, forward.z / depth_range, -dot(forward, eye) / depth_range}
    fit.center, fit.radius, fit.eye, fit.depth_range = center, radius, eye, depth_range
    fit.texel_world = step
    fit.depth_bias = bias_texels * step / depth_range
    fit.near, fit.far, fit.size = near, far, size
    return
}

// FitShadows: every cascade of the settings (count 0 when there is none to draw)
ShadowFitCascades :: proc "contextless" (view: ShadowView, sun: Vec3, settings: ShadowSettings) -> (fits: [SHADOW_CASCADES_MAX]ShadowFit, count: int) {
    count = clamp(settings.cascades, 0, SHADOW_CASCADES_MAX)
    if count == 0 || settings.size <= 0 || settings.far <= settings.near { return fits, 0 }
    lambda: f32 = settings.lambda > 0 ? settings.lambda : SHADOW_SPLIT_LAMBDA
    margin: f32 = settings.margin > 0 ? settings.margin : SHADOW_CASTER_MARGIN
    bias: f32 = settings.bias_texels > 0 ? settings.bias_texels : SHADOW_DEPTH_BIAS_TEXELS
    for i in 0 ..< count {
        near: f32 = count == 1 ? settings.near : ShadowSplit(i, count, settings.near, settings.far, lambda)
        far: f32 = count == 1 ? settings.far : ShadowSplit(i + 1, count, settings.near, settings.far, lambda)
        fits[i] = ShadowFitSlice(view, sun, near, far, settings.size, margin, bias)
    }
    return
}

// Light space of a fit for a world point: (x, y) in [-1, 1], depth in [0, 1] from the sun's side
ShadowProject :: proc "contextless" (fit: ShadowFit, p: Vec3) -> Vec3 {
    r: [3][4]f32 = fit.rows
    return {
        r[0].x * p.x + r[0].y * p.y + r[0].z * p.z + r[0].w,
        r[1].x * p.x + r[1].y * p.y + r[1].z * p.z + r[1].w,
        r[2].x * p.x + r[2].y * p.y + r[2].z * p.z + r[2].w,
    }
}

// Where cascade `c` of `count` lies in the map's clip space: casters draw at clip.xy * scale + offset (a quadrant of four, left to right, bottom to top, or all of it)
ShadowQuadrant :: proc "contextless" (c, count: int) -> (offset: [2]f32, scale: f32) {
    if count <= 1 { return {0, 0}, 1 }
    return {(c % 2) == 0 ? -0.5 : 0.5, (c / 2) == 0 ? -0.5 : 0.5}, 0.5
}

@(private)
dot :: proc "contextless" (a, b: Vec3) -> f32 { return a.x * b.x + a.y * b.y + a.z * b.z }

@(private)
cross :: proc "contextless" (a, b: Vec3) -> Vec3 { return {a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x} }

@(private)
length :: proc "contextless" (a: Vec3) -> f32 { return math.sqrt(dot(a, a)) }

@(private)
normalize :: proc "contextless" (a: Vec3) -> Vec3 {
    l: f32 = length(a)
    return l > 0 ? a / l : a
}

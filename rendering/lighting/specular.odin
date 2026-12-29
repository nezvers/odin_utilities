package render_lighting

import "core:math"

// SunSpecular is r_sun_specular of rendering/shaders on the CPU: the GGX distribution, the height correlated Smith visibility and
// Schlick's Fresnel of the official Box3D samples, times n.l, for a sun of radiance 1. `n`, `v` (toward the eye) and `l` (toward the
// light) are unit vectors; `f0` is the reflectance at normal incidence (0.04 for dielectrics, the base colour for metals). The software
// renderer draws its highlight with it, so its pictures agree with the GPU glues.
SunSpecular :: proc "contextless" (n, v, l: Vec3, f0: [3]f32, roughness: f32) -> [3]f32 {
    n_dot_l: f32 = max(dot3(n, l), 0)
    if n_dot_l <= 0 { return {} }
    n_dot_v: f32 = max(dot3(n, v), 1e-4)
    h: Vec3 = v + l
    h_length: f32 = math.sqrt(dot3(h, h))
    if h_length < 1e-12 { return {} }
    h = h / h_length
    perceptual: f32 = max(roughness, 0.045)
    alpha: f32 = perceptual * perceptual
    a2: f32 = alpha * alpha
    n_dot_h: f32 = max(dot3(n, h), 0)
    d: f32 = n_dot_h * n_dot_h * (a2 - 1) + 1
    distribution: f32 = a2 / (math.PI * d * d)
    vv: f32 = n_dot_l * math.sqrt(n_dot_v * n_dot_v * (1 - a2) + a2)
    vl: f32 = n_dot_v * math.sqrt(n_dot_l * n_dot_l * (1 - a2) + a2)
    visibility: f32 = 0.5 / (vv + vl + 1e-5)
    t: f32 = 1 - max(dot3(v, h), 0)
    fresnel: [3]f32 = f0 + (1 - f0) * (t * t * t * t * t)
    return fresnel * (distribution * visibility * n_dot_l)
}

@(private = "file")
dot3 :: proc "contextless" (a, b: Vec3) -> f32 { return a.x * b.x + a.y * b.y + a.z * b.z }
